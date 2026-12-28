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

  // Bouton AirPlay du lecteur natif : la vidéo continue dans le lecteur du site, qui sait l'envoyer à la télé.
  window.__p12airplay = v => {
    if (!web || !v || !v.fileId) return;
    const same = last && last.f.id === v.fileId;
    const f = same ? last.f : { id: v.fileId, name: v.name || '' };
    web(f, { ...(same ? last.meta : { title: v.title || undefined }), start: v.time || 0 });
    if (typeof toast === 'function') toast('Touche le bouton AirPlay du lecteur pour choisir ta télé');
  };

  // Signature gratuite : 7 jours. atvloadly la renouvelle à la maison ; prévenu ici s'il n'a pas pu.
  setTimeout(async () => {
    let info = {};
    try { info = await invoke('app_info'); } catch (e) { return; }
    if (info.hoursLeft == null || info.hoursLeft > 20) return;
    const b = document.createElement('div');
    b.style.cssText = 'position:fixed;left:50%;transform:translateX(-50%);top:calc(env(safe-area-inset-top) + 10px);z-index:99999;max-width:88vw;display:flex;gap:10px;align-items:center;' +
      'background:rgba(20,22,30,.94);color:#fff;padding:10px 14px;border-radius:14px;font:600 14px -apple-system,system-ui;box-shadow:0 8px 30px rgba(0,0,0,.5)';
    const t = document.createElement('span');
    t.textContent = `L'appli expire dans ${Math.max(0, info.hoursLeft)} h : garde l'iPhone déverrouillé à la maison, PC allumé.`;
    const x = document.createElement('button');
    x.textContent = '✕'; x.setAttribute('aria-label', 'Fermer');
    x.style.cssText = 'border:0;background:none;color:#9aa1ad;font-size:18px;padding:8px';
    x.onclick = () => b.remove();
    b.append(t, x);
    document.body.appendChild(b);
  }, 2500);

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
