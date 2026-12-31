// Interface du lecteur iPhone (SwiftUI, animations natives à 120 Hz sur écran ProMotion).
// Gestes : toucher = afficher/masquer · double-toucher à gauche/droite = −/+10 s · glisser horizontalement = avancer/reculer
// · glisser verticalement à gauche = luminosité, à droite = volume · pincer = remplir l'écran.
import SwiftUI
import UIKit

enum PlayerSheet: String, Identifiable {
  case menu, av, eps, speed, sleep, advanced // menus simples (Menus.swift)
  case audio, subs, image, sound, playback, info // réglages avancés
  var simple: Bool { [.menu, .av, .eps, .speed, .sleep, .advanced].contains(self) }
  var id: String { rawValue }
}

struct PlayerOverlay: View {
  @ObservedObject var model: PlayerModel
  @ObservedObject var settings: Settings
  @State private var sheet: PlayerSheet? = nil
  @State private var ripple: (left: Bool, at: Date)? = nil
  @State private var dragStart: Double? = nil
  @State private var dragMode: Int = 0 // 1 = position, 2 = luminosité, 3 = volume
  @State private var dragBase = 0.0
  @State private var gestureHint: String? = nil
  @State private var filled = false
  private var accent: Color { accentOf(model.request.category ?? model.lec.cat) }

  var body: some View {
    GeometryReader { geo in
      ZStack {
        gestureLayer(geo.size)
        if model.buffering || !model.loaded { spinner }
        if model.controlsVisible && !model.locked { controls(geo.size).transition(.opacity) }
        if model.locked { lockBadge }
        overlays
        if let t = model.toast ?? gestureHint { toastView(t) }
        if !model.notes.isEmpty && !model.locked {
          HStack { Spacer(); VStack { NotesView(model: model, accent: accent); Spacer() } }
            .padding(.top, 74).padding(.trailing, 28)
        }
        if let s = sheet {
          // panneau latéral dans le lecteur (pas de feuille système : pas de conflit avec le centre de contrôle)
          Color.black.opacity(0.35).contentShape(Rectangle())
            .onTapGesture { closePanel() }
            .transition(.opacity)
          if s.simple {
            VStack { Spacer(minLength: 0); HStack { Spacer(minLength: 0); SimplePanel(model: model, sheet: $sheet, accent: accent)
              .frame(width: s == .eps ? geo.size.width - 56 : min(380, geo.size.width * 0.6)).frame(maxHeight: s == .eps ? 230 : geo.size.height - 40, alignment: .bottom) } }
              .padding(.trailing, 28).padding(.bottom, 20)
              .transition(.move(edge: .bottom).combined(with: .opacity))
          } else {
            HStack(spacing: 0) {
              Spacer(minLength: 0)
              sidePanel(s, geo.size)
            }
            .transition(.move(edge: .trailing).combined(with: .opacity))
          }
        }
        if model.still != nil { StillView(model: model, accent: accent).transition(.opacity) }
      }
      .animation(.spring(response: 0.32, dampingFraction: 0.86), value: sheet)
    }
    .ignoresSafeArea()
    .statusBarHidden(true)
  }

  // ------------------------------------------------------------------ gestes
  private func gestureLayer(_ size: CGSize) -> some View {
    Color.black.opacity(0.001)
      .contentShape(Rectangle())
      .onTapGesture(count: 2) { location in
        guard !model.locked else { return }
        let left = location.x < size.width / 2
        model.seek(by: left ? -settings.seekStep : settings.seekStep)
        withAnimation(.easeOut(duration: 0.35)) { ripple = (left, Date()) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { withAnimation { ripple = nil } }
      }
      .onTapGesture(count: 1) { model.toggleControls() }
      .gesture(
        DragGesture(minimumDistance: 14)
          .onChanged { g in
            guard settings.gestures, !model.locked else { return }
            if dragMode == 0 {
              let horiz = abs(g.translation.width) > abs(g.translation.height)
              dragMode = horiz ? 1 : (g.startLocation.x < size.width / 2 ? 2 : 3)
              dragBase = dragMode == 1 ? model.position : dragMode == 2 ? Double(UIScreen.main.brightness) : model.volume
            }
            switch dragMode {
            case 1:
              // 1 écran de large = 3 minutes, plus précis près du doigt
              let t = min(max(0, dragBase + Double(g.translation.width / size.width) * 180), model.duration)
              model.scrubTime = t
              gestureHint = "\(clock(t))  (\(t >= dragBase ? "+" : "−")\(clock(abs(t - dragBase))))"
            case 2:
              let b = min(1, max(0, dragBase - Double(g.translation.height / size.height) * 1.4))
              UIScreen.main.brightness = CGFloat(b)
              gestureHint = "Luminosité \(Int(b * 100)) %"
            default:
              let v = min(200, max(0, dragBase - Double(g.translation.height / size.height) * 200))
              model.mpv.set("volume", v)
              gestureHint = "Volume \(Int(v)) %"
            }
          }
          .onEnded { _ in
            if dragMode == 1, let t = model.scrubTime { model.seek(to: t) }
            model.scrubTime = nil
            dragMode = 0
            withAnimation(.easeOut(duration: 0.3)) { gestureHint = nil }
          }
      )
      .simultaneousGesture(
        MagnificationGesture().onEnded { scale in
          guard !model.locked else { return }
          filled = scale > 1
          model.mpv.set("panscan", filled ? 1.0 : 0.0)
          model.show(toast: filled ? "Remplir l'écran" : "Image entière")
        }
      )
      .overlay(alignment: ripple?.left == true ? .leading : .trailing) {
        if let r = ripple {
          Circle().fill(.white.opacity(0.12)).frame(width: size.height * 1.1)
            .offset(x: r.left ? -size.height * 0.35 : size.height * 0.35)
            .overlay(Image(systemName: r.left ? "gobackward.10" : "goforward.10").font(.system(size: 34, weight: .semibold)).foregroundStyle(.white))
            .transition(.opacity)
            .allowsHitTesting(false)
        }
      }
  }

  // ------------------------------------------------------------------ commandes
  private func controls(_ size: CGSize) -> some View {
    ZStack {
      LinearGradient(colors: [.black.opacity(0.65), .clear, .clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom)
        .allowsHitTesting(false)
      VStack(spacing: 0) {
        // haut
        HStack(spacing: 18) {
          circleButton("chevron.down") { model.close() }
          VStack(alignment: .leading, spacing: 2) {
            Text(model.title).font(.system(size: 18, weight: .semibold)).lineLimit(1)
            if model.sleepAt != nil || model.sleepEnd { Text("Arrêt automatique : \(model.sleepName)").font(.caption).foregroundStyle(accent) }
          }
          Spacer()
          circleButton("airplayvideo") { model.airplay() }
          circleButton("lock") { withAnimation { model.locked = true; model.controlsVisible = false } }
        }
        .padding(.horizontal, 28).padding(.top, 18)
        Spacer()
        // centre
        HStack(spacing: 64) {
          bigButton("gobackward.10", 34) { model.seek(by: -settings.seekStep) }
          bigButton(model.paused ? "play.fill" : "pause.fill", 52) { model.togglePause() }
          bigButton("goforward.10", 34) { model.seek(by: settings.seekStep) }
        }
        Spacer()
        // bas
        VStack(spacing: 10) {
          SeekBar(model: model)
          HStack(spacing: 6) {
            Text("\(clock(model.scrubTime ?? model.position)) / \(clock(model.duration))").font(.system(size: 14, weight: .medium).monospacedDigit())
            Spacer()
            if model.eps.count > 1 { pill("Épisodes", "rectangle.stack") { sheet = .eps } }
            pill("Audio et sous-titres", "captions.bubble") { model.refreshTracks(); sheet = .av }
            pill(times(model.speed), "speedometer") { sheet = .speed }
            pill("Réglages", "slider.horizontal.3") { sheet = .menu }
            if model.next != nil { pill("Suivant", "forward.end.fill") { model.playNext() } }
          }
        }
        .padding(.horizontal, 28).padding(.bottom, 18)
      }
    }
    .foregroundStyle(.white)
  }

  private var overlays: some View {
    VStack {
      Spacer()
      HStack {
        Spacer()
        if let k = model.skippable, !model.locked {
          Button { model.skip(k) } label: {
            Label(k.recap ? "Passer le récap" : "Passer l'intro", systemImage: "forward.fill").font(.system(size: 17, weight: .semibold))
              .padding(.horizontal, 22).padding(.vertical, 14)
              .background(.white, in: RoundedRectangle(cornerRadius: 12)).foregroundStyle(.black)
          }
          .transition(.move(edge: .trailing).combined(with: .opacity))
        }
        if let left = model.nextCountdown, let n = model.next, !model.locked {
          VStack(alignment: .leading, spacing: 8) {
            MenuTitle(text: "Épisode suivant")
            Text(n.ep?.episode.map { "S\(n.ep?.season ?? 1) · Ép. \($0)" + ((n.epFr ?? n.epTitle).map { " · " + $0 } ?? "") } ?? cleanName(n.name)).font(.headline).lineLimit(2)
            ProgressView(value: min(10, max(0, 10 - left)), total: 10).tint(accent)
            HStack(spacing: 10) {
              GlassButton(title: "Lire maintenant (\(Int(left.rounded(.up))))", fill: accent) { model.touched(); model.playNext() }
              GlassButton(title: "Annuler") { model.touched(); model.cancelNext() }
            }
          }
          .padding(18).frame(width: 330)
          .glass(accent)
          .transition(.move(edge: .trailing).combined(with: .opacity))
        }
      }
      .padding(.trailing, 28).padding(.bottom, model.controlsVisible ? 120 : 40)
      .animation(.spring(response: 0.35, dampingFraction: 0.85), value: model.controlsVisible)
    }
    .foregroundStyle(.white)
  }

  private var spinner: some View {
    ProgressView().controlSize(.large).tint(accent).scaleEffect(1.4).allowsHitTesting(false)
  }

  private var lockBadge: some View {
    VStack {
      HStack {
        Button { withAnimation { model.locked = false; model.poke() } } label: {
          Label("Déverrouiller", systemImage: "lock.open").padding(12).background(.ultraThinMaterial, in: Capsule())
        }
        .foregroundStyle(.white)
        Spacer()
      }
      Spacer()
    }
    .padding(24)
  }

  private func toastView(_ t: String) -> some View {
    VStack {
      Text(t).font(.system(size: 16, weight: .semibold)).padding(.horizontal, 18).padding(.vertical, 10)
        .background(.ultraThinMaterial, in: Capsule()).foregroundStyle(.white)
        .padding(.top, 70)
      Spacer()
    }
    .allowsHitTesting(false)
    .transition(.opacity.combined(with: .scale(scale: 0.9)))
  }

  private func circleButton(_ icon: String, action: @escaping () -> Void) -> some View {
    Button(action: { action(); model.poke() }) {
      Image(systemName: icon).font(.system(size: 18, weight: .semibold)).frame(width: 42, height: 42)
        .background(.ultraThinMaterial, in: Circle())
    }
  }
  private func bigButton(_ icon: String, _ size: CGFloat, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: icon).font(.system(size: size, weight: .semibold)).frame(width: size * 1.8, height: size * 1.8).contentShape(Circle())
    }
    .buttonStyle(PressStyle())
  }
  private func pill(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
    Button(action: { action(); model.poke() }) {
      Label(title, systemImage: icon).font(.system(size: 13, weight: .semibold)).labelStyle(.titleAndIcon)
        .padding(.horizontal, 10).padding(.vertical, 7).background(.white.opacity(0.12), in: Capsule())
    }
  }

  // ------------------------------------------------------------------ panneaux
  private func closePanel() { withAnimation { sheet = sheet?.simple == false ? .advanced : nil } }

  private func sidePanel(_ s: PlayerSheet, _ size: CGSize) -> some View {
    NavigationStack {
      panel(s)
        .scrollContentBackground(.hidden)
        .toolbar {
          ToolbarItem(placement: .topBarTrailing) {
            Button { closePanel() } label: {
              Image(systemName: "xmark.circle.fill").font(.system(size: 26)).symbolRenderingMode(.hierarchical)
                .foregroundStyle(.white)
            }
            .accessibilityLabel("Fermer")
          }
        }
        .toolbarBackground(.hidden, for: .navigationBar)
    }
    .frame(width: min(460, size.width * 0.52))
    .frame(maxHeight: .infinity)
    .background(.ultraThinMaterial)
    .environment(\.colorScheme, .dark)
    .clipShape(UnevenRoundedRectangle(topLeadingRadius: 22, bottomLeadingRadius: 22))
    .shadow(color: .black.opacity(0.4), radius: 20)
  }

  @ViewBuilder private func panel(_ s: PlayerSheet) -> some View {
    switch s {
    case .audio: AudioPanel(model: model)
    case .subs: SubsPanel(model: model)
    case .image: ImagePanel(model: model, settings: settings)
    case .sound: SoundPanel(model: model)
    case .playback: PlaybackPanel(model: model, settings: settings)
    case .info: InfoPanel(model: model)
    default: EmptyView()
    }
  }
}

struct PressStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.scaleEffect(configuration.isPressed ? 0.88 : 1).opacity(configuration.isPressed ? 0.8 : 1)
      .animation(.spring(response: 0.2, dampingFraction: 0.6), value: configuration.isPressed)
  }
}

// ------------------------------------------------------------------ barre de lecture avec vignettes
struct SeekBar: View {
  @ObservedObject var model: PlayerModel
  @State private var dragging = false

  var body: some View {
    GeometryReader { g in
      let w = g.size.width
      let d = max(model.duration, 0.001)
      let shown = model.scrubTime ?? model.position
      let x = { (t: Double) in CGFloat(min(max(t / d, 0), 1)) * w }
      ZStack(alignment: .leading) {
        Capsule().fill(.white.opacity(0.22)).frame(height: dragging ? 8 : 5)
        Capsule().fill(.white.opacity(0.35)).frame(width: x(model.cached), height: dragging ? 8 : 5)
        ForEach([model.segments?.intro, model.segments?.credits].compactMap { $0 }, id: \.start) { s in
          Rectangle().fill(Color.blue.opacity(0.45)).frame(width: max(2, x(s.end) - x(s.start)), height: dragging ? 8 : 5).offset(x: x(s.start))
        }
        ForEach(model.chapters.indices, id: \.self) { i in
          if model.chapters[i].time > 1 { Rectangle().fill(.black.opacity(0.6)).frame(width: 2, height: dragging ? 8 : 5).offset(x: x(model.chapters[i].time)) }
        }
        Capsule().fill(accentOf(model.request.category ?? model.lec.cat)).frame(width: x(shown), height: dragging ? 8 : 5)
        Circle().fill(.white).frame(width: dragging ? 22 : 14, height: dragging ? 22 : 14).offset(x: x(shown) - (dragging ? 11 : 7))
        if dragging, let t = model.scrubTime {
          preview(t).offset(x: min(max(0, x(t) - 90), w - 180), y: -86)
        }
      }
      .frame(height: 30)
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 0)
          .onChanged { v in
            withAnimation(.easeOut(duration: 0.12)) { dragging = true }
            model.scrubTime = Double(min(max(0, v.location.x / w), 1)) * d
            model.poke()
          }
          .onEnded { _ in
            if let t = model.scrubTime { model.seek(to: t) }
            model.scrubTime = nil
            withAnimation(.easeOut(duration: 0.15)) { dragging = false }
          }
      )
      .animation(.easeOut(duration: 0.12), value: dragging)
    }
    .frame(height: 30)
  }

  @ViewBuilder private func preview(_ t: Double) -> some View {
    VStack(spacing: 4) {
      if let th = model.thumbnail(at: t), let cg = th.0.cgImage, case let uv = th.1,
        let crop = cg.cropping(to: CGRect(x: uv.minX * Double(cg.width), y: uv.minY * Double(cg.height), width: uv.width * Double(cg.width), height: uv.height * Double(cg.height))) {
        Image(uiImage: UIImage(cgImage: crop)).resizable().aspectRatio(contentMode: .fit).frame(width: 180).clipShape(RoundedRectangle(cornerRadius: 8))
      }
      Text(clock(t)).font(.system(size: 14, weight: .semibold).monospacedDigit())
    }
    .padding(6).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
    .frame(width: 192)
  }
}
