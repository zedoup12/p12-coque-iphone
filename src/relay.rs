// Relais : les télés du réseau de l'iPhone, prêtées au serveur P12Stream quand il est ailleurs.
//
// L'appli demande au serveur s'il a un ordre (POST /api/relais/attente, réponse dès qu'il y en a un) et lui renvoie ce qu'elle reçoit
// (POST /api/relais/retour). Le serveur garde toute la logique (Chromecast, DLNA) ; ici, seulement quatre gestes :
//   find  : chercher les télés du réseau, seulement quand quelqu'un le demande sur le site ;
//   open / data / close : une connexion vers une télé trouvée par cette recherche, et vers rien d'autre ;
//   serve : recevoir la vidéo du serveur et la donner à la télé, si elle ne sait pas la prendre elle-même sur internet.
// Au même endroit que le serveur, il répond « home » et rien ne se passe. L'appli doit rester ouverte : iOS arrête tout en arrière-plan.
use crate::{api::Session, mobile};
use tauri::AppHandle;
use base64::{engine::general_purpose::STANDARD as B64, Engine as _};
use serde_json::{json, Value};
use std::collections::{HashMap, HashSet};
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{IpAddr, Ipv4Addr, SocketAddr, TcpListener, TcpStream, UdpSocket};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{mpsc, Arc, LazyLock, Mutex};
use std::time::{Duration, Instant};

/// Télés qui ont répondu à une recherche : seules adresses que le serveur peut joindre par ici, et seules à recevoir la vidéo
type Seen = Arc<Mutex<HashSet<Ipv4Addr>>>;
type Pipes = Arc<Mutex<HashMap<u64, mpsc::Sender<Vec<u8>>>>>;

static SEEN: LazyLock<Seen> = LazyLock::new(Default::default);
static PROXY: Mutex<Option<Proxy>> = Mutex::new(None);
/// Liaisons ouvertes vers des télés en ce moment
static BUSY: AtomicUsize = AtomicUsize::new(0);
struct Busy;
impl Busy { fn new() -> Self { BUSY.fetch_add(1, Ordering::SeqCst); Busy } }
impl Drop for Busy { fn drop(&mut self) { BUSY.fetch_sub(1, Ordering::SeqCst); } }

/// Identifiant au hasard, en hexadécimal (32 caractères)
pub fn new_id() -> String {
    use std::hash::{BuildHasher, Hasher};
    let half = || std::collections::hash_map::RandomState::new().build_hasher().finish();
    format!("{:016x}{:016x}", half(), half())
}

/// Tourne pour toujours. `session` : droits du profil ouvert sur le site (None = personne)
pub fn run(session: impl Fn() -> Option<Session>, app: AppHandle, id: String, name: String) {
    {
        // écran gardé allumé tant qu'une télé passe par ici (redit de temps en temps : le lecteur vidéo le remet à zéro)
        let app = app.clone();
        std::thread::spawn(move || {
            let mut was = false;
            loop {
                let on = BUSY.load(Ordering::SeqCst) > 0;
                if on || was { mobile::awake(&app, on); }
                was = on;
                std::thread::sleep(Duration::from_secs(10));
            }
        });
    }
    let mut wait = 3;
    loop {
        let Some(s) = session() else { std::thread::sleep(Duration::from_secs(5)); continue };
        let nap = match serve(&s, &session, &app, &id, &name) {
            End::Home => 30,
            End::Refused => 60,
            End::Lost(worked) => { wait = if worked { 3 } else { (wait * 2).min(60) }; wait }
            End::Changed => 0,
        };
        std::thread::sleep(Duration::from_secs(nap));
    }
}

enum End { Home, Refused, Lost(bool), Changed }

/// Une liaison avec le serveur, jusqu'à une coupure ou un changement de profil
fn serve(s: &Session, session: &impl Fn() -> Option<Session>, app: &AppHandle, id: &str, name: &str) -> End {
    let run = new_id();
    let pipes: Pipes = Default::default();
    let (tx, rx) = mpsc::channel::<Value>();
    {
        let (s, id, run) = (s.clone(), id.to_string(), run.clone());
        std::thread::spawn(move || send_back(s, id, run, rx));
    }
    let (mut ack, mut worked, mut misses) = (0u64, false, 0);
    let end = loop {
        if !session().is_some_and(|n| n.who == s.who) { break End::Changed; }
        let r = s.post("/api/relais/attente", &json!({ "id": id, "run": run, "name": name, "ack": ack, "can": [], "profileId": s.who.profile_id }), Duration::from_secs(40));
        let v = match r {
            Ok(v) => v,
            Err(400..=499) => break End::Refused, // profil enfant, code PIN, ou serveur d'avant le relais
            Err(_) if misses < 5 => { misses += 1; std::thread::sleep(Duration::from_secs(2)); continue }
            Err(_) => break End::Lost(worked),
        };
        if v["home"].as_bool() == Some(true) { break End::Home; }
        (worked, misses) = (true, 0);
        for j in v["jobs"].as_array().into_iter().flatten() {
            let n = j["n"].as_u64().unwrap_or(0);
            if n <= ack { continue; } // renvoyé après une coupure : déjà fait
            ack = n;
            job(j, s, app, &tx, &pipes);
        }
    };
    pipes.lock().unwrap().clear();
    end
}

/// Renvoie au serveur, dans l'ordre et par paquets, ce que les télés répondent
fn send_back(s: Session, id: String, run: String, rx: mpsc::Receiver<Value>) {
    let mut n = 0u64;
    while let Ok(first) = rx.recv() {
        let mut items = vec![first];
        let mut size = 0;
        while size < 400_000 {
            let Ok(x) = rx.try_recv() else { break };
            size += x["d"].as_str().map_or(100, str::len);
            items.push(x);
        }
        n += 1;
        let body = json!({ "id": id, "run": run, "n": n, "items": items, "profileId": s.who.profile_id });
        for _ in 0..8 {
            match s.post("/api/relais/retour", &body, Duration::from_secs(15)) {
                Ok(_) | Err(400..=499) => break,
                Err(_) => std::thread::sleep(Duration::from_secs(1)),
            }
        }
    }
}

fn job(j: &Value, s: &Session, app: &AppHandle, tx: &mpsc::Sender<Value>, pipes: &Pipes) {
    let known = |ip: Option<Ipv4Addr>| ip.filter(|i| SEEN.lock().unwrap().contains(i));
    let id = j["s"].as_u64().unwrap_or(0);
    let ip = j["ip"].as_str().and_then(|x| x.parse::<Ipv4Addr>().ok());
    match j["op"].as_str().unwrap_or("") {
        "find" => {
            let (tx, k, app) = (tx.clone(), j["k"].clone(), app.clone());
            let ms = j["ms"].as_u64().unwrap_or(5000).clamp(1000, 15000);
            std::thread::spawn(move || {
                let l: Vec<Value> = look(&app, Duration::from_millis(ms)).into_iter().map(|(t, ip, d)| json!({ "t": t, "ip": ip.to_string(), "d": B64.encode(d) })).collect();
                let _ = tx.send(json!({ "op": "answer", "k": k, "l": l }));
            });
        }
        "open" => {
            let port = j["port"].as_u64().and_then(|p| u16::try_from(p).ok()).filter(|p| *p > 0);
            let (Some(ip), Some(port)) = (known(ip), port) else { let _ = tx.send(json!({ "op": "close", "s": id })); return };
            let (to, from) = mpsc::channel();
            pipes.lock().unwrap().insert(id, to);
            let (tx, pipes) = (tx.clone(), pipes.clone());
            std::thread::spawn(move || { let _busy = Busy::new(); pipe(id, SocketAddr::from((ip, port)), &tx, from); pipes.lock().unwrap().remove(&id); let _ = tx.send(json!({ "op": "close", "s": id })); });
        }
        "data" => {
            if let Ok(d) = B64.decode(j["d"].as_str().unwrap_or("")) {
                if let Some(p) = pipes.lock().unwrap().get(&id) { let _ = p.send(d); }
            }
        }
        "close" => { pipes.lock().unwrap().remove(&id); }
        "serve" => {
            // « file » : le serveur demande si cette vidéo est gardée sur l'appareil ; jamais sur l'iPhone
            if j["file"].is_string() { let _ = tx.send(json!({ "op": "answer", "k": j["k"], "copy": false })); return; }
            let r = known(ip).and_then(local_for).zip(Proxy::port(&s.base));
            let _ = tx.send(match r {
                Some((ip, port)) => json!({ "op": "answer", "k": j["k"], "ip": ip.to_string(), "port": port}),
                None => json!({ "op": "answer", "k": j["k"], "error": "L'appli n'a pas pu préparer le passage de la vidéo" }),
            });
        }
        _ => {}
    }
}

/// Une connexion vers une télé : ce que dit le serveur part vers elle, ce qu'elle répond revient
fn pipe(id: u64, to: SocketAddr, tx: &mpsc::Sender<Value>, from: mpsc::Receiver<Vec<u8>>) {
    let Ok(sock) = TcpStream::connect_timeout(&to, Duration::from_secs(5)) else { return };
    let _ = sock.set_nodelay(true);
    let Ok(mut reader) = sock.try_clone() else { return };
    let _ = tx.send(json!({ "op": "opened", "s": id }));
    let back = {
        let tx = tx.clone();
        std::thread::spawn(move || {
            let mut b = vec![0u8; 16 * 1024];
            while let Ok(n) = reader.read(&mut b) {
                if n == 0 || tx.send(json!({ "op": "data", "s": id, "d": B64.encode(&b[..n]) })).is_err() { break; }
            }
        })
    };
    let mut w = &sock;
    loop {
        match from.recv_timeout(Duration::from_millis(500)) {
            Ok(d) => if w.write_all(&d).is_err() { break },
            Err(mpsc::RecvTimeoutError::Timeout) => if back.is_finished() { break }, // la télé a raccroché
            Err(mpsc::RecvTimeoutError::Disconnected) => break,                      // le serveur a fini
        }
    }
    let _ = sock.shutdown(std::net::Shutdown::Both);
    let _ = back.join();
}

// ---------------------------------------------------------------- recherche des télés
/// Adresse de cet appareil sur le réseau qui mène à `to` (aucun paquet n'est envoyé)
fn local_for(to: Ipv4Addr) -> Option<Ipv4Addr> {
    let s = UdpSocket::bind((Ipv4Addr::UNSPECIFIED, 0)).ok()?;
    s.connect((to, 9)).ok()?;
    match s.local_addr().ok()?.ip() { IpAddr::V4(i) if i.is_private() || i.is_loopback() => Some(i), _ => None }
}
/// Adresses de cet appareil : celle de la route vers internet, et celles des réseaux de maison habituels
fn locals() -> Vec<Ipv4Addr> {
    let mut l: Vec<Ipv4Addr> = [[8, 8, 8, 8], [192, 168, 1, 1], [192, 168, 0, 1], [10, 0, 0, 1], [172, 16, 0, 1]].into_iter().filter_map(|a| local_for(a.into())).filter(|i| !i.is_loopback()).collect();
    l.sort();
    l.dedup();
    l
}
fn mdns_question() -> Vec<u8> {
    let mut q = vec![0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0];
    for p in ["_googlecast", "_tcp", "local"] { q.push(p.len() as u8); q.extend(p.bytes()); }
    q.extend([0, 0, 12, 0x80, 1]);
    q
}
fn ssdp_question(kind: &str, host: &str) -> Vec<u8> {
    format!("M-SEARCH * HTTP/1.1\r\nHOST: {host}:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 2\r\nST: {kind}\r\n\r\n").into_bytes()
}
/// Cherche, et retient qui a répondu : seules ces télés pourront demander une vidéo
fn look(app: &AppHandle, during: Duration) -> Vec<(&'static str, Ipv4Addr, Vec<u8>)> {
    // deux recherches en même temps : celle d'Apple (sûre pour les Chromecast), et une question à chaque adresse du réseau
    let bonjour = { let app = app.clone(); std::thread::spawn(move || mobile::chromecasts(&app, during.as_millis() as u64)) };
    let mut l = find(during);
    for c in bonjour.join().unwrap_or_default() {
        let Some(ip) = c["ip"].as_str().and_then(|x| x.parse::<Ipv4Addr>().ok()).filter(|i| i.is_private()) else { continue };
        if let Some(d) = announce(&c) { l.push(("mdns", ip, d)); }
    }
    SEEN.lock().unwrap().extend(l.iter().map(|x| x.1));
    l
}
/// Chromecast trouvé par iOS, remis sous la forme d'une réponse mDNS (TXT puis SRV) : la seule que le serveur sait lire
fn announce(c: &Value) -> Option<Vec<u8>> {
    let txt = c["txt"].as_object()?;
    let id = txt.get("id")?.as_str().filter(|i| !i.is_empty())?;
    let port = u16::try_from(c["port"].as_u64()?).ok()?;
    let mut name = vec![];
    for p in [&id[..id.len().min(60)], "_googlecast", "_tcp", "local"] { name.push(p.len() as u8); name.extend(p.bytes()); }
    name.push(0);
    let mut data = vec![];
    for (k, v) in txt { let e = format!("{k}={}", v.as_str().unwrap_or("")); if e.len() < 256 { data.push(e.len() as u8); data.extend(e.bytes()); } }
    let mut d = vec![0, 0, 0x84, 0, 0, 0, 0, 2, 0, 0, 0, 0];
    let mut record = |kind: u16, body: &[u8]| {
        d.extend(&name);
        d.extend(kind.to_be_bytes());
        d.extend([0, 1, 0, 0, 0, 120]);
        d.extend((body.len() as u16).to_be_bytes());
        d.extend(body);
    };
    record(16, &data);
    let p = port.to_be_bytes();
    record(33, &[0, 0, 0, 0, p[0], p[1], 0]);
    Some(d)
}
/// Questions Chromecast (mDNS) et DLNA (SSDP) ; renvoie les réponses telles quelles, le serveur les lit
fn find(during: Duration) -> Vec<(&'static str, Ipv4Addr, Vec<u8>)> {
    let kinds = ["urn:schemas-upnp-org:device:MediaRenderer:1", "urn:schemas-upnp-org:service:AVTransport:1"];
    let mdns = mdns_question();
    let ask = |s: &UdpSocket, what: &str, to: Ipv4Addr| {
        if what == "mdns" { let _ = s.send_to(&mdns, (to, 5353)); }
        else { for k in kinds { let _ = s.send_to(&ssdp_question(k, &to.to_string()), (to, 1900)); } }
    };
    let mut socks = vec![];
    for ip in locals() {
        for what in ["mdns", "ssdp"] {
            let Ok(s) = UdpSocket::bind((ip, 0)) else { continue };
            let _ = s.set_nonblocking(true);
            socks.push((what, ip, s));
        }
    }
    let (t0, mut round, mut out) = (Instant::now(), 0u64, vec![]);
    let mut known = HashSet::new();
    let mut b = vec![0u8; 9000];
    while t0.elapsed() < during {
        if t0.elapsed() >= Duration::from_millis(1200 * round) { // en Wi-Fi, une question se perd facilement
            round += 1;
            for (what, ip, s) in &socks {
                // Apple réserve la multidiffusion à quelques applis, chaque adresse du réseau est donc questionnée
                if round <= 2 {
                    let [x, y, z, me] = ip.octets();
                    for n in (1..255).filter(|n| *n != me) { ask(s, what, Ipv4Addr::new(x, y, z, n)); if n % 32 == 0 { std::thread::sleep(Duration::from_millis(5)); } }
                }
            }
        }
        for (what, _, s) in &socks {
            while let Ok((n, from)) = s.recv_from(&mut b) {
                let IpAddr::V4(ip) = from.ip() else { continue };
                if !(ip.is_private() || ip.is_loopback()) || out.len() >= 300 { continue; }
                let d = b[..n].to_vec();
                if known.insert((ip, d.clone())) { out.push((*what, ip, d)); }
            }
        }
        std::thread::sleep(Duration::from_millis(40));
    }
    out
}

// ---------------------------------------------------------------- la vidéo passe par ici
/// Petit serveur du réseau local : une télé trouvée lui demande /tv/… (adresse signée par le serveur P12Stream), il la prend sur internet
struct Proxy { port: u16, base: Arc<Mutex<String>>, dead: Arc<AtomicBool> }
impl Proxy {
    /// Démarré au premier besoin seulement
    fn port(base: &str) -> Option<u16> {
        let mut slot = PROXY.lock().unwrap();
        if let Some(p) = slot.as_ref().filter(|p| !p.dead.load(Ordering::SeqCst)) { *p.base.lock().unwrap() = base.to_string(); return Some(p.port); }
        let l = TcpListener::bind((Ipv4Addr::UNSPECIFIED, 0)).ok()?;
        let at = l.local_addr().ok()?;
        let base = Arc::new(Mutex::new(base.to_string()));
        // sans aucun droit du profil : l'adresse signée suffit, et la télé n'obtient rien d'autre
        let http = reqwest::blocking::Client::builder().timeout(None).connect_timeout(Duration::from_secs(15)).redirect(reqwest::redirect::Policy::none()).build().ok()?;
        let dead = Arc::new(AtomicBool::new(false));
        let (b, gone) = (base.clone(), dead.clone());
        std::thread::Builder::new().name("relais-video".into()).spawn(move || {
            let (mut fails, mut door) = (0, Some(l));
            loop {
                match door.as_ref().map(TcpListener::accept) {
                    Some(Ok((c, from))) => {
                        fails = 0;
                        if !matches!(from.ip(), IpAddr::V4(i) if SEEN.lock().unwrap().contains(&i)) { continue; }
                        let (http, base) = (http.clone(), b.lock().unwrap().clone());
                        std::thread::spawn(move || { let _busy = Busy::new(); let _ = pass(c, &http, &base); });
                    }
                    // iOS ferme les passages d'une appli mise en veille : rouvert au même endroit au réveil, sinon remplacé
                    _ => {
                        fails += 1;
                        drop(door.take()); // d'abord refermé, sinon la place est prise
                        if fails > 20 { gone.store(true, Ordering::SeqCst); return; }
                        std::thread::sleep(Duration::from_millis(500));
                        door = TcpListener::bind(at).ok();
                    }
                }
            }
        }).ok()?;
        *slot = Some(Proxy { port: at.port(), base, dead });
        Some(at.port())
    }
}
fn pass(c: TcpStream, http: &reqwest::blocking::Client, base: &str) -> std::io::Result<()> {
    c.set_read_timeout(Some(Duration::from_secs(20)))?;
    c.set_write_timeout(Some(Duration::from_secs(1800)))?; // télé en pause : elle ne lit plus rien, mais garde sa connexion
    let mut head = vec![];
    for l in BufReader::new(c.try_clone()?.take(16 * 1024)).lines() { let l = l?; if l.is_empty() { break; } head.push(l); }
    let mut out = &c;
    let mut first = head.first().map(String::as_str).unwrap_or("").split(' ');
    let (method, path) = (first.next().unwrap_or(""), first.next().unwrap_or(""));
    if base.is_empty() || !matches!(method, "GET" | "HEAD" | "OPTIONS") || !path.starts_with("/tv/") || path.contains("..") { return out.write_all(b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"); }
    let mut rq = http.request(method.parse().unwrap(), format!("{}{path}", base.trim_end_matches('/')));
    for l in &head[1..] {
        let Some((k, v)) = l.split_once(':') else { continue };
        if matches!(k.to_ascii_lowercase().as_str(), "range" | "accept" | "user-agent" | "origin" | "transfermode.dlna.org" | "getcontentfeatures.dlna.org") { rq = rq.header(k, v.trim()); }
    }
    let Ok(r) = rq.send() else { return out.write_all(b"HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n") };
    forward(r, method, out)
}
/// Réponse du serveur passée telle quelle à la télé
fn forward(mut r: reqwest::blocking::Response, method: &str, mut out: &TcpStream) -> std::io::Result<()> {
    let mut h = format!("HTTP/1.1 {} {}\r\n", r.status().as_u16(), r.status().canonical_reason().unwrap_or("OK"));
    for (k, v) in r.headers() {
        let keep = matches!(k.as_str(), "content-type" | "content-length" | "content-range" | "accept-ranges" | "cache-control" | "transfermode.dlna.org" | "contentfeatures.dlna.org") || k.as_str().starts_with("access-control-");
        if let (true, Ok(v)) = (keep, v.to_str()) { h.push_str(&format!("{k}: {v}\r\n")); }
    }
    h.push_str("Connection: close\r\n\r\n");
    out.write_all(h.as_bytes())?;
    if method != "HEAD" { std::io::copy(&mut r, &mut out)?; }
    Ok(())
}
