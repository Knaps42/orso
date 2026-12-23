#!/bin/bash
# espeak-ng 1.52.0 pour la voix Piper d'Orso : programme séparé (GPL v3, simple agrégation, aucune
# liaison avec Orso) + données françaises et anglaises (mots anglais dans une phrase française).
# Usage : scripts/espeak.sh <dossier de sortie> [x86_64|arm64] [macOS minimum]
#   Sur macOS : compilé « universel » (x86_64 + arm64, la machine fait tourner sa propre moitié pour
#   compiler les dictionnaires), puis réduit à l'archi demandée avec lipo. Sur Linux : pour les essais.
# Résultat : <sortie>/espeak-ng et <sortie>/espeak-ng-data (≈ 0,9 Mo), vérifiés sur une phrase.
set -euo pipefail
SORTIE=$1; PUCE=${2:-}; MINOS=${3:-13.0}
VERSION=1.52.0
EMPREINTE=bb4338102ff3b49a81423da8a1a158b420124b055b60fa76cfb4b18677130a23
# Commit du tag 1.52.0 (git ls-remote https://github.com/espeak-ng/espeak-ng refs/tags/1.52.0).
# L'archive .tar.gz d'un tag est générée à la volée par GitHub : son empreinte n'est pas garantie
# stable. Si elle diffère, les sources sont reprises par git et c'est le commit du tag qui est vérifié.
COMMIT=4870adfa25b1a32b4361592f1be8a40337c58d6c
CACHE="${ORSO_CACHE_MODELES:-$HOME/orso-modeles}"; mkdir -p "$CACHE"
ARCHIVE="$CACHE/espeak-ng-$VERSION.tar.gz"
somme() { if command -v sha256sum >/dev/null; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi; }

TRAVAIL=$(mktemp -d); trap 'rm -rf "$TRAVAIL"' EXIT
SRC="$TRAVAIL/espeak-ng-$VERSION"
VERIFIE="archive sha256 $EMPREINTE"
if ! { [ -f "$ARCHIVE" ] && [ "$(somme "$ARCHIVE")" = "$EMPREINTE" ]; }; then
  rm -f "$ARCHIVE.part"
  curl -fsSL --retry 8 --retry-delay 10 --retry-all-errors -o "$ARCHIVE.part" "https://github.com/espeak-ng/espeak-ng/archive/refs/tags/$VERSION.tar.gz" || true
  if [ -f "$ARCHIVE.part" ] && [ "$(somme "$ARCHIVE.part")" = "$EMPREINTE" ]; then
    mv "$ARCHIVE.part" "$ARCHIVE"
  else
    rm -f "$ARCHIVE.part"
    echo "espeak-ng : archive de tag différente de l'empreinte notée (GitHub la régénère) ; vérification par git du commit du tag"
    git clone -q --depth 1 --branch "$VERSION" https://github.com/espeak-ng/espeak-ng.git "$SRC"
    OBTENU=$(git -C "$SRC" rev-parse HEAD)
    [ "$OBTENU" = "$COMMIT" ] || { echo "espeak-ng : le tag $VERSION pointe sur $OBTENU au lieu de $COMMIT"; exit 1; }
    rm -rf "$SRC/.git"
    VERIFIE="commit $COMMIT"
  fi
fi
[ -d "$SRC" ] || tar -xzf "$ARCHIVE" -C "$TRAVAIL"
SRC="$TRAVAIL/espeak-ng-$VERSION"
OPTIONS=(-DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DUSE_MBROLA=OFF -DUSE_LIBSONIC=OFF -DUSE_LIBPCAUDIO=OFF
         -DUSE_KLATT=OFF -DUSE_SPEECHPLAYER=OFF -DUSE_ASYNC=OFF -DESPEAK_BUILD_MANPAGES=OFF)
if [ "$(uname)" = Darwin ]; then
  OPTIONS+=(-DCMAKE_OSX_ARCHITECTURES="x86_64;arm64" -DCMAKE_OSX_DEPLOYMENT_TARGET="$MINOS")
fi
cmake -S "$SRC" -B "$SRC/build" "${OPTIONS[@]}" >/dev/null
cmake --build "$SRC/build" -j"$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)" >/dev/null

B="$SRC/build"; D="$SORTIE/espeak-ng-data"
rm -rf "$SORTIE"; mkdir -p "$D/lang/roa" "$D/lang/gmw"
cp "$B/src/espeak-ng" "$SORTIE/espeak-ng"
if [ "$(uname)" = Darwin ] && [ -n "$PUCE" ]; then
  lipo "$SORTIE/espeak-ng" -thin "$PUCE" -output "$SORTIE/espeak-ng.mince" && mv "$SORTIE/espeak-ng.mince" "$SORTIE/espeak-ng"
  lipo -info "$SORTIE/espeak-ng"
fi
strip "$SORTIE/espeak-ng" 2>/dev/null || true
for f in phontab phonindex phondata intonations fr_dict en_dict; do cp "$B/espeak-ng-data/$f" "$D/"; done
cp "$B/espeak-ng-data/lang/roa/fr" "$D/lang/roa/"; cp "$B/espeak-ng-data/lang/gmw/en" "$D/lang/gmw/"
cp "$SRC/COPYING" "$SORTIE/COPYING"          # licence GPL v3 livrée avec le programme
printf 'espeak-ng %s, https://github.com/espeak-ng/espeak-ng (sources : tag %s, %s)\n' "$VERSION" "$VERSION" "$VERIFIE" > "$SORTIE/SOURCE"

# vérification : même transcription que Piper sur une phrase (si cette machine peut lancer cette archi)
if OBTENU=$(printf 'Bonjour\n' | "$SORTIE/espeak-ng" --path="$SORTIE" -q -b 1 --ipa -v fr --stdin 2>/dev/null); then
  OBTENU=$(printf '%s' "$OBTENU" | tr -d '[:space:]')
  [ "$OBTENU" = "bɔ̃ʒˈuʁ" ] || { echo "espeak-ng : phonèmes inattendus ($OBTENU)"; exit 1; }
  echo "espeak-ng ok : Bonjour → $OBTENU"
else
  echo "espeak-ng : archi $PUCE non exécutable sur cette machine, vérification faite au premier lancement"
fi
du -sh "$SORTIE"
