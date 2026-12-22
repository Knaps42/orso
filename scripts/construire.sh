#!/bin/bash
# Construit Orso.app et Orso-<puce>.dmg sur un Mac (ou un runner GitHub macOS).
# Usage : scripts/construire.sh <x86_64|arm64> <version> <macOS minimum>
set -euo pipefail
PUCE=$1; VERSION=$2; MINOS=$3
ICI=$(cd "$(dirname "$0")/.." && pwd); SORTIE="$ICI/sortie"; APP="$SORTIE/Orso.app"
rm -rf "$SORTIE"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
R="$APP/Contents/Resources"

echo "== Python autonome (python-build-standalone)"
[ "$PUCE" = arm64 ] && TRIPLE=aarch64-apple-darwin || TRIPLE=x86_64-apple-darwin
ID=$(gh api repos/astral-sh/python-build-standalone/releases/latest --jq .id)
URL=$(gh api --paginate "repos/astral-sh/python-build-standalone/releases/$ID/assets?per_page=100" \
      --jq '.[] | select(.name | test("^cpython-3\\.12\\.[0-9]+\\+[0-9]+-'"$TRIPLE"'-install_only\\.tar\\.gz$")) | .browser_download_url' | head -1)
[ -n "$URL" ] || { echo "Python 3.12 introuvable"; exit 1; }
echo "$URL"
curl -fsSL "$URL" | tar -xz -C "$R"          # donne $R/python
PY="$R/python/bin/python3"

echo "== Dépendances (roues binaires pour macOS $MINOS uniquement)"
SITE=$("$PY" -c 'import sysconfig; print(sysconfig.get_paths()["purelib"])')
"$PY" -m pip install -q --no-deps --only-binary=:all: --platform "macosx_${MINOS/./_}_$PUCE" \
      --python-version 3.12 --implementation cp --target "$SITE" -r "$ICI/app/requirements.txt"
rm -rf "$R/python/lib/python3.12/test" "$R/python/lib/python3.12/idlelib" "$R/python/lib/python3.12/tkinter" \
       "$R/python/lib/python3.12/turtledemo" "$R/python/lib/tcl"* "$R/python/lib/tk"* "$R/python/lib/itcl"* "$R/python/share"
"$PY" -c 'import aiohttp, numpy, AppKit, Quartz, sherpa_onnx, sounddevice, av, mss, segno, pynput, livekit.wakeword, onnxruntime; print("imports ok")'

echo "== Moteur Orso"
cp -R "$ICI/app" "$R/app"
"$PY" -W error::SyntaxWarning -m compileall -q "$R/app"
"$PY" -m compileall -q "$SITE" || true

if [ "${ORSO_LEGER:-}" = 1 ]; then echo "== Version d'essai légère : sans modèles (ceux du Mac servent)"; else
echo "== Reconnaissance vocale livrée dans l'app (rien à télécharger chez l'utilisateur)"
M="$R/modeles"; CACHE="${ORSO_CACHE_MODELES:-$HOME/orso-modeles}"; mkdir -p "$CACHE"
"$PY" - "$CACHE" "$ICI/app" <<'PYEOF'
import sys
sys.path.insert(0, sys.argv[2])
from oreille import installer, installes
installer(sys.argv[1])           # vérifie l'empreinte SHA-256 de chaque fichier
assert installes(sys.argv[1]), "modèles incomplets"
PYEOF
if command -v gh >/dev/null 2>&1 && gh release view wakeword-hey-orso >/dev/null 2>&1; then
  echo "== Mot d'activation personnalisé"
  gh release download wakeword-hey-orso --pattern hey_orso.onnx --pattern hey_orso.sha256 --pattern hey_orso.threshold --dir "$CACHE" --clobber
  (cd "$CACHE" && shasum -a 256 -c hey_orso.sha256)
else
  echo "== Modèle Hey Orso non encore entraîné : commandes sans mot d'appel disponibles"
fi
cp -R "$CACHE" "$M"
cp "$M"/sherpa-onnx-nemo-parakeet-*/test_wavs/fr.wav "$SORTIE/essai-fr.wav"
# la reconnaissance livrée doit vraiment comprendre le français (échantillon fourni avec le modèle)
"$PY" - "$M" "$ICI/app" <<'PYEOF'
import sys, glob, wave, numpy as np
sys.path.insert(0, sys.argv[2])
from oreille import Oreille
o = Oreille(sys.argv[1], "/tmp"); o.charger()
w = wave.open(glob.glob(sys.argv[1] + "/sherpa-onnx-nemo-parakeet-*/test_wavs/fr.wav")[0])
x = np.frombuffer(w.readframes(w.getnframes()), np.int16).astype(np.float32) / 32768
t = o.transcrire(x)
print("transcription :", t)
assert len(t.split()) >= 4, "reconnaissance vocale muette"
PYEOF
rm -rf "$M"/sherpa-onnx-nemo-parakeet-*/test_wavs "$M"/sherpa-onnx-nemo-parakeet-*/README.md "$M"/*.part "$M"/*.bz2
du -sh "$M"
fi

echo "== Réseau privé intégré (Tailscale tsnet)"
[ "$PUCE" = arm64 ] && GA=arm64 || GA=amd64
( cd "$ICI/reseau" && CGO_ENABLED=0 GOOS=darwin GOARCH=$GA go build -trimpath -ldflags "-s -w" -o "$R/orso-reseau" . )

echo "== Moteur Swift : bibliothèque vocale sherpa-onnx (API C, même version que les modèles)"
FW="$APP/Contents/Frameworks"; mkdir -p "$FW"
ROUE="$SORTIE/roue-sherpa"; rm -rf "$ROUE"; mkdir -p "$ROUE"
"$PY" -m pip download -q sherpa-onnx-core==2.0.4 --no-deps --only-binary=:all: --platform "macosx_${MINOS/./_}_$PUCE" \
      --python-version 3.12 -d "$ROUE"
( cd "$ROUE" && unzip -qo ./*.whl )
cp "$ROUE/sherpa_onnx/lib/libsherpa-onnx-c-api.dylib" "$ROUE/sherpa_onnx/lib/libonnxruntime.dylib" "$FW/"

echo "== Voix d'Orso (Piper UPMC) : espeak-ng 1.52.0, programme séparé pour les phonèmes (GPL v3, agrégation)"
# compilé depuis les sources officielles (empreinte vérifiée), universel puis réduit à $PUCE ; données fr + en.
# Le modèle de voix lui-même (≈ 77 Mo) est téléchargé par l'app au premier lancement.
bash "$ICI/scripts/espeak.sh" "$R/espeak" "$PUCE" "$MINOS"

echo "== Moteur Swift : réseau privé en bibliothèque liée"
RL="$SORTIE/reseau-lib"; mkdir -p "$RL"
( cd "$ICI/reseau" && CGO_ENABLED=1 GOOS=darwin GOARCH=$GA CC="clang -arch $PUCE -mmacosx-version-min=$MINOS" \
    go build -buildmode=c-archive -trimpath -ldflags "-s -w" -o "$RL/libreseau.a" . )
printf 'module CReseau {\n  header "%s/libreseau.h"\n  link "reseau"\n  export *\n}\n' "$RL" > "$RL/module.modulemap"

echo "== App de barre des menus (avec le moteur Swift)"
swiftc -O -target "$PUCE-apple-macos$MINOS" -module-name Orso -o "$APP/Contents/MacOS/Orso" \
  -I "$ICI/moteur/Sources/CSherpa" -I "$RL" -L "$FW" -L "$RL" -lsherpa-onnx-c-api \
  -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
  -Xlinker -framework -Xlinker CoreFoundation -Xlinker -framework -Xlinker Security -Xlinker -lresolv \
  "$ICI"/mac/*.swift "$ICI"/moteur/Sources/OrsoMoteur/*.swift "$ICI"/moteur/Sources/OrsoMoteur/*/*.swift
otool -L "$APP/Contents/MacOS/Orso" | grep -E "sherpa|onnx|@rpath"
mkdir -p "$R/web"; cp "$ICI/app/page.html" "$ICI/app/mac.html" "$R/web/" 2>/dev/null || true
rm -rf "$ROUE" "$RL"
sed -e "s/__VERSION__/$VERSION/g" -e "s/__MINOS__/$MINOS/g" "$ICI/mac/Info.plist" > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist"

echo "== Icône"
IS="$SORTIE/Orso.iconset"; mkdir -p "$IS"
for t in 16 32 128 256 512; do
  sips -z $t $t "$ICI/mac/icone.png" --out "$IS/icon_${t}x${t}.png" >/dev/null
  sips -z $((t*2)) $((t*2)) "$ICI/mac/icone.png" --out "$IS/icon_${t}x${t}@2x.png" >/dev/null
done
iconutil -c icns "$IS" -o "$R/Orso.icns"; rm -rf "$IS"
cp "$ICI/mac/barre.png" "$ICI/mac/barre@2x.png" "$R/"      # icône de la barre des menus (1x et Retina)

echo "== Test de démarrage du moteur"
PYTHONDONTWRITEBYTECODE=1 "$PY" "$R/app/pilote_mac.py" --help >/dev/null && echo "moteur ok"

# Signature : certificat maison s'il est fourni (même signature à chaque version, donc macOS garde les
# autorisations après une mise à jour), sinon signature ad hoc. Gratuit dans les deux cas.
ID="-"
if [ -n "${ORSO_CERT_P12:-}" ]; then
  echo "== Signature avec le certificat maison"
  K="$RUNNER_TEMP/orso.keychain-db"; MDPK=$(openssl rand -hex 12)
  echo "$ORSO_CERT_P12" | base64 --decode > "$RUNNER_TEMP/orso.p12"
  security create-keychain -p "$MDPK" "$K"
  security set-keychain-settings -lut 3600 "$K"
  security unlock-keychain -p "$MDPK" "$K"
  security import "$RUNNER_TEMP/orso.p12" -k "$K" -P "$ORSO_CERT_MDP" -T /usr/bin/codesign
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$MDPK" "$K" >/dev/null
  security list-keychains -d user -s "$K" $(security list-keychains -d user | tr -d '"')
  openssl pkcs12 -in "$RUNNER_TEMP/orso.p12" -passin pass:"$ORSO_CERT_MDP" -nokeys -legacy 2>/dev/null > "$RUNNER_TEMP/orso.pem" \
    || openssl pkcs12 -in "$RUNNER_TEMP/orso.p12" -passin pass:"$ORSO_CERT_MDP" -nokeys > "$RUNNER_TEMP/orso.pem"
  sudo security add-trusted-cert -d -r trustRoot -p codeSign -k /Library/Keychains/System.keychain "$RUNNER_TEMP/orso.pem"
  rm -f "$RUNNER_TEMP/orso.p12"
  ID="Orso (signature maison)"
else
  echo "== Signature ad hoc (tes amis feront « Ouvrir quand même » une fois)"
fi
find "$R" "$APP/Contents/Frameworks" -type f \( -name '*.so' -o -name '*.dylib' \) -exec codesign --force -s "$ID" {} \;
codesign --force -s "$ID" "$R/orso-reseau" "$R/python/bin/python3.12" "$R/espeak/espeak-ng"
codesign --force -s "$ID" --identifier app.orso.mac "$APP"
codesign -dr - "$APP" 2>&1 | tail -1
codesign --verify --deep --strict "$APP" && echo "signature ok"

echo "== DMG"
D="$SORTIE/dmg"; mkdir -p "$D"; cp -R "$APP" "$D/"; ln -s /Applications "$D/Applications"
NOM=$([ "$PUCE" = arm64 ] && echo "Apple-Silicon" || echo "Intel")
for essai in 1 2 3 4; do hdiutil create -quiet -volname "Orso" -srcfolder "$D" -ov -format ULMO "$SORTIE/Orso-$VERSION-$NOM.dmg" && break; sleep 10; done; [ -f "$SORTIE/Orso-$VERSION-$NOM.dmg" ]
rm -rf "$D"
# même app en archive tar (liens et droits gardés, sans attributs étendus) : pose sans fenêtre ni Finder
COPYFILE_DISABLE=1 tar -czf "$SORTIE/Orso-$VERSION-$NOM.app.tar.gz" -C "$(dirname "$APP")" "$(basename "$APP")"
ls -lh "$SORTIE"
