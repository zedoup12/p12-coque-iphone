// Pont vers Swift (ios-bridge/Sources/P12PlayerBridge/P12PlayerPlugin.swift)
use crate::Job;
use serde_json::{json, Value};
use tauri::{plugin::{Builder, PluginHandle, TauriPlugin}, AppHandle, Manager, Runtime, Wry};

#[cfg(target_os = "ios")]
tauri::ios_plugin_binding!(init_plugin_p12player);

pub struct Player<R: Runtime>(PluginHandle<R>);

pub fn plugin() -> TauriPlugin<Wry> {
    Builder::new("p12player")
        .setup(|app, _api| {
            #[cfg(target_os = "ios")]
            {
                let h = _api.register_ios_plugin(init_plugin_p12player)?;
                app.manage(Player(h));
            }
            let _ = app;
            Ok(())
        })
        .build()
}

#[cfg(mobile)]
fn call(app: &AppHandle, cmd: &str, arg: impl serde::Serialize) -> Result<Value, String> {
    let p = app.try_state::<Player<Wry>>().ok_or("indisponible sur cet appareil")?;
    p.0.run_mobile_plugin::<Value>(cmd, arg).map_err(|e| e.to_string())
}
#[cfg(not(mobile))]
fn call(app: &AppHandle, _: &str, _: impl serde::Serialize) -> Result<Value, String> {
    let _ = app.try_state::<Player<Wry>>().map(|p| std::ptr::from_ref(&p.0));
    Err("iPhone seulement".into())
}

pub fn play(app: &AppHandle, job: Job) -> Result<(), String> { call(app, "play", job).map(|_| ()) }
/// Ferme le lecteur natif : la vidéo continue sur un autre appareil
pub fn stop(app: &AppHandle) -> Result<(), String> { call(app, "stop", json!({})).map(|_| ()) }
pub fn open_url(app: &AppHandle, url: String) -> Result<(), String> { call(app, "openUrl", json!({ "url": url })).map(|_| ()) }
/// Accès retenu par la page du site : « valeur » ou « valeur; p12door=… » (suite de l'en-tête « Cookie: p12auth= »)
pub fn cookie(app: &AppHandle) -> Option<String> { call(app, "cookie", json!({})).ok()?["cookie"].as_str().map(str::to_string) }
/// Identifiant (32 caractères hexadécimaux) et nom de cet appareil auprès du serveur
pub fn device(app: &AppHandle) -> (String, String) {
    let v = call(app, "device", json!({})).unwrap_or_default();
    let id = v["id"].as_str().unwrap_or("").to_lowercase().replace('-', "");
    let id = if id.len() == 32 && id.bytes().all(|b| b.is_ascii_hexdigit()) { id } else { crate::relay::new_id() };
    (id, v["name"].as_str().unwrap_or("iPhone").to_string())
}
/// Chromecast annoncés sur le réseau, trouvés par le service d'Apple : [{ ip, port, txt: { id, fn, md… } }]
pub fn chromecasts(app: &AppHandle, ms: u64) -> Vec<Value> {
    call(app, "chromecasts", json!({ "ms": ms })).ok().and_then(|v| v["list"].as_array().cloned()).unwrap_or_default()
}
/// Écran gardé allumé pendant que l'iPhone sert de passage vers une télé
pub fn awake(app: &AppHandle, on: bool) { let _ = call(app, "awake", json!({ "on": on })); }

/// Alertes « allume le PC » 2 jours, 1 jour et 4 heures avant la fin (secondes depuis 1970) ; remplace les précédentes
pub fn remind(app: &AppHandle, expire: f64) -> Result<(), String> { call(app, "remind", json!({ "expire": expire })).map(|_| ()) }

pub fn info(app: &AppHandle) -> Value {
    let mut v = call(app, "info", json!({})).unwrap_or_else(|_| json!({}));
    v["platform"] = "ios".into();
    v["version"] = env!("CARGO_PKG_VERSION").into();
    v
}
