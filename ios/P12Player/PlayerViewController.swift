// Écran du lecteur : vidéo mpv (Metal) + interface SwiftUI par-dessus, gestes tactiles, écran verrouillé.
import AVFoundation
import Libmpv
import MediaPlayer
import SwiftUI
import UIKit

final class PlayerModel: ObservableObject {
  let api: P12Api
  let mpv: MPV
  var request: PlayRequestArgs
  let onClose: ([String: Any]?) -> Void
  weak var host: UIViewController?

  @Published var title = ""
  @Published var position = 0.0
  @Published var duration = 0.0
  @Published var cached = 0.0
  @Published var paused = false
  @Published var buffering = true
  @Published var loaded = false
  @Published var controlsVisible = true
  @Published var speed = 1.0
  @Published var volume = 100.0
  @Published var tracks: [MPVTrack] = []
  @Published var aid: Int? = nil
  @Published var sid: Int? = nil
  @Published var secondarySid: Int? = nil
  @Published var segments: Segments? = nil
  @Published var next: NextFile? = nil
  @Published var nextCountdown: Double? = nil
  @Published var toast: String? = nil
  @Published var scrubTime: Double? = nil
  @Published var trick: TrickMeta? = nil
  @Published var trickSheets: [Int: UIImage] = [:]
  @Published var sleepAt: Date? = nil
  @Published var locked = false
  @Published var chapters: [(title: String, time: Double)] = []
  @Published var ab: (Double?, Double?) = (nil, nil)
  // automatismes (Memoire.swift)
  @Published var lec = Lec()
  @Published var notes: [PNote] = []
  @Published var eps: [EpInfo] = []
  @Published var epArt: [String: UIImage] = [:]
  @Published var still: Date? = nil
  @Published var stillLeft = 90
  @Published var sleepEnd = false
  var sleepSaid = false
  var chain = 0
  var lecKnown = false
  var followed = false // choix repris de l'épisode précédent
  var wantBack = true
  var startedAt = 0.0
  var syncAt: Date? = nil
  var lowAt: Date? = nil
  var quiet = false
  var quietBack: Int? = nil
  var quietBusy = false
  var noQuiet = false
  var eased = false
  var jerkAt = Date()
  var jerkWas: (Int, Double)? = nil
  var jerkBad = 0
  var afNow = ""
  var tracksDone: Bool { tracksApplied }
  var suspended: Bool { suspendedVid != nil }
  var serverHasFull: Bool { (serverTracks ?? nil)?.hasFullSub == true }

  private var loadingSheets = Set<Int>()
  private var serverTracks: ServerTracks?? = nil // nil = pas encore reçu
  private var tracksApplied = false
  private var loadStart = Date()
  private var keepChoice: (audio: String, sub: String)? = nil
  private var introSkipped = false
  private var recapSkipped = false
  private var slowTold = false
  private var nextCancelled = false
  private var nextCardStart: Date? = nil
  private var lastSave = Date()
  private var hideWork: DispatchWorkItem?
  private var toastWork: DispatchWorkItem?
  private var timer: Timer?

  init(api: P12Api, mpv: MPV, request: PlayRequestArgs, onClose: @escaping ([String: Any]?) -> Void) {
    self.api = api
    self.mpv = mpv
    self.request = request
    self.onClose = onClose
    mpv.onEvent = { [weak self] id in self?.event(id) }
    timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
    applyTuned()
    load(request)
    scheduleHide()
  }

  // ------------------------------------------------------------------ fichier
  func load(_ r: PlayRequestArgs) {
    request = r
    title = r.title ?? cleanName(r.name)
    loaded = false; buffering = true; tracksApplied = false; serverTracks = nil; loadStart = Date()
    segments = nil; next = nil; nextCountdown = nil; nextCardStart = nil; nextCancelled = false; introSkipped = false; recapSkipped = false; slowTold = false
    trick = nil; trickSheets = [:]; loadingSheets = []; ab = (nil, nil)
    lec.keep = nil; lec.back = nil; lec.time = nil; lecKnown = false; notes = []; eps = []; epArt = [:]; still = nil
    syncAt = nil; lowAt = nil; quiet = false; quietBack = nil; quietBusy = false; noQuiet = false; jerkWas = nil; jerkBad = 0; startedAt = 0
    mpv.set("ab-loop-a", "no"); mpv.set("ab-loop-b", "no")
    mpv.set("force-media-title", title)
    let fileId = r.fileId
    Task { @MainActor in
      let start: Double
      if let s = r.start { start = s } else { start = await api.savedPosition(fileId) ?? 0 }
      startedAt = start
      mpv.set("start", String(start))
      mpv.command(["loadfile", api.stream(fileId), "replace"])
    }
    Task { @MainActor in
      let l = await api.lecteur(fileId)
      guard request.fileId == fileId else { return }
      received(l)
      applyTracksIfReady()
      let e = await api.episodes(fileId)
      if request.fileId == fileId { eps = e }
    }
    Task { @MainActor in
      let t = await api.tracks(fileId)
      guard request.fileId == fileId else { return }
      serverTracks = .some(t)
      applyTracksIfReady()
      let n = await api.next(fileId)
      guard request.fileId == fileId else { return }
      next = n
      for wait in [0.0, 15, 30, 60, 120] {
        try? await Task.sleep(nanoseconds: UInt64(wait * 1e9))
        let found = await api.segments(fileId)
        guard request.fileId == fileId, !closed else { return }
        if let found = found { segments = found }
        if segments?.pending != true { return }
      }
    }
    Task { @MainActor in
      for wait in [0.0, 30, 90, 180] {
        try? await Task.sleep(nanoseconds: UInt64(wait * 1e9))
        if request.fileId != fileId { return }
        if let m = await api.trick(fileId) { trick = m; return }
      }
    }
    updateNowPlaying()
  }

  private func applyTracksIfReady() {
    guard loaded, !tracksApplied else { return }
    let waited = Date().timeIntervalSince(loadStart) > 4
    guard serverTracks != nil && lecKnown || waited else { return }
    let t = serverTracks ?? nil
    if let t = t, t.sideSub { mpv.addSideSub(api.sideSub(request.fileId, t), audioIsFrench: t.audioIsFrench) }
    mpv.applyInitialTracks(serverAudio: t?.audio, keep: keepChoice)
    mpv.set("sub-delay", t?.subOffset ?? 0)
    tracksApplied = true
    refreshTracks()
    memoryReady()
    refreshTracks()
    applyAf()
  }

  func refreshTracks() {
    tracks = mpv.tracks()
    aid = mpv.trackId("aid")
    sid = mpv.trackId("sid")
    secondarySid = mpv.trackId("secondary-sid")
    let n = mpv.int("chapter-list/count")
    chapters = (0..<n).map { i in
      let t = mpv.string("chapter-list/\(i)/title")
      return (t.isEmpty ? "Chapitre \(i + 1)" : t, mpv.double("chapter-list/\(i)/time"))
    }
  }

  private func event(_ id: mpv_event_id) {
    switch id {
    case MPV_EVENT_FILE_LOADED:
      loaded = true
      duration = mpv.double("duration")
      refreshTracks()
      applyTracksIfReady()
      updateNowPlaying()
    case MPV_EVENT_PLAYBACK_RESTART:
      buffering = false
    case MPV_EVENT_SHUTDOWN:
      close()
    default: break
    }
  }

  private func tick() {
    guard loaded else {
      applyTracksIfReady()
      if !slowTold, Date().timeIntervalSince(loadStart) > 25 { slowTold = true; show(toast: "Le serveur met du temps à répondre…") }
      return
    }
    applyTracksIfReady()
    position = mpv.double("time-pos")
    duration = max(duration, mpv.double("duration"))
    cached = position + mpv.double("demuxer-cache-duration")
    paused = mpv.flag("pause")
    buffering = mpv.flag("paused-for-cache") || mpv.flag("seeking") && mpv.flag("paused-for-cache")
    speed = mpv.double("speed")
    volume = mpv.double("volume")
    autoTick()
    if closed || still != nil { return }
    let s = Settings.shared
    // récap et intro : saut automatique si demandé (réglage du profil ou du lecteur), une seule fois chacun ; sinon bouton
    if segments?.auto == true || s.autoSkipIntro, !paused, let k = skippable, !k.done {
      show(toast: k.recap ? "Récap passé" : "Intro passée")
      skip(k)
    }
    // épisode suivant : compte à rebours au générique (ou 40 s avant la fin)
    let credits = segments?.credits?.start ?? (duration - 40)
    if next != nil, autoNext, !sleepEnd, !nextCancelled, duration > 60, position >= credits {
      let t0 = nextCardStart ?? Date()
      nextCardStart = t0
      if paused { nextCardStart = t0.addingTimeInterval(0.25) } // en pause, le décompte attend
      let left = 10 - Date().timeIntervalSince(t0)
      nextCountdown = max(0, left)
      if left <= 0 { chainNext(); return }
    } else if position < credits {
      nextCardStart = nil; nextCountdown = nil
    }
    if mpv.flag("eof-reached") {
      if sleepEnd { close(); return }
      if next != nil && autoNext && !nextCancelled { chainNext(); return }
    }
    if Date().timeIntervalSince(lastSave) > 10 { saveProgress(); lastSave = Date() }
    MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyElapsedPlaybackTime] = position
    MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] = paused ? 0 : speed
  }

  struct Skippable { let recap: Bool; let end: Double; let done: Bool }
  /// Passage à sauter à cet instant (récap ou intro)
  var skippable: Skippable? {
    func inside(_ g: Segment?) -> Bool { g.map { position >= $0.start && position < $0.end - 3 } ?? false }
    if inside(segments?.recap), let g = segments?.recap { return Skippable(recap: true, end: g.end, done: recapSkipped) }
    if inside(segments?.intro), let g = segments?.intro { return Skippable(recap: false, end: g.end, done: introSkipped) }
    return nil
  }
  func skip(_ k: Skippable) {
    mpv.set("time-pos", k.end)
    position = k.end
    if k.recap { recapSkipped = true } else { introSkipped = true }
  }

  // ------------------------------------------------------------------ actions
  func togglePause() { mpv.command(["cycle", "pause"]); paused.toggle(); poke() }
  func seek(by s: Double) { mpv.command(["seek", String(s), "relative+exact"]); show(toast: s > 0 ? "+\(Int(s)) s" : "−\(Int(-s)) s"); poke() }
  func seek(to t: Double, exact: Bool = true) { mpv.command(["seek", String(t), exact ? "absolute+exact" : "absolute+keyframes"]); position = t }
  func selectAudio(_ id: Int) { mpv.set("aid", id); aid = id; show(toast: "Audio : " + (tracks.first { $0.id == id }?.label ?? "")) }
  func selectSub(_ id: Int?) {
    if let id = id { mpv.set("sid", id) } else { mpv.set("sid", "no") }
    sid = id
    show(toast: "Sous-titres : " + (id.flatMap { i in tracks.first { $0.id == i }?.label } ?? "désactivés"))
  }
  func selectSecondary(_ id: Int?) { if let id = id { mpv.set("secondary-sid", id) } else { mpv.set("secondary-sid", "no") }; secondarySid = id }
  func setSpeed(_ v: Double) { mpv.set("speed", v); speed = v; keep(speed: v); show(toast: v == 1 ? "Vitesse normale" : "Vitesse " + times(v)) }
  func cancelNext() { nextCancelled = true; nextCountdown = nil }
  func abLoop() {
    switch ab {
    case (nil, _): ab = (position, nil); mpv.set("ab-loop-a", position); show(toast: "Boucle : début posé")
    case (let a?, nil): ab = (a, position); mpv.set("ab-loop-b", position); show(toast: "Boucle active")
    default: ab = (nil, nil); mpv.set("ab-loop-a", "no"); mpv.set("ab-loop-b", "no"); show(toast: "Boucle retirée")
    }
  }

  func playNext() {
    guard let n = next else { return }
    let all = mpv.tracks()
    let al = all.first { $0.type == "audio" && $0.id == aid }?.lang ?? ""
    let sl = sid.flatMap { s in all.first { $0.type == "sub" && $0.id == s }?.lang } ?? "no"
    // une langue choisie à la main est déjà retenue pour la série ; sinon, les mêmes pistes que cet épisode
    let sub = mpv.tracks().first { $0.type == "sub" && $0.id == sid }
    playFile(id: n.id, name: n.name, title: n.show.flatMap { s in n.ep?.episode.map { "\(s) – S\(n.ep?.season ?? 1) · Ép. \($0)" } }, start: 0, choice: lec.keep == nil && !quiet && sub?.isForced != true ? (al, sl) : nil)
  }
  func playFile(id: String, name: String, title: String?, start: Double?, choice: (audio: String, sub: String)? = nil) {
    saveProgress()
    keepChoice = choice
    followed = choice != nil
    wantBack = start == nil
    load(PlayRequestArgs(fileId: id, name: name, category: request.category, title: title, poster: request.poster, start: start, profileId: request.profileId, ptoken: request.ptoken))
  }

  func saveProgress() { api.saveProgress(fileId: request.fileId, time: position, duration: duration, title: title, poster: request.poster) }

  private var closed = false
  /// Continuer dans le lecteur du site, qui sait envoyer la vidéo à une télé AirPlay
  func airplay() {
    close(airplay: ["fileId": request.fileId, "name": request.name, "title": title, "time": position])
  }

  func close(airplay: [String: Any]? = nil) {
    guard !closed else { return }
    closed = true
    timer?.invalidate()
    saveProgress()
    teardownRemoteCommands()
    mpv.destroy()
    MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    let done = onClose
    if let h = host { h.dismiss(animated: true) { done(airplay) } } else { done(airplay) }
  }

  // ------------------------------------------------------------------ app inactive (centre de contrôle…)
  private var suspendedVid: String?
  func suspendVideo() {
    guard suspendedVid == nil else { return }
    let v = mpv.string("vid")
    guard !v.isEmpty, v != "no" else { return }
    suspendedVid = v
    mpv.set("vid", "no")
  }
  func resumeVideo() {
    guard let v = suspendedVid else { return }
    suspendedVid = nil
    mpv.set("vid", v)
    mpv.command(["seek", "0", "relative+exact"])
  }

  // ------------------------------------------------------------------ interface
  func poke() { touched(); withAnimation(.easeOut(duration: 0.2)) { controlsVisible = true }; scheduleHide() }
  func toggleControls() { touched(); withAnimation(.easeOut(duration: 0.2)) { controlsVisible.toggle() }; if controlsVisible { scheduleHide() } }
  func scheduleHide() {
    hideWork?.cancel()
    let w = DispatchWorkItem { [weak self] in
      guard let self = self, !self.paused, self.scrubTime == nil else { return }
      withAnimation(.easeIn(duration: 0.3)) { self.controlsVisible = false }
    }
    hideWork = w
    DispatchQueue.main.asyncAfter(deadline: .now() + 3.5, execute: w)
  }
  func show(toast t: String) {
    withAnimation(.spring(response: 0.25)) { toast = t }
    toastWork?.cancel()
    let w = DispatchWorkItem { [weak self] in withAnimation(.easeOut(duration: 0.3)) { self?.toast = nil } }
    toastWork = w
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: w)
  }

  /// Vignette de la barre de lecture au temps t (planches JPEG du serveur, chargées au premier besoin)
  func thumbnail(at t: Double) -> (UIImage, CGRect)? {
    guard let m = trick else { return nil }
    let i = min(m.count - 1, Int(t / m.interval))
    let per = m.cols * m.rows
    let sheet = i / per + 1, k = i % per
    guard let img = trickSheets[sheet] else {
      if !loadingSheets.contains(sheet) {
        loadingSheets.insert(sheet) // pas de @Published modifié pendant le dessin de l'interface
        let id = request.fileId
        Task { @MainActor in
          if let d = await api.data("/api/trick/\(id)/\(sheet)"), let im = UIImage(data: d), request.fileId == id { trickSheets[sheet] = im }
        }
      }
      return nil
    }
    let cw = 1.0 / Double(m.cols), ch = 1.0 / Double(m.rows)
    return (img, CGRect(x: Double(k % m.cols) * cw, y: Double(k / m.cols) * ch, width: cw, height: ch))
  }

  // ------------------------------------------------------------------ écran verrouillé, Centre de contrôle
  func updateNowPlaying() {
    var info: [String: Any] = [MPMediaItemPropertyTitle: title, MPMediaItemPropertyPlaybackDuration: duration]
    info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = position
    MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    if let p = request.poster, let url = URL(string: p.hasPrefix("http") ? p : api.base + p) {
      Task {
        if let (d, _) = try? await URLSession.shared.data(from: url), let im = UIImage(data: d) {
          await MainActor.run {
            MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: im.size) { _ in im }
          }
        }
      }
    }
  }

  // Commandes écran verrouillé / CarPlay du lecteur vidéo. Retirées à la fermeture : sinon elles restent
  // et la musique du site (lecteur web) affichait ±10 s au lieu de piste précédente / suivante.
  private var remoteTargets: [(MPRemoteCommand, Any)] = []

  func setupRemoteCommands() {
    let c = MPRemoteCommandCenter.shared()
    func add(_ cmd: MPRemoteCommand, _ f: @escaping (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus) {
      cmd.isEnabled = true
      remoteTargets.append((cmd, cmd.addTarget(handler: f)))
    }
    add(c.playCommand) { [weak self] _ in self?.mpv.set("pause", false); return .success }
    add(c.pauseCommand) { [weak self] _ in self?.mpv.set("pause", true); return .success }
    add(c.togglePlayPauseCommand) { [weak self] _ in self?.mpv.command(["cycle", "pause"]); return .success }
    c.skipForwardCommand.preferredIntervals = [10]
    c.skipBackwardCommand.preferredIntervals = [10]
    add(c.skipForwardCommand) { [weak self] _ in self?.seek(by: 10); return .success }
    add(c.skipBackwardCommand) { [weak self] _ in self?.seek(by: -10); return .success }
    add(c.changePlaybackPositionCommand) { [weak self] e in
      if let e = e as? MPChangePlaybackPositionCommandEvent { self?.seek(to: e.positionTime) }
      return .success
    }
    add(c.nextTrackCommand) { [weak self] _ in self?.playNext(); return .success }
  }

  func teardownRemoteCommands() {
    for (cmd, token) in remoteTargets { cmd.removeTarget(token) }
    remoteTargets.removeAll()
    let c = MPRemoteCommandCenter.shared()
    c.skipForwardCommand.isEnabled = false
    c.skipBackwardCommand.isEnabled = false
  }
}

func cleanName(_ n: String) -> String {
  var s = n
  if let dot = s.lastIndex(of: ".") { s = String(s[..<dot]) }
  return s.replacingOccurrences(of: ".", with: " ").replacingOccurrences(of: "_", with: " ")
}

func clock(_ t: Double) -> String {
  let s = Int(max(0, t))
  return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
}

// ------------------------------------------------------------------ contrôleur
final class PlayerViewController: UIViewController {
  private let api: P12Api
  private let request: PlayRequestArgs
  private let onClose: ([String: Any]?) -> Void
  private let metalLayer = MPVMetalLayer()
  private(set) var model: PlayerModel?

  init(api: P12Api, request: PlayRequestArgs, onClose: @escaping ([String: Any]?) -> Void) {
    self.api = api
    self.request = request
    self.onClose = onClose
    super.init(nibName: nil, bundle: nil)
  }
  required init?(coder: NSCoder) { fatalError() }

  override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscape }
  override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { .landscapeRight }
  override var prefersStatusBarHidden: Bool { true }
  override var prefersHomeIndicatorAutoHidden: Bool { true }
  override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .all }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .black
    metalLayer.frame = view.bounds
    metalLayer.contentsScale = UIScreen.main.nativeScale
    metalLayer.framebufferOnly = true
    metalLayer.backgroundColor = UIColor.black.cgColor
    view.layer.addSublayer(metalLayer)

    try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, policy: .longFormVideo)
    try? AVAudioSession.sharedInstance().setActive(true)
    UIApplication.shared.isIdleTimerDisabled = true

    guard let mpv = try? MPV(layer: metalLayer, headers: api.mpvHeaders) else { dismiss(animated: true); return }
    let m = PlayerModel(api: api, mpv: mpv, request: request, onClose: onClose)
    m.host = self
    m.setupRemoteCommands()
    model = m
    let overlay = UIHostingController(rootView: PlayerOverlay(model: m, settings: Settings.shared))
    overlay.view.backgroundColor = .clear
    overlay.view.frame = view.bounds
    overlay.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    addChild(overlay)
    view.addSubview(overlay.view)
    overlay.didMove(toParent: self)

    // Centre de contrôle / multitâche : la couche Metal n'a plus d'image à afficher.
    // On coupe la vidéo (le son continue) puis on la relance au retour, sans gel d'image.
    let nc = NotificationCenter.default
    observers.append(nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
      self?.model?.suspendVideo()
    })
    observers.append(nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
      guard let self else { return }
      self.metalLayer.frame = self.view.bounds
      self.model?.resumeVideo()
    })
  }

  private var observers: [NSObjectProtocol] = []
  deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    metalLayer.frame = view.bounds
    CATransaction.commit()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
    setNeedsUpdateOfHomeIndicatorAutoHidden()
    if #available(iOS 16.0, *) {
      view.window?.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: .landscape))
      setNeedsUpdateOfSupportedInterfaceOrientations()
    }
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    UIApplication.shared.isIdleTimerDisabled = false
  }
}
