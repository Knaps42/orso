#!/bin/bash
# Recette automatique avant toute publication : l'app se lance, son moteur répond, et quand elle se ferme
# (normalement ou tuée), aucun processus ne reste derrière. Ce qui demande un micro ou des autorisations se
# teste ensuite sur le vrai Mac, avec le banc vocal.
set -uo pipefail
ICI=$(cd "$(dirname "$0")/.." && pwd)
echc() { echo "ÉCHEC : $*"; exit 1; }
restes() { pgrep -fl "/Applications/Orso.app/" || true; }

rm -rf /Applications/Orso.app && cp -R "$ICI/sortie/Orso.app" /Applications/ || echc "copie dans Applications"
codesign --verify --deep --strict /Applications/Orso.app || echc "signature"

lancer() {
  open -a /Applications/Orso.app || echc "ouverture"
  for i in $(seq 1 60); do
    code=$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8765/mac || true)
    [ "$code" = "200" ] && { echo "moteur prêt en ${i} s"; return 0; }
    sleep 1
  done
  echo "--- orso.log"; tail -40 "$HOME/.pilote-mac/orso.log" 2>/dev/null
  echc "le moteur ne répond pas après 60 s"
}

echo "== 1. Lancement"
lancer
pgrep -f "Orso.app/Contents/Resources/python" >/dev/null || echc "moteur Python absent"
pgrep -x orso-reseau >/dev/null || echc "réseau privé absent"
pgrep -f "voyant.py" >/dev/null || echc "pastille absente"

echo "== 2. Fermeture normale"
osascript -e 'quit app id "app.orso.mac"' || true
sleep 6
[ -z "$(restes)" ] || { restes; echc "processus restés après Quitter"; }

echo "== 3. App tuée brutalement (plantage, Moniteur d'activité)"
lancer
kill -9 "$(pgrep -x Orso | head -1)" 2>/dev/null || echc "pas de processus Orso à tuer"
sleep 6
[ -z "$(restes)" ] || { restes; echc "processus orphelins après un arrêt brutal"; }

echo "== 4. Relance après un arrêt brutal (pas de conflit de port)"
lancer
osascript -e 'quit app id "app.orso.mac"' || true
sleep 6
[ -z "$(restes)" ] || { restes; echc "processus restés à la fin"; }

echo "== 5. Aucun reste de l'ancienne version"
[ ! -e "$HOME/Library/LaunchAgents/com.pilote-mac.gardien.plist" ] || echc "ancien lanceur présent"
echo "RECETTE OK"
