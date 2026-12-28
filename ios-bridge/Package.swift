// swift-tools-version:5.3
// Pont Tauri (plugin « p12player ») compilé dans la bibliothèque Rust par build.rs.
// Le lecteur lui-même (MPVKit) est dans l'app : classe Objective-C « P12NativeLauncher ».
import PackageDescription

let package = Package(
  name: "P12PlayerBridge",
  platforms: [.iOS(.v13)],
  products: [
    .library(name: "P12PlayerBridge", type: .static, targets: ["P12PlayerBridge"])
  ],
  dependencies: [
    .package(name: "Tauri", path: ".tauri/tauri-api")
  ],
  targets: [
    .target(name: "P12PlayerBridge", dependencies: [.byName(name: "Tauri")], path: "Sources")
  ]
)
