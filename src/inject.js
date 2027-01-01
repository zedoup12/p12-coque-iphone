// Injecté dans le site P12Stream (sans le modifier) : « Lire » ouvre le lecteur natif de l'iPhone.
// Direct Twitch, vidéo YouTube en cours de préparation et AirPlay : lecteur du site, comme dans Safari.
(() => {
  if (window.__p12native) return;
  window.__p12native = true;
  const invoke = (cmd, args) => window.__TAURI_INTERNALS__.invoke(cmd, args);
  let web = null, last = null; // lecteur du site, et dernière vidéo ouverte

  function hook() {
    if (typeof window.openPlayer !== 'function' || window.openPlayer.__native) return false;
    web = window.openPlayer;
    const native = async function (f, meta = {}) {
      // « Regarder ensemble » : seul le lecteur du site sait suivre une séance sur iPhone
      if (meta.hlsUrl || meta.live || meta.sync) return web(f, meta);
      const p = (typeof state !== 'undefined' && state.profile) || {};
      let ptoken = null;
      try { ptoken = sessionStorage.getItem('p12ptok:' + p.id); } catch (e) {}
      try {
        // la musique s'arrête ici, mais pas celle envoyée sur une enceinte
        if (typeof mpHush === 'function') mpHush(); else if (typeof MP !== 'undefined' && MP.a) MP.a.pause();
        last = { f, meta };
        await invoke('native_play', { req: {
          fileId: f.id, name: f.name || '', category: f.category || null,
          title: meta.title || null, poster: meta.poster || null,
          start: typeof meta.start === 'number' ? meta.start : null,
          profileId: p.id || null, ptoken,
        } });
      } catch (e) {
        console.error('Lecteur natif indisponible, lecteur du site utilisé', e);
        return web(f, meta);
      }
    };
    native.__native = true;
    window.openPlayer = native; // app.js est un script classique : ses appels internes passent par ce global
    return true;
  }
  if (!hook()) {
    const t = setInterval(() => { if (hook()) clearInterval(t); }, 200);
    setTimeout(() => clearInterval(t), 30000);
  }

  // changer d'appareil (site, AP) : ferme le lecteur natif quand la vidéo continue ailleurs
  window.__p12stop = () => invoke('native_stop');

  // Bouton AirPlay du lecteur natif : la vidéo continue dans le lecteur du site, qui sait l'envoyer à la télé.
  window.__p12airplay = v => {
    if (!web || !v || !v.fileId) return;
    const same = last && last.f.id === v.fileId;
    const f = same ? last.f : { id: v.fileId, name: v.name || '' };
    web(f, { ...(same ? last.meta : { title: v.title || undefined }), start: v.time || 0 });
    if (typeof toast === 'function') toast('Touche le bouton AirPlay du lecteur pour choisir ta télé');
  };

  // Signature gratuite : 7 jours, renouvelée par le PC de la maison. Le renouvellement ne change pas le fichier de signature
  // gardé dans l'appli : la vraie date vient du serveur (à qui le PC la donne). À chaque ouverture et à chaque retour dans
  // l'appli, le compte à rebours repart de cette date (alertes 2 jours, 1 jour et 4 heures avant, même PC éteint).
  let fin = 0;
  async function compte() {
    let info = {};
    try { info = await invoke('app_info'); } catch (e) { return; }
    let r;
    try { r = await fetch('/api/iphones/fin?build=' + encodeURIComponent(info.build || ''), { headers: { 'x-p12-profile': (typeof state !== 'undefined' && state.profile && state.profile.id) || '' } }); } catch (e) { return; }
    if (!r.ok) return; // serveur muet : les alertes déjà prévues restent en place
    const d = await r.json().catch(() => null);
    if (!d) return;
    const e = d.expire || (info.expires ? Date.parse(info.expires) / 1000 : 0);
    if (e * 1000 < Date.now() || e === fin) return; // date passée alors que l'appli s'ouvre : elle est périmée, pas l'appli
    fin = e;
    invoke('remind', { expire: e }).catch(() => {});
    const h = Math.floor((e - Date.now() / 1000) / 3600);
    if (h <= 48) bandeau(h);
  }
  setTimeout(compte, 6000);
  document.addEventListener('visibilitychange', () => { if (!document.hidden) setTimeout(compte, 2000); });
  function bandeau(h) {
    const b = document.createElement('div');
    b.style.cssText = 'position:fixed;left:50%;transform:translateX(-50%);top:calc(env(safe-area-inset-top) + 10px);z-index:99999;max-width:88vw;display:flex;gap:10px;align-items:center;' +
      'background:rgba(20,22,30,.94);color:#fff;padding:10px 14px;border-radius:14px;font:600 14px -apple-system,system-ui;box-shadow:0 8px 30px rgba(0,0,0,.5)';
    const t = document.createElement('span');
    t.textContent = `L'appli s'arrête dans ${h > 36 ? '2 jours' : Math.max(0, h) + ' h'} : allume le PC de la maison et garde l'iPhone déverrouillé, sur le Wi-Fi.`;
    const x = document.createElement('button');
    x.textContent = '✕'; x.setAttribute('aria-label', 'Fermer');
    x.style.cssText = 'border:0;background:none;color:#9aa1ad;font-size:18px;padding:8px';
    x.onclick = () => b.remove();
    b.append(t, x);
    document.body.appendChild(b);
  }

  // Profil ouvert (et son jeton) : droits du relais vers les télés. Envoyé au changement, et toutes les 30 s.
  let sent = '', at = 0;
  setInterval(() => {
    const p = (typeof state !== 'undefined' && state.profile) || null;
    let ptoken = null;
    try { if (p) ptoken = sessionStorage.getItem('p12ptok:' + p.id); } catch (e) {}
    const key = (p ? p.id : '') + '|' + (ptoken || '');
    if (key === sent && Date.now() - at < 30000) return;
    sent = key; at = Date.now();
    invoke('discord_profile', { profileId: p ? p.id : null, ptoken }).catch(() => {});
  }, 3000);

  // le lecteur natif prévient le site quand il se ferme : rafraîchir « Reprendre » / « Vu »
  window.__p12onNativeClosed = () => { try { if (typeof router === 'function') router(); } catch (e) {} };
})();
