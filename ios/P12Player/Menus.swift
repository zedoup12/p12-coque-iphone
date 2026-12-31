// Menus simples du lecteur iPhone, en verre noir comme l'accueil de P12Stream : coins coupés, fin bord gris, deux traits de la couleur de la catégorie.
import SwiftUI
import UIKit

func accentOf(_ cat: String?) -> Color {
  switch cat {
  case "series": return Color(red: 47 / 255, green: 140 / 255, blue: 1)
  case "animes": return Color(red: 1, green: 92 / 255, blue: 157 / 255)
  case "youtube": return Color(red: 1, green: 31 / 255, blue: 45 / 255)
  case "twitch": return Color(red: 145 / 255, green: 70 / 255, blue: 1)
  default: return Color(red: 231 / 255, green: 183 / 255, blue: 95 / 255)
  }
}

/// coins haut droit et bas gauche coupés
struct CutShape: Shape {
  var cut: CGFloat = 16
  func path(in r: CGRect) -> Path {
    var p = Path()
    p.move(to: CGPoint(x: r.minX, y: r.minY))
    p.addLine(to: CGPoint(x: r.maxX - cut, y: r.minY))
    p.addLine(to: CGPoint(x: r.maxX, y: r.minY + cut))
    p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
    p.addLine(to: CGPoint(x: r.minX + cut, y: r.maxY))
    p.addLine(to: CGPoint(x: r.minX, y: r.maxY - cut))
    p.closeSubpath()
    return p
  }
}
struct CutStrokes: Shape {
  var cut: CGFloat = 16
  func path(in r: CGRect) -> Path {
    var p = Path()
    p.move(to: CGPoint(x: r.maxX - cut - 18, y: r.minY))
    p.addLine(to: CGPoint(x: r.maxX - cut, y: r.minY))
    p.addLine(to: CGPoint(x: r.maxX, y: r.minY + cut))
    p.move(to: CGPoint(x: r.minX, y: r.maxY - cut))
    p.addLine(to: CGPoint(x: r.minX + cut, y: r.maxY))
    p.addLine(to: CGPoint(x: r.minX + cut + 18, y: r.maxY))
    return p
  }
}
struct Glass: ViewModifier {
  let accent: Color
  func body(content: Content) -> some View {
    content
      .background(CutShape().fill(Color(red: 5 / 255, green: 5 / 255, blue: 6 / 255).opacity(0.95)))
      .overlay(CutShape().stroke(Color(red: 58 / 255, green: 59 / 255, blue: 62 / 255), lineWidth: 1).allowsHitTesting(false))
      .overlay(CutStrokes().stroke(accent, lineWidth: 1.6).allowsHitTesting(false))
  }
}
extension View {
  func glass(_ accent: Color) -> some View { modifier(Glass(accent: accent)) }
}

struct MenuTitle: View {
  let text: String
  var body: some View { Text(text.uppercased()).font(.system(size: 14, weight: .black)).tracking(1.4).foregroundStyle(.white) }
}

/// une ligne de menu : coche, nom, valeur
struct MenuRow: View {
  let title: String
  var value: String? = nil
  var on = false
  var more = false
  let accent: Color
  let action: () -> Void
  var body: some View {
    Button(action: action) {
      HStack(spacing: 10) {
        Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(accent).opacity(on ? 1 : 0)
        Text(title).font(.system(size: 16, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
        Spacer(minLength: 8)
        if let v = value { Text(v).font(.system(size: 14)).foregroundStyle(.white.opacity(0.6)).lineLimit(1) }
        if more { Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.5)) }
      }
      .padding(.horizontal, 10).frame(height: 44).contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }
}
struct MenuSwitch: View {
  let title: String
  var detail: String? = nil
  let accent: Color
  let on: Bool
  let change: (Bool) -> Void
  var body: some View {
    Toggle(isOn: Binding(get: { on }, set: { change($0) })) {
      VStack(alignment: .leading, spacing: 1) {
        Text(title).font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
        if let d = detail { Text(d).font(.system(size: 12)).foregroundStyle(.white.opacity(0.6)) }
      }
    }
    .tint(accent).padding(.leading, 33).padding(.trailing, 10).frame(minHeight: 46)
  }
}

/// panneau simple : titre, retour éventuel, fermeture
struct SimplePanel: View {
  @ObservedObject var model: PlayerModel
  @Binding var sheet: PlayerSheet?
  let accent: Color

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        if sheet == .sleep || sheet == .advanced {
          Button { sheet = .menu } label: { Image(systemName: "chevron.left").font(.system(size: 15, weight: .bold)).foregroundStyle(.white).frame(width: 34, height: 34).contentShape(Rectangle()) }
            .accessibilityLabel("Retour")
        }
        MenuTitle(text: title)
        Spacer()
        Button { sheet = nil } label: { Image(systemName: "xmark").font(.system(size: 14, weight: .bold)).foregroundStyle(.white.opacity(0.8)).frame(width: 34, height: 34).contentShape(Rectangle()) }
          .accessibilityLabel("Fermer")
      }
      .padding(.leading, 10)
      if sheet == .eps { EpisodeStrip(model: model, accent: accent) { sheet = nil } } else {
        // hauteur du contenu ; défilement seulement s'il ne tient pas dans l'écran
        ViewThatFits(in: .vertical) {
          VStack(alignment: .leading, spacing: 0) { rows }
          ScrollView(showsIndicators: false) { VStack(alignment: .leading, spacing: 0) { rows } }
        }
      }
    }
    .padding(14)
    .glass(accent)
  }

  private var title: String {
    switch sheet {
    case .av: return "Audio et sous-titres"
    case .speed: return "Vitesse"
    case .sleep: return "Arrêt automatique"
    case .eps: return "Épisodes"
    case .advanced: return "Réglages avancés"
    default: return "Réglages"
    }
  }

  @ViewBuilder private var rows: some View {
    switch sheet {
    case .av: tracksRows
    case .speed:
      ForEach(speeds, id: \.self) { v in
        MenuRow(title: v == 1 ? "Normale" : times(v), on: abs(model.speed - v) < 0.001, accent: accent) { model.setSpeed(v); sheet = nil }
      }
    case .sleep: sleepRows
    case .advanced: advancedRows
    default: menuRows
    }
  }

  @ViewBuilder private var tracksRows: some View {
    if model.languages.count > 1 {
      part("Son")
      ForEach(model.languages) { t in
        MenuRow(title: MPVTrack.langName(t.lang), on: model.currentAudio.map { code2($0.lang) == code2(t.lang) } ?? false, accent: accent) { model.chooseAudio(t); sheet = nil }
      }
    }
    part("Sous-titres")
    MenuRow(title: "Désactivés", on: model.sid == nil, accent: accent) { model.chooseSub(nil); sheet = nil }
    if let t = model.frenchFull {
      MenuRow(title: "Français", on: model.sid == t.id, accent: accent) { model.chooseSub(t); sheet = nil }
    } else if model.serverHasFull {
      MenuRow(title: "Français", accent: accent) { model.wantFull(); sheet = nil }
    }
    if let t = model.frenchForced { MenuRow(title: "Passages étrangers", on: model.sid == t.id, accent: accent) { model.chooseSub(t); sheet = nil } }
  }

  @ViewBuilder private var menuRows: some View {
    MenuSwitch(title: "Voix plus claires", accent: accent, on: model.lec.clear == true) { model.setFlag(night: false, $0) }
    MenuSwitch(title: "Mode nuit", detail: "Explosions adoucies", accent: accent, on: model.lec.night == true) { model.setFlag(night: true, $0) }
    if model.next != nil || model.eps.count > 1 {
      MenuSwitch(title: "Épisode suivant tout seul", accent: accent, on: model.autoNext) { model.setAutoNext($0) }
    }
    MenuRow(title: "Arrêt automatique", value: model.sleepName, more: true, accent: accent) { sheet = .sleep }
    MenuRow(title: "Envoyer sur une télé", more: true, accent: accent) { model.airplay() }
    if model.advanced { MenuRow(title: "Réglages avancés", more: true, accent: accent) { sheet = .advanced } }
  }

  @ViewBuilder private var sleepRows: some View {
    MenuRow(title: "Non", on: model.sleepAt == nil && !model.sleepEnd, accent: accent) { model.setSleep(minutes: nil); sheet = .menu }
    MenuRow(title: model.eps.isEmpty ? "Fin de la vidéo" : "Fin de l'épisode", on: model.sleepEnd, accent: accent) { model.setSleep(minutes: nil, end: true); sheet = .menu }
    ForEach([30, 60, 120], id: \.self) { m in
      MenuRow(title: m == 30 ? "30 minutes" : m == 60 ? "1 heure" : "2 heures", accent: accent) { model.setSleep(minutes: m); sheet = .menu }
    }
  }

  @ViewBuilder private var advancedRows: some View {
    MenuRow(title: "Image", more: true, accent: accent) { sheet = .image }
    MenuRow(title: "Son", more: true, accent: accent) { sheet = .sound }
    MenuRow(title: "Pistes audio", more: true, accent: accent) { sheet = .audio }
    MenuRow(title: "Sous-titres", more: true, accent: accent) { sheet = .subs }
    MenuRow(title: "Lecture", more: true, accent: accent) { sheet = .playback }
    MenuRow(title: "Infos", more: true, accent: accent) { sheet = .info }
    MenuRow(title: "Tout remettre d'origine", accent: accent) { model.resetAll(); sheet = nil }
  }

  private func part(_ t: String) -> some View {
    Text(t).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.6)).padding(.leading, 10).padding(.top, 8).padding(.bottom, 2)
  }
}

/// épisodes de la saison, avec leur image et ce qui est déjà vu
struct EpisodeStrip: View {
  @ObservedObject var model: PlayerModel
  let accent: Color
  let done: () -> Void
  var body: some View {
    ScrollViewReader { p in
      ScrollView(.horizontal, showsIndicators: false) {
        LazyHStack(alignment: .top, spacing: 12) {
          ForEach(model.eps) { e in
            Button { if e.now == true { done() } else { model.open(e); done() } } label: { card(e) }.buttonStyle(.plain).id(e.id)
          }
        }
        .padding(.horizontal, 10)
      }
      .onAppear { if let n = model.eps.first(where: { $0.now == true }) { p.scrollTo(n.id, anchor: .center) } }
    }
    .frame(height: 158)
  }
  private func card(_ e: EpInfo) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      ZStack(alignment: .bottomLeading) {
        Color(red: 21 / 255, green: 21 / 255, blue: 27 / 255)
        if let im = model.epArt[e.id] { Image(uiImage: im).resizable().aspectRatio(contentMode: .fill).frame(width: 184, height: 104).clipped() }
        if let s = e.seen, s > 0 { Rectangle().fill(accent).frame(width: 184 * CGFloat(min(100, s)) / 100, height: 3) }
      }
      .frame(width: 184, height: 104)
      .overlay(Rectangle().stroke(e.now == true ? accent : .white.opacity(0.12), lineWidth: e.now == true ? 2 : 1))
      Text("\(e.number). \(e.label)").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
      Text(e.now == true ? "En cours" : (e.seen ?? 0) >= 100 ? "Vu" : " ").font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
    }
    .frame(width: 184)
    .task {
      guard model.epArt[e.id] == nil, let u = e.image, let d = await model.api.picture(u), let im = UIImage(data: d) else { return }
      model.epArt[e.id] = im
    }
  }
}

/// messages avec un bouton pour revenir en arrière
struct NotesView: View {
  @ObservedObject var model: PlayerModel
  let accent: Color
  var body: some View {
    VStack(alignment: .trailing, spacing: 10) {
      ForEach(model.notes) { n in
        VStack(alignment: .leading, spacing: 8) {
          Text(n.text).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
          if let b = n.button {
            Button { model.act(n) } label: {
              Text(b).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white).padding(.horizontal, 12).padding(.vertical, 7).background(Capsule().fill(.white.opacity(0.14)))
            }
            .buttonStyle(.plain)
          }
        }
        .padding(14).frame(maxWidth: 300, alignment: .leading).glass(accent)
      }
    }
  }
}

struct StillView: View {
  @ObservedObject var model: PlayerModel
  let accent: Color
  var body: some View {
    ZStack {
      Color.black.opacity(0.5)
      VStack(alignment: .leading, spacing: 12) {
        MenuTitle(text: "Tu regardes encore ?")
        Text("Sans réponse, arrêt dans \(model.stillLeft) s. Ta place est gardée.").font(.system(size: 14)).foregroundStyle(.white.opacity(0.7))
        HStack(spacing: 12) {
          GlassButton(title: "Continuer", fill: accent) { model.goOn() }
          GlassButton(title: "Arrêter là") { model.close() }
        }
      }
      .padding(22).glass(accent)
    }
  }
}
struct GlassButton: View {
  let title: String
  var fill: Color? = nil
  let action: () -> Void
  var body: some View {
    Button(action: action) {
      Text(title).font(.system(size: 15, weight: .bold)).foregroundStyle(fill == nil ? Color.white : Color.black)
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 8).fill(fill ?? Color.white.opacity(0.14)))
    }
    .buttonStyle(PressStyle())
  }
}
