#!/bin/bash
# Construit Orso.app et Orso-<puce>.dmg sur un Mac (ou un runner GitHub macOS).
# Usage : scripts/construire.sh <x86_64|arm64> <version> <macOS minimum>
set -euo pipefail
PUCE=$1; VERSION=$2; MINOS=$3
ICI=$(cd "$(dirname "$0")/.." && pwd); SORTIE="$ICI/sortie"; APP="$SORTIE/Orso.app"
rm -rf "$SORTIE"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
R="$APP/Contents/Resources"

# Plus de Python ni de programme réseau séparé : le moteur est en Swift, compilé dans l'app (moteur/).
[ "$PUCE" = arm64 ] && GA=arm64 || GA=amd64

if [ "${ORSO_LEGER:-}" = 1 ]; then echo "== Version d'essai légère : sans modèles (ceux du Mac servent)"; else
echo "== Reconnaissance vocale livrée dans l'app (rien à télécharger chez l'utilisateur)"
M="$R/modeles"; CACHE="${ORSO_CACHE_MODELES:-$HOME/orso-modeles}"; mkdir -p "$CACHE"
# mêmes adresses et empreintes SHA-256 que moteur/Sources/OrsoMoteur/Lancement/ModelesVoix.swift
B=https://github.com/k2-fsa/sherpa-onnx/releases/download
PARAKEET=sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8
modele() {      # fichier, adresse, empreinte
  local f="$CACHE/$1"
  [ -f "$f" ] && echo "$3  $f" | shasum -a 256 -c --status && return 0
  curl -fsSL --retry 8 --retry-delay 10 --retry-all-errors -o "$f.part" "$B/$2"
  echo "$3  $f.part" | shasum -a 256 -c --status || { rm -f "$f.part"; echo "$1 : fichier différent de celui attendu"; exit 1; }
  mv "$f.part" "$f"
}
modele silero_vad.onnx asr-models/silero_vad.onnx 9e2449e1087496d8d4caba907f23e0bd3f78d91fa552479bb9c23ac09cbb1fd6
modele 3dspeaker_speech_campplus_sv_en_voxceleb_16k.onnx speaker-recongition-models/3dspeaker_speech_campplus_sv_en_voxceleb_16k.onnx \
  98daf9bcf1c8abf3db374fec4c27a5eda7c58705bb3f180d057b085a72a88bb5
if [ ! -f "$CACHE/$PARAKEET/tokens.txt" ]; then
  modele "$PARAKEET.tar.bz2" "asr-models/$PARAKEET.tar.bz2" a2bc508667e1016024d4a335627c1f3d866a0b9e70a2279fed299b18e756e3d1
  tar -xjf "$CACHE/$PARAKEET.tar.bz2" -C "$CACHE" && rm -f "$CACHE/$PARAKEET.tar.bz2"
fi
for f in silero_vad.onnx 3dspeaker_speech_campplus_sv_en_voxceleb_16k.onnx "$PARAKEET/tokens.txt"; do
  [ -s "$CACHE/$f" ] || { echo "modèles incomplets : $f"; exit 1; }
done
if command -v gh >/dev/null 2>&1 && gh release view wakeword-hey-orso >/dev/null 2>&1; then
  echo "== Mot d'activation personnalisé"
  gh release download wakeword-hey-orso --pattern hey_orso.onnx --pattern hey_orso.sha256 --pattern hey_orso.threshold --dir "$CACHE" --clobber
  (cd "$CACHE" && shasum -a 256 -c hey_orso.sha256)
else
  echo "== Modèle Hey Orso non encore entraîné : commandes sans mot d'appel disponibles"
fi
# seuls les modèles nommés vont dans l'app (le cache contient aussi l'archive des sources espeak-ng, etc.)
mkdir -p "$M"
cp "$CACHE/silero_vad.onnx" "$CACHE/3dspeaker_speech_campplus_sv_en_voxceleb_16k.onnx" "$M/"
cp -R "$CACHE/$PARAKEET" "$M/"
for f in hey_orso.onnx hey_orso.sha256 hey_orso.threshold; do
  if [ -f "$CACHE/$f" ]; then cp "$CACHE/$f" "$M/"; fi
done
cp "$M"/sherpa-onnx-nemo-parakeet-*/test_wavs/fr.wav "$SORTIE/essai-fr.wav" 2>/dev/null || true
# la reconnaissance livrée est vérifiée sur ce même échantillon par les tests du moteur (swift test, vrais modèles)
rm -rf "$M"/sherpa-onnx-nemo-parakeet-*/test_wavs "$M"/sherpa-onnx-nemo-parakeet-*/README.md "$M"/*.part "$M"/*.bz2
du -sh "$M"
fi

echo "== Moteur Swift : bibliothèque vocale sherpa-onnx (API C, même version que les modèles)"
FW="$APP/Contents/Frameworks"; mkdir -p "$FW"
ROUE="$SORTIE/roue-sherpa"; rm -rf "$ROUE"; mkdir -p "$ROUE"
# la roue officielle de PyPI, prise directement (sans Python) : celle de cette puce, sinon l'universelle
INDEX=$(curl -fsSL --retry 8 --retry-delay 10 --retry-all-errors https://pypi.org/simple/sherpa-onnx-core/)
LIEN=""
for motif in "macosx_[0-9_]*_${PUCE}\.whl" "macosx_[0-9_]*_universal2\.whl"; do
  LIEN=$(echo "$INDEX" | { grep -oE "href=\"[^\"]*sherpa_onnx_core-2\.0\.4-py3-none-$motif[^\"]*\"" || true; } | head -1 | sed -e 's/^href="//' -e 's/"$//')
  [ -n "$LIEN" ] && break
done
[ -n "$LIEN" ] || { echo "roue sherpa-onnx-core 2.0.4 introuvable pour $PUCE"; exit 1; }
case "$LIEN" in http*) ;; *) LIEN="https://pypi.org${LIEN}" ;; esac
NOMROUE=$(basename "${LIEN%%#*}")
curl -fsSL --retry 8 --retry-delay 10 --retry-all-errors -o "$ROUE/$NOMROUE" "${LIEN%%#*}"
ATTENDU="${LIEN##*#sha256=}"
[ "$ATTENDU" = "$LIEN" ] || echo "$ATTENDU  $ROUE/$NOMROUE" | shasum -a 256 -c --status || { echo "roue sherpa altérée"; exit 1; }
( cd "$ROUE" && unzip -qo "./$NOMROUE" )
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
mkdir -p "$R/web"; cp "$ICI/app/page.html" "$ICI/app/mac.html" "$R/web/"      # pages servies par le moteur (iPhone, réglages)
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

echo "== Contenu : moteur Swift seul (ni Python, ni moteur Python, ni programme réseau séparé)"
[ ! -e "$R/python" ] && [ ! -e "$R/app" ] && [ ! -e "$R/orso-reseau" ] || { echo "restes de l'ancien moteur dans l'app"; exit 1; }
! find "$APP" -name '*.py' -o -name 'python3*' | grep -q . || { echo "fichiers Python dans l'app"; exit 1; }
[ -s "$R/web/page.html" ] && [ -s "$R/web/mac.html" ] || { echo "pages web absentes"; exit 1; }
echo "contenu ok"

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
codesign --force -s "$ID" "$R/espeak/espeak-ng"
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
