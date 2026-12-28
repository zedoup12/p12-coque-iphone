// Vidéos en direct : le fichier vient du PC serveur sans passer par le relais internet, qui limite le débit.
//
// Le relais reste le chemin de tout le reste, et le secours d'ici. Pour chaque ouverture :
//   1. laissez-passer demandé par le relais (GET /api/direct/<fichier>) : adresse, port, certificat du serveur, jeton de 5 min ;
//   2. connexion directe : seul CE certificat est accepté (aucune autorité d'internet), sous un nom qui n'existe nulle part ;
//   3. direct impossible, coupé, trop lent ou refusé : la suite est demandée au relais, au même octet. Le lecteur ne voit rien.
// Le lecteur (mpv) ne sait pas faire ça : il lit une adresse de cet appareil (127.0.0.1, chemin secret), servie par `address`.
// L'adresse du serveur vidéo ne doit apparaître dans aucun journal : les erreurs réseau ne sont jamais écrites telles quelles.
use crate::api::Session;
use anyhow::{anyhow, bail, Result};
use reqwest::{blocking::{Client, Response}, Method};
use std::collections::HashMap;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{IpAddr, Ipv4Addr, SocketAddr, TcpListener, TcpStream};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, LazyLock, Mutex, MutexGuard};
use std::time::{Duration, Instant};

/// Sans rien recevoir du direct pendant ce temps, on passe au relais (mpv a de l'avance)
const SILENCE: Duration = Duration::from_secs(8);
/// Direct plus lent que ça (octets/s) pendant `SLOW_FOR` d'attente réelle : le relais fait au moins aussi bien
const SLOW: f64 = 1_500_000.0;
const SLOW_FOR: Duration = Duration::from_secs(12);

struct Pass { http: Client, name: String, port: u16, token: String, until: Instant }
#[derive(Default)]
struct State { passes: HashMap<String, Arc<Pass>>, off: Option<Instant>, fails: u32 }
static STATE: LazyLock<Mutex<State>> = LazyLock::new(Default::default);
fn state() -> MutexGuard<'static, State> { STATE.lock().unwrap_or_else(|e| e.into_inner()) }

/// Direct à oublier un moment : 1 min, puis 2, 4… 30 min au plus s'il échoue à chaque fois
fn pause(why: &str) {
    let mut s = state();
    s.fails += 1;
    let min = (1u64 << (s.fails - 1).min(5)).min(30);
    s.off = Some(Instant::now() + Duration::from_secs(min * 60));
    s.passes.clear();
    log::info!("vidéo en direct : {why}, passage par le relais ({min} min)");
}

fn pass(s: &Session, id: &str) -> Option<Arc<Pass>> {
    // sans pass d'invité, on n'est pas passé par le relais : déjà en direct
    if !s.outside() { return None; }
    let key = format!("{}|{}|{id}", s.base, s.who.profile_id.as_deref().unwrap_or(""));
    {
        let mut st = state();
        if st.off.is_some_and(|t| t > Instant::now()) { return None; }
        st.passes.retain(|_, p| p.until > Instant::now());
        if let Some(p) = st.passes.get(&key) { return Some(p.clone()); }
    }
    let v = s.ticket(id).ok()?;
    // serveur d'avant le direct (404) ou direct arrêté : redemandé dans 10 min, sans compter d'échec
    let v: serde_json::Value = if v.status().is_success() { v.json().ok()? } else if v.status() == 404 { serde_json::Value::Null } else { return None };
    if v["on"].as_bool() != Some(true) { state().off = Some(Instant::now() + Duration::from_secs(600)); return None; }
    let made = make(s, &v);
    if made.is_none() { pause("laissez-passer illisible"); }
    let p = Arc::new(made?);
    state().passes.insert(key, p.clone());
    Some(p)
}
fn make(s: &Session, v: &serde_json::Value) -> Option<Pass> {
    let (name, port) = (v["name"].as_str()?.to_string(), u16::try_from(v["port"].as_u64()?).ok()?);
    let ip: Ipv4Addr = v["ip"].as_str()?.parse().ok()?;
    let ttl = v["ttl"].as_u64()?.clamp(60, 600) - 30;
    let http = Client::builder()
        .default_headers(s.headers()).user_agent(crate::api::AGENT)
        .tls_backend_preconfigured(pin::config(v["cert"].as_str()?)?)
        .resolve(&name, SocketAddr::from((ip, port)))
        .https_only(true).no_proxy().redirect(reqwest::redirect::Policy::none())
        .connect_timeout(Duration::from_secs(4)).timeout(SILENCE).pool_max_idle_per_host(2)
        .build().ok()?;
    Some(Pass { http, name, port, token: v["token"].as_str()?.to_string(), until: Instant::now() + Duration::from_secs(ttl) })
}

/// N'accepter que le certificat reçu avec le laissez-passer, sans passer par les règles d'Apple (qui refusent les longues durées). Le certificat présenté doit être exactement le nôtre,
/// et le serveur doit prouver qu'il en a la clé (signature vérifiée par rustls).
mod pin {
    #![allow(deprecated)]
    use base64::Engine as _;
    use rustls::{client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier}, crypto::{ring::default_provider, verify_tls12_signature, verify_tls13_signature, CryptoProvider}, pki_types::{CertificateDer, ServerName, UnixTime}, CertificateError, ClientConfig, DigitallySignedStruct, Error, SignatureScheme};
    use std::sync::Arc;

    #[derive(Debug)]
    struct Pin { cert: Vec<u8>, with: Arc<CryptoProvider> }
    impl ServerCertVerifier for Pin {
        fn verify_server_cert(&self, cert: &CertificateDer<'_>, _: &[CertificateDer<'_>], _: &ServerName<'_>, _: &[u8], _: UnixTime) -> Result<ServerCertVerified, Error> {
            if cert.as_ref() == self.cert.as_slice() { Ok(ServerCertVerified::assertion()) } else { Err(Error::InvalidCertificate(CertificateError::UnknownIssuer)) }
        }
        fn verify_tls12_signature(&self, m: &[u8], c: &CertificateDer<'_>, d: &DigitallySignedStruct) -> Result<HandshakeSignatureValid, Error> { verify_tls12_signature(m, c, d, &self.with.signature_verification_algorithms) }
        fn verify_tls13_signature(&self, m: &[u8], c: &CertificateDer<'_>, d: &DigitallySignedStruct) -> Result<HandshakeSignatureValid, Error> { verify_tls13_signature(m, c, d, &self.with.signature_verification_algorithms) }
        fn supported_verify_schemes(&self) -> Vec<SignatureScheme> { self.with.signature_verification_algorithms.supported_schemes() }
    }
    pub fn config(pem: &str) -> Option<ClientConfig> {
        let b64: String = pem.lines().map(str::trim).filter(|l| !l.starts_with("-----")).collect();
        let cert = base64::engine::general_purpose::STANDARD.decode(b64).ok().filter(|c| !c.is_empty())?;
        let with = Arc::new(default_provider());
        Some(ClientConfig::builder_with_provider(with.clone()).with_safe_default_protocol_versions().ok()?
            .dangerous().with_custom_certificate_verifier(Arc::new(Pin { cert, with })).with_no_client_auth())
    }
}

/// Un morceau de fichier vidéo, venu du direct ou du relais, qui change de chemin tout seul
struct Flow {
    s: Session,
    path: String,
    r: Response,
    direct: bool,
    status: u16,
    /// taille du fichier entier
    total: Option<u64>,
    /// prochain octet attendu, et fin (exclue) de ce qui a été demandé
    pos: u64,
    end: u64,
    kind: String,
    waited: Duration,
    got: u64,
}
impl Flow {
    fn ask(s: &Session, id: &str, range: Option<&str>, method: Method) -> Result<Self> {
        let path = format!("/api/stream/{id}");
        let first = pass(s, id).and_then(|p| direct(&p, &path, range, method.clone()));
        let (r, direct) = match first { Some(r) => (r, true), None => (s.stream(&path, range, method)?, false) };
        let mut f = Flow { s: s.clone(), path, direct, status: r.status().as_u16(), total: None, pos: 0, end: 0, kind: text(&r, "content-type"), waited: Duration::ZERO, got: 0, r };
        if let Some((a, b, t)) = part(&f.r) { (f.pos, f.end, f.total) = (a, b + 1, Some(t)); }
        else if f.status == 200 { f.total = size(&f.r); f.end = f.total.unwrap_or(0); }
        Ok(f)
    }
    /// Suite demandée au relais, au même octet. Err : lui non plus ne répond pas, ou la vidéo a changé entre-temps.
    fn change(&mut self, why: &str) -> Result<()> {
        pause(why);
        self.direct = false;
        let r = self.s.stream(&self.path, Some(&format!("bytes={}-{}", self.pos, self.end - 1)), Method::GET)?;
        if part(&r) != Some((self.pos, self.end - 1, self.total.unwrap_or(0))) { bail!("suite refusée par le relais ({})", r.status()); }
        self.r = r;
        Ok(())
    }
    fn head(&self) -> String {
        let mut h = format!("HTTP/1.1 {} P12\r\nAccept-Ranges: bytes\r\nConnection: close\r\n", self.status);
        if !self.kind.is_empty() { h.push_str(&format!("Content-Type: {}\r\n", self.kind)); }
        if let (206, Some(t)) = (self.status, self.total) { h.push_str(&format!("Content-Range: bytes {}-{}/{t}\r\n", self.pos, self.end - 1)); }
        h.push_str(&format!("Content-Length: {}\r\n\r\n", self.end - self.pos));
        h
    }
}
impl Read for Flow {
    fn read(&mut self, b: &mut [u8]) -> std::io::Result<usize> {
        if self.pos >= self.end || b.is_empty() { return Ok(0); }
        loop {
            let t = Instant::now();
            let n = self.r.read(b);
            self.waited += t.elapsed(); // seulement l'attente du réseau : un lecteur en pause ne compte pas
            match n {
                Ok(n) if n > 0 => {
                    let n = n.min((self.end - self.pos) as usize);
                    self.pos += n as u64;
                    self.got += n as u64;
                    if self.direct && self.waited > SLOW_FOR {
                        let slow = (self.got as f64) < SLOW * self.waited.as_secs_f64();
                        (self.waited, self.got) = (Duration::ZERO, 0);
                        if slow { if self.pos < self.end { let _ = self.change("trop lent"); } } else { state().fails = 0; }
                    }
                    return Ok(n);
                }
                // coupure, ou fin avant l'heure
                e if self.direct => self.change("coupé").map_err(|x| std::io::Error::other(e.err().map_or_else(|| x.to_string(), |_| "connexion coupée".into())))?,
                Ok(_) => return Err(std::io::ErrorKind::UnexpectedEof.into()),
                Err(e) => return Err(e),
            }
        }
    }
}
fn text(r: &Response, h: &str) -> String { r.headers().get(h).and_then(|v| v.to_str().ok()).unwrap_or("").to_string() }
fn size(r: &Response) -> Option<u64> { text(r, "content-length").parse().ok() }
/// « bytes 100-999/1000 » → (100, 999, 1000)
fn part(r: &Response) -> Option<(u64, u64, u64)> {
    let v = text(r, "content-range");
    let (a, t) = v.strip_prefix("bytes ")?.split_once('/')?;
    let (a, b) = a.split_once('-')?;
    Some((a.parse().ok()?, b.parse().ok()?, t.parse().ok()?))
}
/// None : à demander au relais. Une vraie réponse d'erreur (droit retiré, fichier absent) aussi : c'est lui qui a le dernier mot.
fn direct(p: &Pass, path: &str, range: Option<&str>, method: Method) -> Option<Response> {
    let mut q = p.http.request(method, format!("https://{}:{}{path}", p.name, p.port)).header("x-p12-direct", &p.token);
    if let Some(x) = range { q = q.header("range", x); }
    match q.send() {
        Ok(r) if matches!(r.status().as_u16(), 200 | 206) => Some(r),
        Ok(_) => None,
        Err(e) => { pause(if e.is_connect() { "connexion impossible" } else { "pas de réponse" }); None }
    }
}

// ---------------------------------------------------------------- pour le lecteur
/// Début d'adresse à donner à mpv (suivi de l'identifiant du fichier) : passage local si le direct est possible, None sinon.
/// Le même passage sert aussi aux épisodes suivants.
pub fn open(s: &Session, id: &str) -> Option<String> {
    pass(s, id)?;
    gate(s).ok()
}
/// Ouvert à cet appareil seulement, et à qui connaît le chemin secret (une page web ouverte ici ne le connaît pas).
/// Un passage par lecture : le précédent est refermé.
fn gate(s: &Session) -> Result<String> {
    static CURRENT: AtomicU64 = AtomicU64::new(0);
    let l = TcpListener::bind((Ipv4Addr::LOCALHOST, 0))?;
    let at = l.local_addr()?;
    let secret = crate::relay::new_id();
    let (s, key) = (s.clone(), secret.clone());
    let me = CURRENT.fetch_add(1, Ordering::SeqCst) + 1;
    l.set_nonblocking(true)?;
    let mut door = Some(l);
    std::thread::Builder::new().name("video-directe".into()).spawn(move || {
        while CURRENT.load(Ordering::SeqCst) == me {
            match door.as_ref().map(TcpListener::accept) {
                Some(Ok((c, _))) => {
                    let (s, key) = (s.clone(), key.clone());
                    std::thread::spawn(move || { if c.set_nonblocking(false).is_ok() { let _ = serve(c, &s, &key); } });
                }
                Some(Err(e)) if e.kind() == std::io::ErrorKind::WouldBlock => std::thread::sleep(Duration::from_millis(20)),
                // iOS ferme les passages d'une appli mise en veille : rouvert au même endroit au réveil
                _ => {
                    drop(door.take()); // d'abord refermé, sinon la place est prise
                    std::thread::sleep(Duration::from_millis(300));
                    door = TcpListener::bind(at).ok().filter(|l| l.set_nonblocking(true).is_ok());
                }
            }
        }
    })?;
    Ok(format!("http://{at}/{secret}"))
}
fn serve(c: TcpStream, s: &Session, key: &str) -> Result<()> {
    if !matches!(c.peer_addr()?.ip(), IpAddr::V4(i) if i.is_loopback()) { return Ok(()); }
    c.set_read_timeout(Some(Duration::from_secs(20)))?;
    let _ = c.set_nodelay(true);
    let mut head = vec![];
    for l in BufReader::new(c.try_clone()?.take(32 * 1024)).lines() { let l = l?; if l.is_empty() { break; } head.push(l); }
    let mut out = &c;
    let mut first = head.first().map(String::as_str).unwrap_or("").split(' ');
    let (method, path) = (first.next().unwrap_or("").to_string(), first.next().unwrap_or(""));
    let id = path.strip_prefix('/').and_then(|p| p.strip_prefix(key)).and_then(|p| p.strip_prefix('/')).filter(|i| !i.is_empty() && i.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_'));
    let (Some(id), "GET" | "HEAD") = (id, method.as_str()) else { return Ok(out.write_all(b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")?) };
    let range = head[1..].iter().filter_map(|l| l.split_once(':')).find(|(k, _)| k.eq_ignore_ascii_case("range")).map(|(_, v)| v.trim().to_string());
    // relais injoignable aussi : 502, et mpv réessaie comme avant (net_options)
    let mut f = match Flow::ask(s, id, range.as_deref(), method.parse().map_err(|_| anyhow!("méthode"))?) {
        Ok(f) => f,
        Err(_) => return Ok(out.write_all(b"HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")?),
    };
    if !matches!(f.status, 200 | 206) { return Ok(out.write_all(format!("HTTP/1.1 {} P12\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", f.status).as_bytes())?); }
    out.write_all(f.head().as_bytes())?;
    if method == "HEAD" { return Ok(()); }
    let mut b = vec![0u8; 256 * 1024];
    loop {
        let n = f.read(&mut b)?; // erreur : connexion fermée avant la fin, mpv redemande la suite
        if n == 0 { return Ok(()); }
        out.write_all(&b[..n])?; // lecteur en pause : attend ici aussi longtemps qu'il faut
    }
}
