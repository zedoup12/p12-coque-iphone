fn main() {
    // iPhone : pont Swift du plugin « p12player » (ios-bridge), compilé et lié dans la bibliothèque Rust
    #[cfg(target_os = "macos")]
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("ios") {
        ios_bridge();
    }
    tauri_build::try_build(
        tauri_build::Attributes::new().app_manifest(tauri_build::AppManifest::new().commands(&["native_play", "native_stop", "app_info", "open_url", "discord_profile", "remind"])),
    )
    .expect("tauri-build");
}

#[cfg(target_os = "macos")]
fn ios_bridge() {
    use std::path::{Path, PathBuf};
    fn copy_dir(from: &Path, to: &Path) {
        std::fs::create_dir_all(to).unwrap();
        for e in std::fs::read_dir(from).unwrap().flatten() {
            let name = e.file_name();
            if [".build", "Package.resolved", "Tests"].iter().any(|s| name == *s) {
                continue;
            }
            let p = e.path();
            if p.is_dir() {
                copy_dir(&p, &to.join(&name));
            } else {
                std::fs::copy(&p, to.join(&name)).unwrap();
            }
        }
    }
    let bridge = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("ios-bridge");
    let api = std::env::var("DEP_TAURI_IOS_LIBRARY_PATH").expect("DEP_TAURI_IOS_LIBRARY_PATH");
    let dest = bridge.join(".tauri").join("tauri-api");
    let _ = std::fs::remove_dir_all(&dest);
    copy_dir(Path::new(&api), &dest);
    println!("cargo:rerun-if-changed=ios-bridge/Sources");
    println!("cargo:rerun-if-changed=ios-bridge/Package.swift");
    tauri_utils::build::link_apple_library("P12PlayerBridge", &bridge);
}
