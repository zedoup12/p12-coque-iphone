// Appels à l'API P12Stream (mêmes en-têtes que le site : cookie d'accès, profil, jeton PIN)
import Foundation

struct ServerAudio: Decodable { let index: Int; let lang: String? }
struct ServerTracks: Decodable {
  let audios: [ServerAudio]?
  /// piste son choisie selon le profil (VF / VOSTFR)
  let audio: Int?
  /// sous-titres prévus par le serveur ; « externe » : fichier à part, que mpv ne voit pas dans la vidéo
  let sub: String?
  /// décalage retenu pour cette vidéo (secondes, + = retardés)
  let subOffset: Double?
  /// VF : passages traduits rangés dans un fichier à part
  let forcedSub: Bool?
  /// sous-titres français complets disponibles sur le PC, même absents de la vidéo telle quelle
  let hasFullSub: Bool?

  var sideSub: Bool { forcedSub == true || sub == "externe" }
  var audioIsFrench: Bool { audios?.first { $0.index == audio }?.lang == "fr" }
}

struct Segment: Decodable { let start: Double; let end: Double }
struct Segments: Decodable {
  let recap: Segment?
  let intro: Segment?
  let credits: Segment?
  /// réglage du profil : passer le récap et l'intro sans demander
  let auto: Bool?
  /// analyse pas encore finie sur le PC : à redemander
  let pending: Bool?
}
struct NextFile: Decodable { let id: String; let name: String; let ep: EpNumber?; let show: String?; let epTitle: String?; let epFr: String? }
struct TrickMeta: Decodable { let interval: Double; let w: Int; let h: Int; let cols: Int; let rows: Int; let count: Int }

final class P12Api {
  let base: String
  let cookie: String?
  let gate: String?
  let profileId: String?
  let ptoken: String?
  private let session: URLSession

  init(base: String, cookie: String?, gate: String?, profileId: String?, ptoken: String?) {
    var b = base
    while b.hasSuffix("/") { b.removeLast() }
    self.base = b
    self.cookie = cookie
    self.gate = gate
    self.profileId = profileId
    self.ptoken = ptoken
    let cfg = URLSessionConfiguration.default
    cfg.timeoutIntervalForRequest = 20
    self.session = URLSession(configuration: cfg)
  }

  func url(_ path: String) -> URL { URL(string: base + path)! }

  /// Adresse de la vidéo : en direct du PC si possible (l'appli repasse seule par le relais en cas de coupure)
  func stream(_ fileId: String) -> String { gate.map { "\($0)/\(fileId)" } ?? url("/api/stream/\(fileId)").absoluteString }

  /// Fichier de sous-titres français à part, en WebVTT
  func sideSub(_ fileId: String, _ t: ServerTracks) -> String {
    let audio = t.audio.map(String.init) ?? ""
    return url("/api/subtitles/\(fileId)?pid=\(profileId ?? "")&audio=\(audio)\(t.forcedSub == true ? "&forced=1" : "")").absoluteString
  }

  /// En-têtes donnés à mpv pour lire le flux avec les mêmes droits que le site
  var mpvHeaders: String {
    var h: [String] = []
    if let c = cookie { h.append("Cookie: p12auth=\(c)") }
    if let p = profileId { h.append("x-p12-profile: \(p)") }
    // sans lui, un profil à code n'est pas reconnu et le serveur peut refuser la vidéo
    if let t = ptoken { h.append("x-p12-ptoken: \(t)") }
    return h.joined(separator: ",")
  }

  private func request(_ path: String, method: String = "GET", body: Any? = nil) -> URLRequest {
    var r = URLRequest(url: url(path))
    r.httpMethod = method
    if let c = cookie { r.setValue("p12auth=\(c)", forHTTPHeaderField: "Cookie") }
    if let p = profileId { r.setValue(p, forHTTPHeaderField: "x-p12-profile") }
    if let t = ptoken { r.setValue(t, forHTTPHeaderField: "x-p12-ptoken") }
    if let body = body {
      r.setValue("application/json", forHTTPHeaderField: "Content-Type")
      r.setValue(base, forHTTPHeaderField: "Origin") // exigé par le serveur pour les envois
      r.httpBody = try? JSONSerialization.data(withJSONObject: body)
    }
    return r
  }

  func get<T: Decodable>(_ path: String, as: T.Type) async -> T? {
    guard let (data, resp) = try? await session.data(for: request(path)),
      (resp as? HTTPURLResponse)?.statusCode == 200
    else { return nil }
    return try? JSONDecoder().decode(T.self, from: data)
  }

  func data(_ path: String) async -> Data? {
    guard let (data, resp) = try? await session.data(for: request(path)),
      (resp as? HTTPURLResponse)?.statusCode == 200
    else { return nil }
    return data
  }

  func tracks(_ fileId: String) async -> ServerTracks? { await get("/api/tracks/\(fileId)?pid=\(profileId ?? "")", as: ServerTracks.self) }
  func segments(_ fileId: String) async -> Segments? { await get("/api/segments/\(fileId)?obj=1", as: Segments.self) }
  func next(_ fileId: String) async -> NextFile? { await get("/api/library/\(fileId)/next", as: NextFile.self) }
  // lib/lecteur.js : réglages du profil, mémoire de la série, épisodes de la saison
  func lecteur(_ fileId: String) async -> Lec? { await get("/api/lecteur/\(fileId)", as: Lec.self) }
  func episodes(_ fileId: String) async -> [EpInfo] { await get("/api/lecteur/\(fileId)/episodes", as: [EpInfo].self) ?? [] }
  func post(_ path: String, _ body: [String: Any]) { session.dataTask(with: request(path, method: "POST", body: body)).resume() }
  /// synchro automatique des sous-titres : le PC compare la voix et le texte, et ne répond un décalage que s'il est sûr
  func autoSync(_ fileId: String, lang: String) async -> Double? {
    var r = request("/api/subsync/\(fileId)", method: "POST", body: ["pid": profileId ?? "", "auto": true, "audioLang": lang, "sub": "full"])
    r.timeoutInterval = 300
    guard let (d, resp) = try? await session.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200, let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
    return o["offset"] as? Double
  }
  /// sous-titres français complets, copiés dans un fichier : l'image n'attend jamais
  func fullSub(_ fileId: String) async -> String? {
    var r = request("/api/subtitles/\(fileId)?pid=\(profileId ?? "")&sub=full")
    r.timeoutInterval = 200
    guard let (d, resp) = try? await session.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
    let f = NSTemporaryDirectory() + "p12-complets-\(fileId.filter { $0.isLetter || $0.isNumber }).vtt"
    return FileManager.default.createFile(atPath: f, contents: d) ? f : nil
  }
  func picture(_ u: String) async -> Data? {
    if u.hasPrefix("/") { return await data(u) }
    guard let x = URL(string: u), let (d, _) = try? await URLSession.shared.data(from: x) else { return nil }
    return d
  }
  func trick(_ fileId: String) async -> TrickMeta? { await get("/api/trick/\(fileId)", as: TrickMeta.self) }

  func savedPosition(_ fileId: String) async -> Double? {
    guard let pid = profileId, let d = await data("/api/progress/\(pid)"),
      let all = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
      let me = all[fileId] as? [String: Any]
    else { return nil }
    return me["time"] as? Double
  }

  func saveProgress(fileId: String, time: Double, duration: Double, title: String, poster: String?) {
    guard let pid = profileId, duration > 0, time > 0 else { return }
    var body: [String: Any] = ["fileId": fileId, "time": time, "duration": duration, "title": title]
    if let p = poster { body["poster"] = p }
    session.dataTask(with: request("/api/progress/\(pid)", method: "POST", body: body)).resume()
  }
}
