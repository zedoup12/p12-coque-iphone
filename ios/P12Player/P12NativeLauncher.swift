// Point d'entrée du lecteur natif, appelé par le pont Tauri (ios-bridge) via le runtime Objective-C.
import UIKit

struct PlayRequestArgs: Decodable {
  let fileId: String
  let name: String
  let category: String?
  let title: String?
  let poster: String?
  let start: Double?
  let profileId: String?
  let ptoken: String?
}

struct PlayArgs: Decodable {
  let base: String
  let cookie: String?
  /// passage local de l'appli vers la vidéo en direct du PC (src/direct.rs), sinon nil
  let gate: String?
  let req: PlayRequestArgs
}

@objc(P12NativeLauncher)
public final class P12NativeLauncher: NSObject {
  private static weak var current: PlayerViewController?

  /// La vidéo continue sur un autre appareil : le lecteur se ferme, le site est prévenu comme d'habitude
  @MainActor @objc(stop)
  public static func stop() {
    current?.model?.close()
  }

  @objc(play:from:)
  public static func play(_ json: NSString, from host: UIViewController) {
    guard let data = (json as String).data(using: .utf8),
      let args = try? JSONDecoder().decode(PlayArgs.self, from: data)
    else { return }
    let api = P12Api(base: args.base, cookie: args.cookie, gate: args.gate, profileId: args.req.profileId, ptoken: args.req.ptoken)
    let vc = PlayerViewController(api: api, request: args.req) { airplay in
      NotificationCenter.default.post(name: Notification.Name("P12NativeClosed"), object: nil, userInfo: airplay.map { ["airplay": $0] })
    }
    vc.modalPresentationStyle = .fullScreen
    current = vc
    host.present(vc, animated: true)
  }
}
