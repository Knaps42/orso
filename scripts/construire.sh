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
"$PY" -c 'import aiohttp, numpy, AppKit, Quartz, sherpa_onnx, sounddevice, av, mss, segno, pynput; print("imports ok")'

echo "== Moteur Orso"
cp -R "$ICI/app" "$R/app"
"$PY" -W error::SyntaxWarning -m compileall -q "$R/app"
"$PY" -m compileall -q "$SITE" || true

echo "== Réseau privé intégré (Tailscale tsnet)"
[ "$PUCE" = arm64 ] && GA=arm64 || GA=amd64
( cd "$ICI/reseau" && CGO_ENABLED=0 GOOS=darwin GOARCH=$GA go build -trimpath -ldflags "-s -w" -o "$R/orso-reseau" . )

echo "== App de barre des menus"
swiftc -O -target "$PUCE-apple-macos$MINOS" -o "$APP/Contents/MacOS/Orso" "$ICI/mac/main.swift" "$ICI/mac/bienvenue.swift"
sed -e "s/__VERSION__/$VERSION/g" -e "s/__MINOS__/$MINOS/g" "$ICI/mac/Info.plist" > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist"

echo "== Icône"
IS="$SORTIE/Orso.iconset"; mkdir -p "$IS"
for t in 16 32 128 256 512; do
  sips -z $t $t "$ICI/mac/icone.png" --out "$IS/icon_${t}x${t}.png" >/dev/null
  sips -z $((t*2)) $((t*2)) "$ICI/mac/icone.png" --out "$IS/icon_${t}x${t}@2x.png" >/dev/null
done
iconutil -c icns "$IS" -o "$R/Orso.icns"; rm -rf "$IS"

echo "== Test de démarrage du moteur"
PYTHONDONTWRITEBYTECODE=1 "$PY" "$R/app/pilote_mac.py" --help >/dev/null && echo "moteur ok"

echo "== Signature ad hoc (gratuite : tes amis feront « Ouvrir quand même » une fois)"
find "$R" -type f \( -name '*.so' -o -name '*.dylib' \) -exec codesign --force -s - {} \;
codesign --force -s - "$R/orso-reseau" "$R/python/bin/python3.12"
codesign --force -s - --identifier app.orso.mac "$APP"
codesign --verify --deep --strict "$APP" && echo "signature ok"

echo "== DMG"
D="$SORTIE/dmg"; mkdir -p "$D"; cp -R "$APP" "$D/"; ln -s /Applications "$D/Applications"
NOM=$([ "$PUCE" = arm64 ] && echo "Apple-Silicon" || echo "Intel")
hdiutil create -quiet -volname "Orso" -srcfolder "$D" -ov -format UDZO "$SORTIE/Orso-$VERSION-$NOM.dmg"
rm -rf "$D"; ls -lh "$SORTIE"
