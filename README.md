# P12Stream pour iPhone

Application iPhone : elle affiche un site privé et lit ses vidéos avec un lecteur natif (libmpv). Sans compte sur ce site, elle ne sert à rien. Aucun mot de passe, aucune clé et aucune donnée ici.

- `src/` : l'application (Tauri 2), la lecture directe avec repli automatique, le passage vers les télés du réseau
- `ios/P12Player/` : le lecteur vidéo (Swift, Metal)
- `ios-bridge/` : le pont entre les deux

Le fichier `P12Stream-ios.ipa` publié dans Releases n'est pas signé. La compilation se lance à la main (Actions, « Appli iPhone »).

Merci à [Tauri](https://tauri.app), [mpv](https://mpv.io), [FFmpeg](https://ffmpeg.org) et [MPVKit](https://github.com/mpvkit/MPVKit), sous leurs licences respectives.
