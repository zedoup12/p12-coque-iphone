#!/usr/bin/env python3
"""Adapte le projet Xcode généré par `tauri ios init` (gen/apple/project.yml) :
- ajoute le lecteur Swift (ios/P12Player) à l'app et la bibliothèque MPVKit (libmpv pour iOS) ;
- fusionne Info.ios.plist (120 Hz, son en arrière-plan, Photos…) ;
- désactive la signature : l'app est signée à l'installation (atvloadly).
Usage : patch_ios_project.py <version MPVKit>"""
import plistlib, sys, yaml

version = sys.argv[1].lstrip("v")
p = "gen/apple/project.yml"
proj = yaml.safe_load(open(p))

proj["packages"] = {"MPVKit": {"url": "https://github.com/mpvkit/MPVKit", "exactVersion": version}}
t = proj["targets"]["p12client_iOS"]
t["sources"].append({"path": "../../ios/P12Player"})
t["dependencies"].append({"package": "MPVKit", "product": "MPVKit"})
for sdk in ["AVFoundation.framework", "MediaPlayer.framework", "AudioToolbox.framework", "VideoToolbox.framework", "CoreMedia.framework"]:
    t["dependencies"].append({"sdk": sdk})

info = plistlib.load(open("Info.ios.plist", "rb"))
t["info"]["properties"].update(info)

s = t["settings"]["base"]
s.update({
    "CODE_SIGNING_ALLOWED": "NO",
    "CODE_SIGNING_REQUIRED": "NO",
    "CODE_SIGN_IDENTITY": "",
    "DEVELOPMENT_TEAM": "",
    "SWIFT_VERSION": "5.0",
    "ARCHS": ["arm64"],
    "VALID_ARCHS": "arm64",
    "TARGETED_DEVICE_FAMILY": "1,2",
})
yaml.safe_dump(proj, open(p, "w"), sort_keys=False, allow_unicode=True)
print(open(p).read())
