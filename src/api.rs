// Appels au serveur P12Stream, avec les mêmes en-têtes que le site (accès, profil, code du profil)
use reqwest::blocking::{Client, Response};
use reqwest::header::{HeaderMap, HeaderValue, COOKIE};
use serde_json::Value;
use std::time::Duration;

pub const AGENT: &str = "P12Stream-Client/0.2 (iPhone)";

/// Droits du profil ouvert sur le site
#[derive(Clone, Default, PartialEq)]
pub struct Who {
    pub cookie: Option<String>,
    pub profile_id: Option<String>,
    pub ptoken: Option<String>,
}

#[derive(Clone)]
pub struct Session {
    pub base: String,
    pub who: Who,
    head: HeaderMap,
    http: Client,
}

impl Session {
    pub fn new(base: &str, who: Who) -> Option<Self> {
        let mut h = HeaderMap::new();
        let mut put = |k: &'static str, v: &str| { if let Ok(v) = HeaderValue::from_str(v) { h.insert(k, v); } };
        if let Some(c) = &who.cookie { put(COOKIE.as_str(), &format!("p12auth={c}")); }
        if let Some(p) = &who.profile_id { put("x-p12-profile", p); }
        if let Some(t) = &who.ptoken { put("x-p12-ptoken", t); }
        let http = Client::builder().default_headers(h.clone()).user_agent(AGENT).build().ok()?;
        Some(Self { base: base.trim_end_matches('/').to_string(), who, head: h, http })
    }
    pub fn url(&self, path: &str) -> String { format!("{}{}", self.base, path) }
    /// Passé par la porte internet (relais), avec un appareil accepté
    pub fn outside(&self) -> bool { self.who.cookie.as_deref().is_some_and(|c| c.contains("p12door=")) && self.who.profile_id.is_some() }
    pub fn headers(&self) -> HeaderMap { self.head.clone() }
    /// Fichier vidéo par le relais, à partir d'un octet (`range` : valeur de l'en-tête, « bytes=100- »)
    pub fn stream(&self, path: &str, range: Option<&str>, method: reqwest::Method) -> reqwest::Result<Response> {
        // pas de durée maximale : un film se lit sur plusieurs heures
        let mut r = self.http.request(method, self.url(path)).timeout(Duration::from_secs(24 * 3600));
        if let Some(x) = range { r = r.header("range", x); }
        r.send()
    }
    /// Laissez-passer du lien direct : 4 s au plus, l'ouverture du lecteur l'attend
    pub fn ticket(&self, id: &str) -> reqwest::Result<Response> {
        self.http.get(self.url(&format!("/api/direct/{id}"))).timeout(Duration::from_secs(4)).send()
    }
    /// Envoi au serveur ; erreur = code HTTP, 0 s'il ne répond pas
    pub fn post(&self, path: &str, body: &Value, max: Duration) -> Result<Value, u16> {
        // Origin identique à l'hôte : exigé par le serveur pour les envois
        let r = self.http.post(self.url(path)).header("origin", self.base.clone()).timeout(max).json(body).send().map_err(|_| 0u16)?;
        let code = r.status().as_u16();
        if code < 400 { Ok(r.json().unwrap_or(Value::Null)) } else { Err(code) }
    }
}
