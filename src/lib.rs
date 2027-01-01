// P12Stream pour iPhone / iPad.
// L'écran est le site P12Stream (WKWebView) ; un script (inject.js) envoie « Lire » au lecteur Swift (libmpv, ios/P12Player).
//   direct.rs : la vidéo vient directement du PC serveur, avec le relais internet en secours ;
//   relay.rs  : les télés du réseau de l'iPhone (Chromecast, DLNA) prêtées au serveur, quand on est ailleurs qu'à la maison.
mod api;
mod direct;
mod mobile;
mod relay;

use api::{Session, Who};
use serde::{Deserialize, Serialize};
use std::sync::Mutex;
use std::time::Duration;
use tauri::{utils::config::BackgroundThrottlingPolicy, WebviewUrl, WebviewWindowBuilder};

const SERVER: &str = "https://p12stream.fr/";

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PlayRequest {
    pub file_id: String,
    pub name: String,
    pub category: Option<String>,
    pub title: Option<String>,
    pub poster: Option<String>,
    pub start: Option<f64>,
    pub profile_id: Option<String>,
    pub ptoken: Option<String>,
}

/// Ce que le lecteur reçoit : adresse du serveur, accès, fichier demandé
#[derive(Debug, Clone, Serialize)]
pub struct Job {
    pub base: String,
    pub cookie: Option<String>,
    /// passage local vers la vidéo en direct (direct.rs) ; None : adresse habituelle du serveur
    pub gate: Option<String>,
    pub req: PlayRequest,
}

/// Profil ouvert sur le site, pour le relais vers les télés
static WHO: Mutex<Option<Who>> = Mutex::new(None);
fn site_session() -> Option<Session> {
    let w = WHO.lock().unwrap_or_else(|e| e.into_inner()).clone()?;
    if w.cookie.is_none() || w.profile_id.is_none() { return None; }
    Session::new(SERVER, w)
}

/// Bouton « Lire » du site
#[tauri::command]
async fn native_play(app: tauri::AppHandle, req: PlayRequest) -> Result<(), String> {
    // réseau et pont Swift bloquants : jamais sur le fil principal
    tauri::async_runtime::spawn_blocking(move || {
        let cookie = mobile::cookie(&app);
        let who = Who { cookie: cookie.clone(), profile_id: req.profile_id.clone(), ptoken: req.ptoken.clone() };
        let gate = Session::new(SERVER, who).and_then(|s| direct::open(&s, &req.file_id));
        mobile::play(&app, Job { base: SERVER.into(), cookie, gate, req })
    }).await.map_err(|e| e.to_string())?
}

/// Changer d'appareil : le lecteur se ferme quand la vidéo continue ailleurs
#[tauri::command]
async fn native_stop(app: tauri::AppHandle) -> Result<(), String> {
    tauri::async_runtime::spawn_blocking(move || mobile::stop(&app)).await.map_err(|e| e.to_string())?
}

/// Profil choisi sur le site et son jeton (même commande que l'appli Windows, qui s'en sert aussi pour Discord)
#[tauri::command]
async fn discord_profile(app: tauri::AppHandle, profile_id: Option<String>, ptoken: Option<String>) -> Result<(), String> {
    tauri::async_runtime::spawn_blocking(move || {
        let who = Who { cookie: mobile::cookie(&app), profile_id, ptoken };
        *WHO.lock().unwrap_or_else(|e| e.into_inner()) = Some(who);
    }).await.map_err(|e| e.to_string())
}

/// Version, et date d'expiration de la signature
#[tauri::command]
async fn app_info(app: tauri::AppHandle) -> Result<serde_json::Value, String> {
    tauri::async_runtime::spawn_blocking(move || mobile::info(&app)).await.map_err(|e| e.to_string())
}

/// Alertes « allume le PC » avant l'arrêt de l'appli
#[tauri::command]
async fn remind(app: tauri::AppHandle, expire: f64) -> Result<(), String> {
    tauri::async_runtime::spawn_blocking(move || mobile::remind(&app, expire)).await.map_err(|e| e.to_string())?
}

/// Ouvre une adresse dans le navigateur ou l'appli qui convient
#[tauri::command]
async fn open_url(app: tauri::AppHandle, url: String) -> Result<(), String> {
    if !url.starts_with("https://") { return Err("adresse refusée".into()); }
    tauri::async_runtime::spawn_blocking(move || mobile::open_url(&app, url)).await.map_err(|e| e.to_string())?
}

fn relay_spawn(app: tauri::AppHandle) {
    std::thread::Builder::new().name("relais".into()).spawn(move || {
        std::thread::sleep(Duration::from_secs(3)); // le pont Swift finit de se charger
        let (id, name) = mobile::device(&app);
        relay::run(site_session, app, id, name);
    }).ok();
}

/// Info.plist déclare-t-il WKAppBoundDomains ? (depuis la 0.2.4 : cache du site et musique gardée, serveur coupé ; le retirer du paquet suffit pour revenir en arrière)
fn app_bound() -> bool {
    let plist = std::env::current_exe().ok().and_then(|p| std::fs::read(p.parent()?.join("Info.plist")).ok()).unwrap_or_default();
    let key = b"WKAppBoundDomains";
    plist.windows(key.len()).any(|w| w == key)
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    // une télé qui raccroche en pleine vidéo ne doit pas fermer l'appli (signal SIGPIPE ignoré, comme dans tout programme Rust)
    #[cfg(unix)]
    {
        extern "C" { fn signal(sig: i32, action: usize) -> usize; }
        unsafe { signal(13, 1); }
    }
    tauri::Builder::default()
        .plugin(mobile::plugin())
        .invoke_handler(tauri::generate_handler![native_play, native_stop, app_info, open_url, discord_profile, remind])
        .setup(|app| {
            WebviewWindowBuilder::new(app, "main", WebviewUrl::External(SERVER.parse()?))
                .initialization_script(include_str!("inject.js"))
                // les deux vont ensemble, sinon iOS bloque inject.js : on suit ce que dit Info.plist
                .limit_navigations_to_app_bound_domains(app_bound())
                // sous le lecteur vidéo, la page reste éveillée : elle reçoit les ordres des autres appareils
                .background_throttling(BackgroundThrottlingPolicy::Disabled)
                .build()?;
            relay_spawn(app.handle().clone());
            Ok(())
        })
        .run(tauri::generate_context!())
        .expect("impossible de démarrer P12Stream");
}
