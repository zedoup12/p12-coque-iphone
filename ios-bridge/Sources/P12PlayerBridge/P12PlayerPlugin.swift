// Pont Tauri → lecteur natif iPhone / iPad.
// Commandes appelées par src/mobile.rs : play, stop, cookie, device, chromecasts, awake, info, openUrl.
// Le lecteur vit dans l'app (MPVKit) : on l'appelle par le runtime Objective-C
// (classe P12NativeLauncher, méthode de classe play:from:), sans dépendance de module.
import Foundation
import Tauri
import UIKit
import UserNotifications
import WebKit

struct OpenUrlArgs: Decodable { let url: String }
struct RemindArgs: Decodable { let expire: Double }
struct AwakeArgs: Decodable { let on: Bool }
struct SearchArgs: Decodable { let ms: Int }
struct CastFound: Encodable { let ip: String; let port: Int; let txt: [String: String] }
struct CastList: Encodable { let list: [CastFound] }

class P12PlayerPlugin: Plugin {
  weak var webview: WKWebView?
  var closeObserver: NSObjectProtocol?

  override func load(webview: WKWebView) {
    self.webview = webview
    closeObserver = NotificationCenter.default.addObserver(
      forName: Notification.Name("P12NativeClosed"), object: nil, queue: .main
    ) { [weak self] note in
      // bouton AirPlay : la vidéo continue dans le lecteur du site, au même endroit
      if let v = note.userInfo?["airplay"] as? [String: Any],
        let json = try? JSONSerialization.data(withJSONObject: v), let text = String(data: json, encoding: .utf8)
      {
        self?.webview?.evaluateJavaScript("window.__p12airplay && window.__p12airplay(\(text))")
        return
      }
      // le site rafraîchit « Reprendre » / « Vu »
      self?.webview?.evaluateJavaScript("window.__p12onNativeClosed && window.__p12onNativeClosed()")
    }
  }

  @objc public func play(_ invoke: Invoke) throws {
    guard var job = try? JSONSerialization.jsonObject(with: Data(invoke.getRawArgs().utf8)) as? [String: Any] else {
      return invoke.reject("Paramètres invalides")
    }
    DispatchQueue.main.async {
      self.access { cookie in
        if (job["cookie"] as? String) == nil, let c = cookie { job["cookie"] = c }
        guard let host = invoke.presentingViewController() ?? self.manager.viewController else {
          return invoke.reject("Écran introuvable")
        }
        guard let cls = NSClassFromString("P12NativeLauncher") as? NSObject.Type,
          let json = try? JSONSerialization.data(withJSONObject: job),
          let text = String(data: json, encoding: .utf8)
        else { return invoke.reject("Lecteur natif absent") }
        _ = cls.perform(NSSelectorFromString("play:from:"), with: text as NSString, with: host)
        invoke.resolve()
      }
    }
  }

  /// Changer d'appareil : ferme le lecteur ouvert (sans effet s'il n'y en a pas)
  @objc public func stop(_ invoke: Invoke) {
    DispatchQueue.main.async {
      if let cls = NSClassFromString("P12NativeLauncher") as? NSObject.Type { _ = cls.perform(NSSelectorFromString("stop")) }
      invoke.resolve()
    }
  }

  /// Accès retenu par la page : valeur de « p12auth », suivie du pass de l'appareil « p12door » s'il est passé par internet
  /// (les appels écrivent « p12auth=<valeur> » : la valeur porte la suite de l'en-tête Cookie)
  private func access(_ done: @escaping (String?) -> Void) {
    let store = self.webview?.configuration.websiteDataStore.httpCookieStore
      ?? WKWebsiteDataStore.default().httpCookieStore
    store.getAllCookies { cookies in
      let ours = cookies.filter { $0.domain.hasSuffix("p12stream.fr") }
      guard let c = ours.first(where: { $0.name == "p12auth" }) else { return done(nil) }
      if let d = ours.first(where: { $0.name == "p12door" }) { done("\(c.value); p12door=\(d.value)") } else { done(c.value) }
    }
  }

  @objc public func cookie(_ invoke: Invoke) {
    DispatchQueue.main.async {
      self.access { c in
        var out: JsonObject = [:]
        if let c = c { out["cookie"] = c }
        invoke.resolve(out)
      }
    }
  }

  @objc public func device(_ invoke: Invoke) {
    DispatchQueue.main.async {
      var out: JsonObject = [:]
      out["id"] = UIDevice.current.identifierForVendor?.uuidString ?? ""
      out["name"] = UIDevice.current.name
      invoke.resolve(out)
    }
  }

  /// Écran gardé allumé pendant qu'une télé passe par l'iPhone ; jamais rendu à la veille sous le lecteur vidéo
  @objc public func awake(_ invoke: Invoke) throws {
    let on = try invoke.parseArgs(AwakeArgs.self).on
    DispatchQueue.main.async {
      if on || self.manager.viewController?.presentedViewController == nil { UIApplication.shared.isIdleTimerDisabled = on }
      invoke.resolve()
    }
  }

  private var search: CastSearch?
  @objc public func chromecasts(_ invoke: Invoke) throws {
    let ms = try invoke.parseArgs(SearchArgs.self).ms
    DispatchQueue.main.async {
      let s = CastSearch()
      self.search = s
      s.run(seconds: Double(ms) / 1000) { invoke.resolve(CastList(list: $0)) }
    }
  }

  /// Date d'expiration de la signature (renouvelée tous les 7 jours)
  @objc public func info(_ invoke: Invoke) {
    var out: JsonObject = [:]
    if let exp = SigningInfo.expirationDate() {
      out["expires"] = ISO8601DateFormatter().string(from: exp)
      out["hoursLeft"] = Int(exp.timeIntervalSinceNow / 3600)
    }
    out["bundleId"] = Bundle.main.bundleIdentifier ?? ""
    out["build"] = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? ""
    invoke.resolve(out)
  }

  /// Compte à rebours avant l'arrêt de l'appli : relancé à chaque ouverture avec la vraie date de fin (donnée par le serveur,
  /// car un renouvellement ne change pas le fichier de signature de l'appli). Alertes locales : elles partent même PC éteint.
  @objc public func remind(_ invoke: Invoke) throws {
    let end = Date(timeIntervalSince1970: try invoke.parseArgs(RemindArgs.self).expire)
    Reminder.plan(end)
    invoke.resolve()
  }

  /// Ouvre une adresse hors de l'appli
  @objc public func openUrl(_ invoke: Invoke) throws {
    let args = try invoke.parseArgs(OpenUrlArgs.self)
    guard let url = URL(string: args.url) else { return invoke.reject("Adresse invalide") }
    DispatchQueue.main.async {
      UIApplication.shared.open(url) { ok in ok ? invoke.resolve() : invoke.reject("Impossible d'ouvrir \(args.url)") }
    }
  }
}

@_cdecl("init_plugin_p12player")
func initPlugin() -> Plugin {
  return P12PlayerPlugin()
}

enum Reminder {
  static let steps: [(id: String, hours: Double, title: String)] = [
    ("p12-fin-48", 48, "P12Stream s'arrête dans 2 jours"),
    ("p12-fin-24", 24, "P12Stream s'arrête demain"),
    ("p12-fin-4", 4, "P12Stream s'arrête dans 4 heures"),
  ]
  static func plan(_ end: Date) {
    let center = UNUserNotificationCenter.current()
    center.requestAuthorization(options: [.alert, .sound]) { ok, _ in
      center.removePendingNotificationRequests(withIdentifiers: steps.map { $0.id })
      center.removeDeliveredNotifications(withIdentifiers: steps.map { $0.id })
      // date absurde (plus de 8 jours) : on ne prévoit rien plutôt qu'une fausse alerte
      guard ok, end.timeIntervalSinceNow < 8 * 86_400 else { return }
      for s in steps {
        let wait = end.timeIntervalSinceNow - s.hours * 3600
        guard wait > 60 else { continue }
        let c = UNMutableNotificationContent()
        c.title = s.title
        c.body = "Allume le PC de la maison et garde cet iPhone sur le Wi-Fi, déverrouillé. Le renouvellement se fait tout seul."
        c.sound = .default
        center.add(UNNotificationRequest(identifier: s.id, content: c, trigger: UNTimeIntervalNotificationTrigger(timeInterval: wait, repeats: false)))
      }
    }
  }
}

enum SigningInfo {
  /// Lit embedded.mobileprovision (plist entouré d'une signature CMS)
  static func expirationDate() -> Date? {
    guard let path = Bundle.main.path(forResource: "embedded", ofType: "mobileprovision"),
      let data = FileManager.default.contents(atPath: path),
      let text = String(data: data, encoding: .isoLatin1),
      let start = text.range(of: "<?xml"), let end = text.range(of: "</plist>")
    else { return nil }
    let plist = String(text[start.lowerBound..<end.upperBound])
    guard let pd = plist.data(using: .isoLatin1),
      let dict = try? PropertyListSerialization.propertyList(from: pd, format: nil) as? [String: Any]
    else { return nil }
    return dict["ExpirationDate"] as? Date
  }
}

/// Chromecast du réseau, par le service d'annonces d'Apple (Bonjour), le seul permis sans autorisation spéciale
final class CastSearch: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
  private let browser = NetServiceBrowser()
  private var services: [NetService] = []

  func run(seconds: Double, done: @escaping ([CastFound]) -> Void) {
    browser.delegate = self
    browser.searchForServices(ofType: "_googlecast._tcp.", inDomain: "local.")
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
      self.browser.stop()
      var list: [CastFound] = []
      for s in self.services {
        s.stop()
        guard let ip = CastSearch.ipv4(s), s.port > 0 else { continue }
        var txt: [String: String] = [:]
        for (k, v) in NetService.dictionary(fromTXTRecord: s.txtRecordData() ?? Data()) {
          if let t = String(data: v, encoding: .utf8) { txt[k] = t }
        }
        list.append(CastFound(ip: ip, port: s.port, txt: txt))
      }
      done(list)
    }
  }

  func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
    services.append(service)
    service.delegate = self
    service.resolve(withTimeout: 5)
  }

  private static func ipv4(_ s: NetService) -> String? {
    for d in s.addresses ?? [] {
      var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
      let ok = d.withUnsafeBytes { (p: UnsafeRawBufferPointer) -> Bool in
        guard let a = p.baseAddress?.assumingMemoryBound(to: sockaddr.self), a.pointee.sa_family == sa_family_t(AF_INET) else { return false }
        return getnameinfo(a, socklen_t(d.count), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0
      }
      if ok { return String(cString: host) }
    }
    return nil
  }
}
