// Moteur libmpv (MPVKit) : rendu Metal via MoltenVK (gpu-next), décodage matériel VideoToolbox.
import Foundation
import Libmpv
import QuartzCore
import UIKit

/// Couche Metal dans laquelle mpv dessine. Une taille de 1×1 au démarrage fait planter MoltenVK : on l'ignore.
final class MPVMetalLayer: CAMetalLayer {
  override var drawableSize: CGSize {
    get { super.drawableSize }
    set { if Int(newValue.width) > 1 && Int(newValue.height) > 1 { super.drawableSize = newValue } }
  }
  // MoltenVK change le mode HDR depuis un autre fil : on le ramène sur le fil principal
  override var wantsExtendedDynamicRangeContent: Bool {
    get { super.wantsExtendedDynamicRangeContent }
    set {
      if Thread.isMainThread { super.wantsExtendedDynamicRangeContent = newValue }
      else { DispatchQueue.main.sync { super.wantsExtendedDynamicRangeContent = newValue } }
    }
  }
}

struct MPVTrack: Identifiable, Equatable {
  let id: Int
  let type: String
  let ffIndex: Int
  let lang: String
  let title: String
  let codec: String
  let channels: Int
  let forced: Bool
  let isDefault: Bool
  let external: Bool

  static let frCodes: Set<String> = ["fr", "fre", "fra", "fr-fr", "fr-ca", "french", "vff", "vfq"]
  var isFrench: Bool { MPVTrack.frCodes.contains(lang) || ((lang.isEmpty || lang == "und") && title.lowercased().contains("fr")) }
  var isForced: Bool { forced || title.lowercased().contains("forc") }

  var label: String {
    var parts = [MPVTrack.langName(lang)]
    if type == "audio" {
      parts.append("\(MPVTrack.codecName(codec)) \(MPVTrack.channelName(channels))".trimmingCharacters(in: .whitespaces))
    } else {
      if isForced { parts.append("forcés") }
      parts.append(MPVTrack.codecName(codec))
      if external { parts.append("externe") }
    }
    let t = title.lowercased()
    if !title.isEmpty && t != "stereo" && t != "surround" { parts.append(String(title.prefix(40))) }
    return parts.joined(separator: " · ")
  }

  static func langName(_ c: String) -> String {
    switch c {
    case "fr", "fre", "fra", "fr-fr", "french": return "Français"
    case "fr-ca", "vfq": return "Français (Québec)"
    case "en", "eng": return "Anglais"
    case "ja", "jpn": return "Japonais"
    case "ko", "kor": return "Coréen"
    case "es", "spa": return "Espagnol"
    case "de", "ger", "deu": return "Allemand"
    case "it", "ita": return "Italien"
    case "zh", "chi", "zho": return "Chinois"
    case "pt", "por": return "Portugais"
    case "ru", "rus": return "Russe"
    case "ar", "ara": return "Arabe"
    case "", "und": return "Langue inconnue"
    default: return c.uppercased()
    }
  }
  static func codecName(_ c: String) -> String {
    switch c {
    case "eac3": return "Dolby Digital+"
    case "ac3": return "Dolby Digital"
    case "truehd": return "Dolby TrueHD"
    case "dts": return "DTS"
    case "aac": return "AAC"
    case "flac": return "FLAC"
    case "opus": return "Opus"
    case "subrip": return "SRT"
    case "ass": return "ASS"
    case "hdmv_pgs_subtitle": return "PGS"
    case "webvtt": return "VTT"
    case "dvd_subtitle": return "VobSub"
    default: return c.uppercased()
    }
  }
  static func channelName(_ n: Int) -> String {
    switch n { case 0: return ""; case 1: return "mono"; case 2: return "stéréo"; case 6: return "5.1"; case 8: return "7.1"; default: return "multi" }
  }
}

final class MPV {
  private(set) var handle: OpaquePointer?
  private let queue = DispatchQueue(label: "p12.mpv", qos: .userInitiated)
  var onEvent: ((mpv_event_id) -> Void)?

  init(layer: MPVMetalLayer, headers: String) throws {
    guard let h = mpv_create() else { throw NSError(domain: "mpv", code: 1) }
    handle = h
    var l = layer
    mpv_set_option(h, "wid", MPV_FORMAT_INT64, &l)
    let s = Settings.shared
    let opts: [(String, String)] = [
      ("vo", "gpu-next"),
      ("gpu-api", "vulkan"),
      ("gpu-context", "moltenvk"),
      ("hwdec", s.hwdec ? "videotoolbox" : "no"),
      ("video-rotate", "no"),
      ("target-colorspace-hint", s.hdr ? "yes" : "no"), // HDR / Dolby Vision sur écran XDR
      ("tone-mapping", s.toneMapping),
      ("hdr-compute-peak", "yes"),
      ("deband", s.deband ? "yes" : "no"),
      ("video-sync", s.smooth ? "display-resample" : "audio"),
      ("interpolation", s.smooth ? "yes" : "no"),
      ("tscale", "oversample"),
      ("scale", "ewa_lanczossharp"),
      ("cscale", "ewa_lanczossharp"),
      ("dscale", "mitchell"),
      ("dither-depth", "auto"),
      ("keep-open", "yes"),
      ("cache", "yes"),
      ("demuxer-max-bytes", "\(s.cacheMB)MiB"),
      ("demuxer-max-back-bytes", "128MiB"),
      ("demuxer-readahead-secs", "120"),
      ("network-timeout", "30"),
      // coupure ou redémarrage du serveur : la vidéo se reconnecte toute seule
      ("stream-lavf-o", "reconnect=1,reconnect_on_network_error=1,reconnect_on_http_error=5xx,reconnect_delay_max=15"),
      ("audio-channels", "auto-safe"),
      ("volume-max", "200"),
      ("sid", "no"),
      ("sub-auto", "no"),
      ("sub-scale", String(s.subScale)),
      ("sub-font", "Helvetica Neue"),
      ("sub-font-size", "46"),
      ("sub-border-size", "2.6"),
      ("sub-shadow-offset", "1"),
      ("sub-ass-override", "scale"),
      ("sub-use-margins", "yes"),
      ("http-header-fields", headers),
      ("input-default-bindings", "no"),
      ("osc", "no"),
      ("terminal", "no"),
      ("msg-level", "all=warn"),
    ]
    for (k, v) in opts { mpv_set_option_string(h, k, v) }
    if mpv_initialize(h) < 0 { throw NSError(domain: "mpv", code: 2) }
    mpv_set_wakeup_callback(h, { ctx in
      guard let ctx = ctx else { return }
      let me = Unmanaged<MPV>.fromOpaque(ctx).takeUnretainedValue()
      me.queue.async { me.drain() }
    }, Unmanaged.passUnretained(self).toOpaque())
  }

  private func drain() {
    while let h = handle {
      guard let ev = mpv_wait_event(h, 0) else { break }
      let id = ev.pointee.event_id
      if id == MPV_EVENT_NONE { break }
      let cb = onEvent
      DispatchQueue.main.async { cb?(id) } // seul l'identifiant sort de ce fil : l'évènement lui-même est réutilisé par mpv
      if id == MPV_EVENT_SHUTDOWN { break }
    }
  }

  func destroy() {
    guard let h = handle else { return }
    handle = nil
    mpv_set_wakeup_callback(h, nil, nil)
    queue.async { mpv_terminate_destroy(h) }
  }

  // ---- commandes et propriétés
  func command(_ args: [String]) {
    guard let h = handle else { return }
    var cargs = args.map { strdup($0) }
    cargs.append(nil)
    var ptrs = cargs.map { UnsafePointer($0) }
    mpv_command(h, &ptrs)
    for p in cargs { free(p) }
  }
  func set(_ name: String, _ value: String) { if let h = handle { mpv_set_property_string(h, name, value) } }
  func set(_ name: String, _ value: Double) { if let h = handle { var v = value; mpv_set_property(h, name, MPV_FORMAT_DOUBLE, &v) } }
  func set(_ name: String, _ value: Int) { if let h = handle { var v = Int64(value); mpv_set_property(h, name, MPV_FORMAT_INT64, &v) } }
  func set(_ name: String, _ value: Bool) { if let h = handle { var v: Int32 = value ? 1 : 0; mpv_set_property(h, name, MPV_FORMAT_FLAG, &v) } }

  func double(_ name: String) -> Double {
    guard let h = handle else { return 0 }
    var v = 0.0
    mpv_get_property(h, name, MPV_FORMAT_DOUBLE, &v)
    return v
  }
  func int(_ name: String) -> Int {
    guard let h = handle else { return 0 }
    var v: Int64 = 0
    mpv_get_property(h, name, MPV_FORMAT_INT64, &v)
    return Int(v)
  }
  func flag(_ name: String) -> Bool {
    guard let h = handle else { return false }
    var v: Int32 = 0
    mpv_get_property(h, name, MPV_FORMAT_FLAG, &v)
    return v != 0
  }
  func string(_ name: String) -> String {
    guard let h = handle, let c = mpv_get_property_string(h, name) else { return "" }
    defer { mpv_free(c) }
    return String(cString: c)
  }
  /// Piste choisie (aid / sid) : nil si « no »
  func trackId(_ name: String) -> Int? {
    let s = string(name)
    return Int(s)
  }

  func tracks() -> [MPVTrack] {
    let n = int("track-list/count")
    return (0..<n).map { i in
      let p = { (k: String) in "track-list/\(i)/\(k)" }
      return MPVTrack(
        id: int(p("id")), type: string(p("type")), ffIndex: Int(string(p("ff-index"))) ?? -1,
        lang: string(p("lang")).lowercased(), title: string(p("title")), codec: string(p("codec")),
        channels: int(p("demux-channel-count")), forced: flag(p("forced")), isDefault: flag(p("default")),
        external: flag(p("external")))
    }
  }

  /// Sous-titres français rangés dans un fichier à part sur le PC
  func addSideSub(_ url: String, audioIsFrench: Bool) {
    if tracks().contains(where: { $0.type == "sub" && $0.external && $0.isFrench }) { return }
    command(["sub-add", url, "auto", audioIsFrench ? "Français forcés (fichier à part)" : "Français (fichier à part)", "fr"])
  }

  /// Choix au chargement, fidèle au serveur : son du profil (VF / VOSTFR), puis sous-titres français
  /// complets si le son n'est pas français, « forcés » sinon. `keep` : choix fait sur l'épisode précédent.
  func applyInitialTracks(serverAudio: Int?, keep: (audio: String, sub: String)?) {
    let all = tracks()
    let audios = all.filter { $0.type == "audio" }
    let subs = all.filter { $0.type == "sub" }
    var audio: MPVTrack? = nil
    if let k = keep { audio = audios.first { $0.lang == k.audio } }
    if audio == nil, let ix = serverAudio { audio = audios.first { $0.ffIndex == ix } }
    if let a = audio { set("aid", a.id) }
    if let k = keep {
      if k.sub == "no" { set("sid", "no"); return }
      if let t = subs.first(where: { $0.lang == k.sub && !$0.isForced }) ?? subs.first(where: { $0.lang == k.sub }) { set("sid", t.id); return }
    }
    let fr = subs.filter { $0.isFrench }
    let pick = (audio?.isFrench ?? false) ? (fr.first { $0.isForced && $0.external } ?? fr.first { $0.isForced }) : (fr.first { !$0.isForced } ?? fr.first)
    if let t = pick { set("sid", t.id) } else { set("sid", "no") }
  }
}
