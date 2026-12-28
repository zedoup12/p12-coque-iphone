// Panneaux d'options du lecteur iPhone : Audio, Sous-titres, Image, Son, Lecture, Infos
import SwiftUI
import UIKit
import UniformTypeIdentifiers

private let gold = Color(red: 231 / 255, green: 183 / 255, blue: 95 / 255)

/// Curseur relié à une propriété mpv
struct MPVSlider: View {
  let model: PlayerModel
  let label: String
  let prop: String
  let range: ClosedRange<Double>
  var step: Double = 0.05
  var format: (Double) -> String = { String(format: "%.2f", $0) }
  @State private var value = 0.0

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack { Text(label); Spacer(); Text(format(value)).monospacedDigit().foregroundStyle(.secondary) }
      Slider(value: $value, in: range, step: step) { _ in }
        .tint(gold)
        .onChange(of: value) { _, v in model.mpv.set(prop, v) }
    }
    .onAppear { value = model.mpv.double(prop) }
  }
}

struct Choice<T: Hashable>: View {
  let label: String
  let options: [(T, String)]
  @Binding var selection: T
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(label)
      ScrollView(.horizontal, showsIndicators: false) {
        HStack {
          ForEach(options, id: \.0) { o in
            Button(o.1) { selection = o.0 }
              .font(.subheadline.weight(.semibold))
              .padding(.horizontal, 12).padding(.vertical, 7)
              .background(selection == o.0 ? gold : Color.white.opacity(0.1), in: Capsule())
              .foregroundStyle(selection == o.0 ? .black : .white)
          }
        }
      }
    }
  }
}

// ------------------------------------------------------------------ Audio
struct AudioPanel: View {
  @ObservedObject var model: PlayerModel
  @State private var channels = "auto-safe"
  var body: some View {
    List {
      Section("Piste audio") {
        ForEach(model.tracks.filter { $0.type == "audio" }) { t in
          Button { model.selectAudio(t.id) } label: {
            HStack {
              Text(t.label + (t.isDefault ? "  (défaut)" : ""))
              Spacer()
              if model.aid == t.id { Image(systemName: "checkmark").foregroundStyle(gold) }
            }
          }
        }
        Text("Le choix est gardé pour l'épisode suivant.").font(.footnote).foregroundStyle(.secondary)
      }
      Section("Synchronisation") {
        MPVSlider(model: model, label: "Décalage du son", prop: "audio-delay", range: -5...5, step: 0.05) { String(format: "%+.2f s", $0) }
      }
      Section("Sortie") {
        Choice(label: "Canaux", options: [("auto-safe", "Auto"), ("stereo", "Stéréo"), ("5.1", "5.1"), ("7.1", "7.1")], selection: $channels)
          .onChange(of: channels) { _, v in model.mpv.set("audio-channels", v) }
      }
    }
    .navigationTitle("Audio")
    .onAppear { model.refreshTracks(); channels = model.mpv.string("audio-channels") }
  }
}

// ------------------------------------------------------------------ Sous-titres
struct SubsPanel: View {
  @ObservedObject var model: PlayerModel
  @State private var color = "#FFFFFFFF"
  @State private var border = "outline-and-shadow"
  @State private var bold = false
  @State private var force = false
  @State private var importing = false

  var body: some View {
    List {
      Section("Sous-titres") {
        row("Désactivés", model.sid == nil) { model.selectSub(nil) }
        ForEach(model.tracks.filter { $0.type == "sub" }) { t in row(t.label, model.sid == t.id) { model.selectSub(t.id) } }
        Button { importing = true } label: { Label("Ajouter un fichier…", systemImage: "doc.badge.plus") }
      }
      Section("Seconde ligne (deux langues à la fois)") {
        row("Aucune", model.secondarySid == nil) { model.selectSecondary(nil) }
        ForEach(model.tracks.filter { $0.type == "sub" && $0.codec != "hdmv_pgs_subtitle" }) { t in
          row(t.label, model.secondarySid == t.id) { model.selectSecondary(t.id) }
        }
      }
      Section("Apparence") {
        MPVSlider(model: model, label: "Taille", prop: "sub-scale", range: 0.4...2.5) { String(format: "×%.2f", $0) }
        MPVSlider(model: model, label: "Position", prop: "sub-pos", range: 50...110, step: 1) { String(format: "%.0f", $0) }
        MPVSlider(model: model, label: "Décalage", prop: "sub-delay", range: -10...10, step: 0.05) { String(format: "%+.2f s", $0) }
        Choice(label: "Couleur", options: [("#FFFFFFFF", "Blanc"), ("#FFFFEB3B", "Jaune"), ("#FFB2EBF2", "Cyan pâle")], selection: $color)
          .onChange(of: color) { _, v in model.mpv.set("sub-color", v) }
        Choice(label: "Fond", options: [("outline-and-shadow", "Contour"), ("opaque-box", "Bandeau")], selection: $border)
          .onChange(of: border) { _, v in model.mpv.set("sub-border-style", v); model.mpv.set("sub-back-color", "#99000000") }
        Toggle("Gras", isOn: $bold).onChange(of: bold) { _, v in model.mpv.set("sub-bold", v) }
        Toggle("Imposer ce style aux ASS (animés)", isOn: $force).onChange(of: force) { _, v in model.mpv.set("sub-ass-override", v ? "force" : "scale") }
      }
    }
    .tint(gold)
    .navigationTitle("Sous-titres")
    .fileImporter(isPresented: $importing, allowedContentTypes: [.item]) { r in
      if case .success(let url) = r, url.startAccessingSecurityScopedResource() {
        model.mpv.command(["sub-add", url.path, "select"])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { model.refreshTracks() }
      }
    }
    .onAppear {
      model.refreshTracks()
      border = model.mpv.string("sub-border-style")
      bold = model.mpv.flag("sub-bold")
      force = model.mpv.string("sub-ass-override") == "force"
    }
  }

  private func row(_ title: String, _ on: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) { HStack { Text(title); Spacer(); if on { Image(systemName: "checkmark").foregroundStyle(gold) } } }
  }
}

// ------------------------------------------------------------------ Image
struct ImagePanel: View {
  @ObservedObject var model: PlayerModel
  @ObservedObject var settings: Settings
  @State private var aspect = "-1"
  @State private var deint = "auto"
  @State private var scaler = "ewa_lanczossharp"

  var body: some View {
    List {
      Section("Cadrage") {
        Choice(label: "Format", options: [("-1", "Auto"), ("16:9", "16:9"), ("4:3", "4:3"), ("21:9", "21:9"), ("2.35:1", "2.35"), ("1.85:1", "1.85")], selection: $aspect)
          .onChange(of: aspect) { _, v in model.mpv.set("video-aspect-override", v) }
        MPVSlider(model: model, label: "Remplir l'écran (rogner les bandes)", prop: "panscan", range: 0...1)
        MPVSlider(model: model, label: "Zoom", prop: "video-zoom", range: -1...1.5)
        Button("Réinitialiser le cadrage") {
          for p in ["panscan", "video-zoom", "video-pan-x", "video-pan-y"] { model.mpv.set(p, 0.0) }
          aspect = "-1"
        }
      }
      Section("Couleurs") {
        ForEach([("Luminosité", "brightness"), ("Contraste", "contrast"), ("Saturation", "saturation"), ("Gamma", "gamma")], id: \.1) { l, p in
          MPVSlider(model: model, label: l, prop: p, range: -100...100, step: 1) { String(format: "%.0f", $0) }
        }
      }
      Section("Qualité") {
        Toggle("Fluidité max (calage sur l'écran + interpolation)", isOn: $settings.smooth)
          .onChange(of: settings.smooth) { _, v in model.mpv.set("video-sync", v ? "display-resample" : "audio"); model.mpv.set("interpolation", v) }
        Toggle("Anti-banding", isOn: $settings.deband).onChange(of: settings.deband) { _, v in model.mpv.set("deband", v) }
        Toggle("HDR sur écran compatible", isOn: $settings.hdr).onChange(of: settings.hdr) { _, v in model.mpv.set("target-colorspace-hint", v) }
        Choice(label: "HDR → SDR", options: [("auto", "Auto"), ("bt.2390", "BT.2390"), ("spline", "Spline"), ("st2094-40", "HDR10+"), ("hable", "Hable")], selection: $settings.toneMapping)
          .onChange(of: settings.toneMapping) { _, v in model.mpv.set("tone-mapping", v) }
        Choice(label: "Agrandissement", options: [("ewa_lanczossharp", "Lanczos net"), ("ewa_lanczos", "Lanczos"), ("spline36", "Spline"), ("bilinear", "Rapide")], selection: $scaler)
          .onChange(of: scaler) { _, v in model.mpv.set("scale", v) }
        Choice(label: "Désentrelacement", options: [("auto", "Auto"), ("yes", "Oui"), ("no", "Non")], selection: $deint)
          .onChange(of: deint) { _, v in model.mpv.set("deinterlace", v) }
        Toggle("Décodage matériel (VideoToolbox)", isOn: $settings.hwdec).onChange(of: settings.hwdec) { _, v in model.mpv.set("hwdec", v ? "videotoolbox" : "no") }
      }
    }
    .tint(gold)
    .navigationTitle("Image")
    .onAppear { scaler = model.mpv.string("scale"); deint = model.mpv.string("deinterlace") }
  }
}

// ------------------------------------------------------------------ Son
struct SoundPanel: View {
  @ObservedObject var model: PlayerModel
  @State private var norm = false
  @State private var night = false
  @State private var dialog = false
  @State private var eq: [Double] = Array(repeating: 0, count: 10)
  private let freqs = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]

  var body: some View {
    List {
      Section("Traitement") {
        Toggle("Normaliser le volume", isOn: $norm)
        Toggle("Mode nuit (explosions adoucies)", isOn: $night)
        Toggle("Dialogues renforcés (5.1 / 7.1)", isOn: $dialog)
        MPVSlider(model: model, label: "Volume", prop: "volume", range: 0...200, step: 1) { String(format: "%.0f %%", $0) }
      }
      Section("Égaliseur") {
        HStack(alignment: .bottom, spacing: 4) {
          ForEach(0..<10, id: \.self) { i in
            VStack(spacing: 6) {
              Slider(value: $eq[i], in: -12...12, step: 0.5).rotationEffect(.degrees(-90)).frame(width: 120, height: 26).frame(width: 26, height: 120)
              Text(freqs[i] >= 1000 ? "\(freqs[i] / 1000)k" : "\(freqs[i])").font(.caption2)
            }
          }
        }
        HStack {
          ForEach([("Plat", [Double](repeating: 0, count: 10)), ("Voix", [-2, -1, 0, 1, 3, 4, 4, 2, 0, -1]), ("Cinéma", [4, 3, 1, 0, -1, 0, 1, 2, 3, 3]), ("Basses", [6, 5, 3, 1, 0, 0, 0, 0, 0, 0])], id: \.0) { n, g in
            Button(n) { eq = g }.buttonStyle(.bordered)
          }
        }
      }
    }
    .tint(gold)
    .navigationTitle("Son")
    .onChange(of: norm) { _, _ in apply() }
    .onChange(of: night) { _, _ in apply() }
    .onChange(of: dialog) { _, _ in apply() }
    .onChange(of: eq) { _, _ in apply() }
  }

  private func apply() {
    var f: [String] = []
    if dialog { f.append("lavfi=[pan=stereo|FL=0.5*FC+0.3*FL+0.2*BL|FR=0.5*FC+0.3*FR+0.2*BR]") }
    let bands = zip(freqs, eq).filter { abs($0.1) > 0.05 }.map { "equalizer=f=\($0.0):t=o:w=1:g=\(String(format: "%.1f", $0.1))" }
    if !bands.isEmpty { f.append("lavfi=[\(bands.joined(separator: ","))]") }
    if night { f.append("lavfi=[acompressor=threshold=-24dB:ratio=6:attack=5:release=200:makeup=6]") }
    if norm { f.append("lavfi=[dynaudnorm=f=250:g=15:p=0.9]") }
    model.mpv.set("af", f.joined(separator: ","))
  }
}

// ------------------------------------------------------------------ Lecture
struct PlaybackPanel: View {
  @ObservedObject var model: PlayerModel
  @ObservedObject var settings: Settings
  var body: some View {
    List {
      Section("Vitesse") {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack {
            ForEach([0.5, 0.75, 1.0, 1.1, 1.25, 1.5, 2.0], id: \.self) { v in
              Button(String(format: "×%.2g", v)) { model.setSpeed(v) }
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(abs(model.speed - v) < 0.001 ? gold : Color.white.opacity(0.1), in: Capsule())
                .foregroundStyle(abs(model.speed - v) < 0.001 ? .black : .white)
            }
          }
        }
        MPVSlider(model: model, label: "Vitesse fine", prop: "speed", range: 0.25...4) { String(format: "×%.2f", $0) }
      }
      Section("Navigation") {
        HStack {
          Button { model.mpv.command(["frame-back-step"]) } label: { Label("Image préc.", systemImage: "backward.frame") }.buttonStyle(.bordered)
          Button { model.mpv.command(["frame-step"]) } label: { Label("Image suiv.", systemImage: "forward.frame") }.buttonStyle(.bordered)
        }
        Button(model.ab.0 == nil ? "Boucle A-B : poser le début" : model.ab.1 == nil ? "Poser la fin de la boucle" : "Retirer la boucle") { model.abLoop() }
        Button { model.mpv.command(["screenshot-to-file", NSTemporaryDirectory() + "p12.png", "video"]); saveShot() } label: { Label("Capture dans Photos", systemImage: "camera") }
      }
      Section("Minuterie") {
        HStack {
          ForEach([15, 30, 45, 60, 90], id: \.self) { m in
            Button("\(m) min") { model.sleepAt = Date().addingTimeInterval(Double(m) * 60); model.show(toast: "Pause dans \(m) min") }.buttonStyle(.bordered)
          }
        }
        if model.sleepAt != nil { Button("Annuler la minuterie", role: .destructive) { model.sleepAt = nil } }
      }
      if !model.chapters.isEmpty {
        Section("Chapitres") {
          ForEach(model.chapters.indices, id: \.self) { i in
            Button { model.seek(to: model.chapters[i].time) } label: { HStack { Text(clock(model.chapters[i].time)).monospacedDigit().foregroundStyle(.secondary); Text(model.chapters[i].title) } }
          }
        }
      }
      Section("Enchaînement") {
        Toggle("Passer l'intro sans demander", isOn: $settings.autoSkipIntro)
        Toggle("Épisode suivant automatique", isOn: $settings.autoNext)
        Toggle("Gestes (luminosité, volume, avance)", isOn: $settings.gestures)
        Stepper("Saut : \(Int(settings.seekStep)) s", value: $settings.seekStep, in: 5...30, step: 5)
      }
    }
    .tint(gold)
    .navigationTitle("Lecture")
  }

  private func saveShot() {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
      if let im = UIImage(contentsOfFile: NSTemporaryDirectory() + "p12.png") {
        UIImageWriteToSavedPhotosAlbum(im, nil, nil, nil)
        model.show(toast: "Capture enregistrée dans Photos")
      }
    }
  }
}

// ------------------------------------------------------------------ Infos
struct InfoPanel: View {
  @ObservedObject var model: PlayerModel
  @State private var rows: [(String, String)] = []
  private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

  var body: some View {
    List {
      Section("Infos techniques") {
        ForEach(rows, id: \.0) { k, v in HStack(alignment: .top) { Text(k).foregroundStyle(gold); Spacer(); Text(v).multilineTextAlignment(.trailing) } }
      }
      Section("Gestes") {
        Text("Toucher : afficher / masquer · Double-toucher à gauche / droite : −/+10 s · Glisser horizontalement : avancer / reculer · Glisser à gauche : luminosité · Glisser à droite : volume · Pincer : remplir l'écran · Cadenas : bloquer l'écran")
          .font(.footnote).foregroundStyle(.secondary)
      }
    }
    .navigationTitle("Infos")
    .onAppear(perform: refresh)
    .onReceive(timer) { _ in refresh() }
  }

  private func refresh() {
    let m = model.mpv
    let hw = m.string("hwdec-current")
    rows = [
      ("Fichier", model.request.name),
      ("Vidéo", "\(m.string("video-codec-name").uppercased()) \(m.int("video-params/w"))×\(m.int("video-params/h")) · \(String(format: "%.3f", m.double("container-fps"))) i/s"),
      ("Couleurs", "\(m.string("video-params/primaries")) · \(m.string("video-params/gamma")) · \(m.string("video-params/pixelformat"))"),
      ("Décodage", hw.isEmpty || hw == "no" ? "processeur" : "matériel (\(hw))"),
      ("Écran", "\(String(format: "%.0f", m.double("display-fps"))) Hz · \(m.string("video-sync"))"),
      ("Images perdues", "\(m.int("decoder-frame-drop-count")) décodeur · \(m.int("frame-drop-count")) affichage"),
      ("Débit vidéo", String(format: "%.1f Mb/s", m.double("video-bitrate") / 1e6)),
      ("Audio", "\(m.string("audio-codec-name").uppercased()) · \(m.int("audio-params/channel-count")) canaux · \(m.int("audio-params/samplerate")) Hz"),
      ("Tampon", String(format: "%.0f s · %.1f Mo/s", m.double("demuxer-cache-duration"), m.double("cache-speed") / 1e6)),
      ("Taille", String(format: "%.2f Go", m.double("file-size") / 1e9)),
    ]
  }
}
