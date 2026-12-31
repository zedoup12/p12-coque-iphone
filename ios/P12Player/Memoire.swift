// Lecteur iPhone : ce que le profil a choisi (commun à tous ses appareils, lib/lecteur.js du serveur) et ce que le lecteur fait tout seul.
import AVFoundation
import Foundation

/// Choix retenus pour une série ou un film
struct Keep: Decodable {
  var audioLang: String?
  var sub: String?
  var speed: Double?
}
/// Réglages du profil et mémoire de la vidéo ouverte
struct Lec: Decodable {
  var adv: Bool?
  var next: Bool?
  var night: Bool?
  var clear: Bool?
  var reset: Double?
  var cat: String?
  var keep: Keep?
  var back: Double?
  var time: Double?
}
struct EpNumber: Decodable { let season: Int?; let episode: Int? }
struct EpInfo: Decodable, Identifiable {
  let id: String
  let name: String
  let ep: EpNumber?
  let show: String?
  let epTitle: String?
  let epFr: String?
  let image: String?
  let seen: Double?
  let now: Bool?
  var number: Int { ep?.episode ?? 0 }
  var label: String { epFr ?? epTitle ?? "Épisode \(number)" }
}

enum NoteAct: Equatable { case noSubs, normal, exact(Double), undoSync, hideQuiet, once(night: Bool), awake, fullImage }
struct PNote: Identifiable, Equatable {
  let id = UUID()
  let text: String
  let button: String?
  let act: NoteAct?
  let until: Date
  static func == (a: PNote, b: PNote) -> Bool { a.id == b.id }
}
enum FullWhy { case choice, quiet }

/// Réglages d'image, de son et de sous-titres gardés d'une vidéo à l'autre, par profil, sur cet iPhone
enum Tuned {
  static let kept: Set<String> = ["sub-scale", "sub-pos", "sub-color", "sub-border-style", "sub-bold", "sub-ass-override", "brightness", "contrast", "saturation", "gamma", "scale", "deinterlace", "audio-channels"]
  private static func key(_ pid: String?) -> String { "reglages.\(pid ?? "")" }
  static func all(_ pid: String?) -> [String: String] { UserDefaults.standard.dictionary(forKey: key(pid)) as? [String: String] ?? [:] }
  static func save(_ pid: String?, _ prop: String, _ value: String) {
    var a = all(pid)
    a[prop] = value
    UserDefaults.standard.set(a, forKey: key(pid))
  }
  static func clear(_ pid: String?) { UserDefaults.standard.removeObject(forKey: key(pid)) }
}

func code2(_ l: String) -> String {
  let t = ["fre": "fr", "fra": "fr", "french": "fr", "fr-fr": "fr", "fr-ca": "fr", "vff": "fr", "vfq": "fr", "eng": "en", "jpn": "ja", "kor": "ko", "spa": "es", "ger": "de", "deu": "de", "ita": "it", "chi": "zh", "zho": "zh", "por": "pt", "rus": "ru", "ara": "ar"]
  let c = t[l] ?? l
  return c == "und" ? "" : c
}
let speeds: [Double] = [0.75, 1, 1.25, 1.5, 2]
func times(_ v: Double) -> String {
  var s = String(format: "%.2f", v)
  while s.hasSuffix("0") { s.removeLast() }
  if s.hasSuffix(".") { s.removeLast() }
  return "×" + s.replacingOccurrences(of: ".", with: ",")
}

extension PlayerModel {
  var pid: String? { api.profileId }
  var advanced: Bool { lec.adv == true }
  var autoNext: Bool { lec.next ?? Settings.shared.autoNext }

  func say(_ text: String, _ button: String? = nil, _ act: NoteAct? = nil, seconds: Double = 9) {
    if notes.count > 1 { notes.removeFirst() }
    notes.append(PNote(text: text, button: button, act: act, until: Date().addingTimeInterval(seconds)))
  }
  func touched() { chain = 0 }

  // -------------------------------------------------------------- à l'ouverture
  /// réglages gardés, posés avant la première image
  func applyTuned() {
    for (k, v) in Tuned.all(pid) where Tuned.kept.contains(k) { mpv.set(k, v) }
    applyAf()
  }
  func tune(_ prop: String, _ value: String) {
    mpv.set(prop, value)
    if Tuned.kept.contains(prop) { Tuned.save(pid, prop, value) }
  }
  func received(_ l: Lec?) {
    lecKnown = true
    guard let l = l else { return }
    lec = l
    // « tout remettre d'origine » demandé sur un autre appareil
    let k = "reglages-remis.\(pid ?? "")", r = l.reset ?? 0
    if r > UserDefaults.standard.double(forKey: k) {
      if UserDefaults.standard.object(forKey: k) != nil || !Tuned.all(pid).isEmpty { resetTuned() }
      UserDefaults.standard.set(r, forKey: k)
    }
    applyAf()
    let v = l.keep?.speed ?? 1
    mpv.set("speed", v)
    speed = v
  }
  private func resetTuned() {
    Tuned.clear(pid)
    for (k, v) in ["sub-scale": "1", "sub-pos": "100", "sub-color": "#FFFFFFFF", "sub-border-style": "outline-and-shadow", "sub-bold": "no", "sub-ass-override": "scale", "brightness": "0", "contrast": "0", "saturation": "0", "gamma": "0", "scale": "ewa_lanczossharp", "deinterlace": "auto", "audio-channels": "auto-safe"] { mpv.set(k, v) }
  }
  func resetAll() {
    resetTuned()
    lec.night = false
    lec.clear = false
    applyAf()
    api.post("/api/lecteur", ["reset": true])
    UserDefaults.standard.set(Date().timeIntervalSince1970 * 1000 + 60000, forKey: "reglages-remis.\(pid ?? "")")
    show(toast: "Réglages d'origine")
  }

  /// pistes en place : choix de la série, reprise un peu plus tôt, messages
  func memoryReady() {
    syncAt = Date().addingTimeInterval(8)
    let start = request.start ?? startedAt, back = lec.back ?? 0
    if wantBack, back > 0, start > 30, abs(start - (lec.time ?? 0)) < 3 {
      mpv.command(["seek", String(max(0, start - back)), "absolute+exact"])
      say("Reprise \(Int(back)) secondes plus tôt", "Reprendre à l'endroit exact", .exact(start))
    }
    wantBack = false
    guard let k = lec.keep, !followed else { return }
    let subs = mpv.tracks().filter { $0.type == "sub" }, fr = subs.filter { $0.isFrench }
    switch k.sub ?? "auto" {
    case "off": mpv.set("sid", "no")
    case "full": if let t = fr.first(where: { !$0.isForced }) { mpv.set("sid", t.id) } else { askFull(.choice) }
    case "forced": if let t = fr.first(where: { $0.isForced }) { mpv.set("sid", t.id) }
    case let s where s.hasPrefix("l:"): if let t = subs.first(where: { code2($0.lang) == String(s.dropFirst(2)) }) { mpv.set("sid", t.id) }
    default: break
    }
    var w: [String] = []
    if let a = k.audioLang, !a.isEmpty { w.append(MPVTrack.langName(a).lowercased()) }
    switch k.sub ?? "auto" { case "off": w.append("sans sous-titres"); case "full": w.append("sous-titres français"); case "forced": w.append("passages étrangers"); default: break }
    if let v = k.speed, v != 1 { w.append("vitesse " + times(v)) }
    if !w.isEmpty { say("Comme la dernière fois : " + w.joined(separator: ", "), "Revenir au choix normal", .normal) }
  }

  // -------------------------------------------------------------- choix faits à la main
  func keep(audio: String? = nil, sub: String? = nil, speed v: Double? = nil) {
    var k = lec.keep ?? Keep(audioLang: "", sub: "auto", speed: 1)
    if let a = audio { k.audioLang = a }
    if let s = sub { k.sub = s }
    if let v = v { k.speed = v }
    lec.keep = k
    api.post("/api/lecteur/\(request.fileId)", ["audioLang": k.audioLang ?? "", "sub": k.sub ?? "auto", "speed": k.speed ?? 1])
  }
  /// sous-titres qui vont avec cette langue du son, sans aucun choix à la main
  private func following(_ a: MPVTrack) -> MPVTrack? {
    let fr = tracks.filter { $0.type == "sub" && $0.isFrench }
    if a.isFrench { return fr.first { $0.isForced && $0.external } ?? fr.first { $0.isForced } }
    return fr.first { !$0.isForced } ?? fr.first
  }
  /// menu simple : une ligne par langue
  var languages: [MPVTrack] {
    var seen = Set<String>()
    return tracks.filter { $0.type == "audio" }.filter { seen.insert(code2($0.lang)).inserted }
  }
  var currentAudio: MPVTrack? { tracks.first { $0.type == "audio" && $0.id == aid } }
  var frenchFull: MPVTrack? { tracks.first { $0.type == "sub" && $0.isFrench && !$0.isForced } }
  var frenchForced: MPVTrack? { tracks.first { $0.type == "sub" && $0.isFrench && $0.isForced } }

  func chooseAudio(_ a: MPVTrack) {
    guard a.id != aid else { return }
    notes.removeAll()
    mpv.set("aid", a.id)
    aid = a.id
    applyAf()
    let s = following(a)
    if let s = s { mpv.set("sid", s.id) } else { mpv.set("sid", "no") }
    sid = s?.id
    keep(audio: code2(a.lang), sub: "auto")
    let name = MPVTrack.langName(a.lang)
    if a.isFrench { show(toast: s == nil ? name : name + ", passages étrangers traduits") }
    else if let s = s, !s.isForced { say(name + ", avec les sous-titres français", "Sans sous-titres", .noSubs) }
    else { show(toast: name); askFull(.choice) }
    syncAt = Date().addingTimeInterval(8)
  }
  func chooseSub(_ t: MPVTrack?) {
    if let t = t { mpv.set("sid", t.id) } else { mpv.set("sid", "no") }
    sid = t?.id
    let auto = currentAudio.flatMap { following($0) }?.id
    keep(sub: auto == t?.id ? "auto" : t == nil ? "off" : t!.isFrench ? (t!.isForced ? "forced" : "full") : "l:" + code2(t!.lang))
    show(toast: t.map { $0.isFrench ? ($0.isForced ? "Passages étrangers" : "Sous-titres français") : MPVTrack.langName($0.lang) } ?? "Sous-titres masqués")
    syncAt = Date().addingTimeInterval(8)
  }
  func wantFull() { keep(sub: "full"); show(toast: "Le PC prépare les sous-titres…"); askFull(.choice) }

  /// voix plus claires, mode nuit : gardés pour toutes les vidéos du profil
  func setFlag(night: Bool, _ on: Bool) {
    if night { lec.night = on } else { lec.clear = on }
    applyAf()
    api.post("/api/lecteur", [night ? "night" : "clear": on])
    if on { say(night ? "Mode nuit, gardé pour les prochaines vidéos" : "Voix plus claires, gardées pour les prochaines vidéos", "Juste cette fois", .once(night: night)) }
  }
  func setAutoNext(_ on: Bool) { lec.next = on; api.post("/api/lecteur", ["next": on]) }

  // -------------------------------------------------------------- son : voix, égaliseur, nuit, volume égal
  static let eqFreqs = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
  var eq: [Double] {
    get { let v = (Tuned.all(pid)["eq"] ?? "").split(separator: " ").compactMap { Double($0) }; return v.count == 10 ? v : Array(repeating: 0, count: 10) }
    set { Tuned.save(pid, "eq", newValue.map { String($0) }.joined(separator: " ")); applyAf() }
  }
  var norm: Bool {
    get { Tuned.all(pid)["norm"] == "yes" }
    set { Tuned.save(pid, "norm", newValue ? "yes" : "no"); applyAf() }
  }
  func applyAf() {
    var f: [String] = []
    if lec.clear == true {
      let mix = (currentAudio?.channels ?? 2) > 2 ? "pan=stereo|FL=0.6*FC+0.3*FL+0.15*BL+0.15*SL|FR=0.6*FC+0.3*FR+0.15*BR+0.15*SR," : ""
      f.append("lavfi=[\(mix)volume=-3dB,bass=g=-5:f=160,equalizer=f=2400:t=q:w=0.8:g=6,treble=g=1:f=6500]")
    }
    let bands = zip(PlayerModel.eqFreqs, eq).filter { abs($0.1) > 0.05 }.map { "equalizer=f=\($0.0):t=o:w=1:g=\(String(format: "%.1f", $0.1))" }
    if !bands.isEmpty { f.append("lavfi=[\(bands.joined(separator: ","))]") }
    if lec.night == true { f.append("lavfi=[acompressor=threshold=-24dB:ratio=6:attack=5:release=200:makeup=6]") }
    if norm { f.append("lavfi=[dynaudnorm=f=250:g=15:p=0.9]") }
    let s = f.joined(separator: ",")
    if s != afNow { afNow = s; mpv.set("af", s) }
  }

  // -------------------------------------------------------------- sous-titres français gardés sur le PC
  func askFull(_ why: FullWhy) {
    guard serverHasFull else { if why == .quiet { noQuiet = true }; return }
    if why == .quiet { quietBusy = true }
    let id = request.fileId
    Task { @MainActor in
      let path = await api.fullSub(id)
      guard request.fileId == id else { return }
      if why == .quiet { quietBusy = false }
      guard let p = path else { if why == .quiet { noQuiet = true }; return }
      if frenchFull == nil { mpv.command(["sub-add", p, "auto", "Français", "fr"]) }
      refreshTracks()
      guard let t = frenchFull else { return }
      if why == .quiet { quietOn(t.id); return }
      if sid != nil { return } // choisi autre chose entre-temps
      mpv.set("sid", t.id)
      sid = t.id
      if let a = currentAudio, !a.isFrench { say(MPVTrack.langName(a.lang) + ", avec les sous-titres français", "Sans sous-titres", .noSubs) }
    }
  }

  // -------------------------------------------------------------- quatre fois par seconde
  func autoTick() {
    let now = Date()
    if notes.contains(where: { $0.until <= now }) { notes.removeAll { $0.until <= now } }
    if let s = still { stillLeft = max(0, Int(s.timeIntervalSince(now).rounded(.up))); if s <= now { still = nil; close() }; return }
    if let at = sleepAt {
      if now >= at { sleepAt = nil; close(); return }
      if at.timeIntervalSince(now) < 60, !sleepSaid { sleepSaid = true; say("Arrêt automatique dans une minute", "Continuer", .awake, seconds: at.timeIntervalSince(now)) }
    }
    guard tracksDone else { return }
    quietTick(now)
    jerkTick(now)
    if let at = syncAt, now >= at {
      syncAt = nil
      guard let t = tracks.first(where: { $0.type == "sub" && $0.id == sid }), t.isFrench, !t.isForced, !["hdmv_pgs_subtitle", "dvd_subtitle"].contains(t.codec), mpv.double("sub-delay") == 0 else { return }
      let id = request.fileId, lang = code2(currentAudio?.lang ?? "")
      Task { @MainActor in
        guard let off = await api.autoSync(id, lang: lang), request.fileId == id, abs(off) >= 0.05, mpv.double("sub-delay") == 0 else { return }
        mpv.set("sub-delay", off)
        say("Sous-titres recalés sur les voix", "Annuler", .undoSync)
      }
    }
  }
  /// son coupé ou presque (boutons de l'iPhone compris) : sous-titres français, jusqu'au retour du son
  private func quietTick(_ now: Date) {
    let low = mpv.double("volume") < 5 || AVAudioSession.sharedInstance().outputVolume < 0.01
    if !low {
      lowAt = nil
      if quiet { quiet = false; notes.removeAll { $0.act == .hideQuiet }; restoreQuiet() }
      return
    }
    let at = lowAt ?? now
    lowAt = at
    if quiet || noQuiet || quietBusy || paused || now.timeIntervalSince(at) < 1.5 { return }
    if let t = tracks.first(where: { $0.type == "sub" && $0.id == sid }), !t.isForced { return }
    if let t = frenchFull { quietOn(t.id) } else { askFull(.quiet) }
  }
  private func quietOn(_ id: Int) {
    guard lowAt != nil else { return }
    quietBack = sid
    quiet = true
    mpv.set("sid", id)
    sid = id
    say("Son coupé : sous-titres affichés", "Les cacher", .hideQuiet)
  }
  private func restoreQuiet() {
    if let b = quietBack { mpv.set("sid", b) } else { mpv.set("sid", "no") }
    sid = quietBack
  }
  /// saccades pendant une vingtaine de secondes : image calculée plus simplement
  private func jerkTick(_ now: Date) {
    guard !eased, now.timeIntervalSince(jerkAt) >= 5 else { return }
    let n = mpv.int("frame-drop-count") + mpv.int("decoder-frame-drop-count"), t = position, fps = mpv.double("container-fps")
    let was = jerkWas
    jerkAt = now
    jerkWas = (n, t)
    guard let w = was, n >= w.0, t - w.1 > 2.5, t - w.1 < 9, fps > 1, !paused, speed <= 1.3, !suspended else { return }
    jerkBad = Double(n - w.0) / (fps * (t - w.1)) > 0.15 ? jerkBad + 1 : max(0, jerkBad - 1)
    guard jerkBad >= 4 else { return }
    eased = true
    for (k, v) in [("deband", "no"), ("interpolation", "no"), ("video-sync", "audio"), ("scale", "bilinear"), ("cscale", "bilinear"), ("dscale", "bilinear"), ("hdr-compute-peak", "no")] { mpv.set(k, v) }
    say("Ça saccade : image calculée plus simplement", "Remettre comme avant", .fullImage, seconds: 12)
  }

  // -------------------------------------------------------------- suite, « Tu regardes encore ? », arrêt automatique
  /// épisode suivant lancé tout seul ; après trois sans toucher à rien, la question d'abord
  func chainNext() {
    if still != nil { return }
    if chain >= 3 {
      nextCountdown = nil
      mpv.set("pause", true)
      stillLeft = 90
      still = Date().addingTimeInterval(90)
      return
    }
    chain += 1
    playNext()
  }
  func goOn() { still = nil; chain = 0; mpv.set("pause", false); playNext() }
  func setSleep(minutes: Int?, end: Bool = false) {
    sleepSaid = false
    sleepEnd = end
    sleepAt = minutes.map { Date().addingTimeInterval(Double($0) * 60) }
    if end { nextCountdown = nil }
  }
  var sleepName: String {
    if sleepEnd { return eps.isEmpty ? "Fin de la vidéo" : "Fin de l'épisode" }
    return sleepAt.map { "\(max(1, Int(($0.timeIntervalSinceNow / 60).rounded(.up)))) min" } ?? "Non"
  }
  func open(_ e: EpInfo) {
    touched()
    let resume = (e.seen ?? 0) > 0 && (e.seen ?? 0) < 100
    playFile(id: e.id, name: e.name, title: epTitle(e), start: resume ? nil : 0)
  }
  func epTitle(_ e: EpInfo) -> String? {
    guard let s = e.show, let n = e.ep?.episode else { return nil }
    return "\(s) – S\(e.ep?.season ?? 1) · Ép. \(n)"
  }

  func act(_ n: PNote) {
    notes.removeAll { $0.id == n.id }
    touched()
    switch n.act {
    case .noSubs: chooseSub(nil)
    case .exact(let t): seek(to: t)
    case .undoSync: mpv.set("sub-delay", 0.0); api.post("/api/suboff/\(request.fileId)", ["offset": 0])
    case .hideQuiet: noQuiet = true; if quiet { quiet = false; restoreQuiet() }
    case .once(let night): api.post("/api/lecteur", [night ? "night" : "clear": false])
    case .awake: setSleep(minutes: nil)
    case .fullImage:
      let s = Settings.shared
      for (k, v) in [("deband", s.deband ? "yes" : "no"), ("interpolation", s.smooth ? "yes" : "no"), ("video-sync", s.smooth ? "display-resample" : "audio"), ("scale", Tuned.all(pid)["scale"] ?? "ewa_lanczossharp"), ("cscale", "ewa_lanczossharp"), ("dscale", "mitchell"), ("hdr-compute-peak", "yes")] { mpv.set(k, v) }
    case .normal:
      keep(audio: "", sub: "auto", speed: 1)
      lec.keep = nil
      mpv.set("speed", 1.0)
      let id = request.fileId
      Task { @MainActor in
        try? await Task.sleep(nanoseconds: 400_000_000) // la mémoire est effacée avant de redemander les pistes du profil
        guard let t = await api.tracks(id), request.fileId == id else { return }
        mpv.applyInitialTracks(serverAudio: t.audio, keep: nil)
        refreshTracks()
        applyAf()
      }
    case nil: break
    }
  }
}
