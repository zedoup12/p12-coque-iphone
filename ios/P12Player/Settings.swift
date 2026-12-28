// Réglages du lecteur iPhone, gardés d'une lecture à l'autre (UserDefaults)
import Foundation
import SwiftUI

final class Settings: ObservableObject {
  static let shared = Settings()
  private let d = UserDefaults.standard

  @Published var hwdec: Bool { didSet { d.set(hwdec, forKey: "hwdec") } }
  @Published var hdr: Bool { didSet { d.set(hdr, forKey: "hdr") } }
  @Published var smooth: Bool { didSet { d.set(smooth, forKey: "smooth") } }
  @Published var deband: Bool { didSet { d.set(deband, forKey: "deband") } }
  @Published var toneMapping: String { didSet { d.set(toneMapping, forKey: "toneMapping") } }
  @Published var cacheMB: Int { didSet { d.set(cacheMB, forKey: "cacheMB") } }
  @Published var subScale: Double { didSet { d.set(subScale, forKey: "subScale") } }
  @Published var seekStep: Double { didSet { d.set(seekStep, forKey: "seekStep") } }
  @Published var autoNext: Bool { didSet { d.set(autoNext, forKey: "autoNext") } }
  @Published var autoSkipIntro: Bool { didSet { d.set(autoSkipIntro, forKey: "autoSkipIntro") } }
  @Published var gestures: Bool { didSet { d.set(gestures, forKey: "gestures") } }

  private init() {
    d.register(defaults: [
      "hwdec": true, "hdr": true, "smooth": false, "deband": true, "toneMapping": "auto", "cacheMB": 400,
      "subScale": 1.0, "seekStep": 10.0, "autoNext": true, "autoSkipIntro": false, "gestures": true,
    ])
    hwdec = d.bool(forKey: "hwdec")
    hdr = d.bool(forKey: "hdr")
    smooth = d.bool(forKey: "smooth")
    deband = d.bool(forKey: "deband")
    toneMapping = d.string(forKey: "toneMapping") ?? "auto"
    cacheMB = d.integer(forKey: "cacheMB")
    subScale = d.double(forKey: "subScale")
    seekStep = d.double(forKey: "seekStep")
    autoNext = d.bool(forKey: "autoNext")
    autoSkipIntro = d.bool(forKey: "autoSkipIntro")
    gestures = d.bool(forKey: "gestures")
  }
}
