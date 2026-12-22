#!/bin/bash
# Recette automatique avant toute publication : l'app se lance, son moteur Swift (dans l'app, le seul moteur)
# répond, aucun Python ni programme réseau séparé ne tourne, et quand l'app se ferme (normalement ou tuée),
# aucun processus ne reste derrière. Ce qui demande un micro ou des autorisations se teste ensuite sur le
# vrai Mac, avec le banc vocal.
set -uo pipefail
ICI=$(cd "$(dirname "$0")/.." && pwd)
echc() { echo "ÉCHEC : $*"; echo "--- orso.log"; tail -20 "$HOME/.pilote-mac/orso.log" 2>/dev/null; exit 1; }
restes() { pgrep -fl "/Applications/Orso.app/" || true; }

rm -rf /Applications/Orso.app && cp -R "$ICI/sortie/Orso.app" /Applications/ || echc "copie dans Applications"
codesign --verify --deep --strict /Applications/Orso.app || echc "signature"
rm -f "$HOME/.pilote-mac/moteur_swift"        # ancien interrupteur de la migration : plus lu

lancer() {
  open -a /Applications/Orso.app || echc "ouverture"
  for i in $(seq 1 60); do
    code=$(curl -s --max-time 5 -o /dev/null -w '%{http_code}' http://127.0.0.1:8765/mac || true)
    [ "$code" = "200" ] && { echo "moteur prêt en ${i} s"; return 0; }
    sleep 1
  done
  tail -15 "$HOME/.pilote-mac/journal.log" 2>/dev/null | cut -c1-200
  echc "le moteur ne répond pas après 60 s"
}

# Aucun Python, aucun ancien moteur, aucun programme réseau séparé : ni lancé par Orso, ni resté d'avant.
sans_python() {
  pgrep -fl "pilote_mac.py|Orso.app/Contents/Resources/python" && echc "un moteur Python tourne"
  pgrep -x orso-reseau >/dev/null && echc "programme réseau séparé lancé"
  for p in $(pgrep -x Orso); do
    enfants=$(pgrep -lP "$p" || true)
    echo "$enfants" | grep -qi python && echc "Orso a lancé Python : $enfants"
  done
  [ ! -e /Applications/Orso.app/Contents/Resources/python ] && [ ! -e /Applications/Orso.app/Contents/Resources/app ] \
    || echc "Python ou l'ancien moteur est encore dans l'app"
  return 0
}

echo "== 1. Lancement"
lancer
sans_python
J=$(cat "$HOME/.pilote-mac/jeton")
E=$(curl -s --max-time 5 -H "Authorization: Bearer $J" http://127.0.0.1:8765/mac/etat)
echo "$E" | grep -q '"claude_installe"' || echc "/mac/etat : $E"
P=$(curl -s --max-time 5 http://127.0.0.1:8765/)
echo "$P" | grep -q "avc1.42E032" || echc "la page iPhone n'est pas servie"
[ "$(curl -s --max-time 5 -o /dev/null -w '%{http_code}' -H 'Origin: http://autre.exemple' -H 'Connection: Upgrade' -H 'Upgrade: websocket' \
     -H 'Sec-WebSocket-Version: 13' -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' http://127.0.0.1:8765/ws)" = 403 ] \
  || echc "/ws accepte un autre site"
echo "moteur Swift : /mac/etat, page iPhone et /ws ok"

if [ "${ORSO_LEGER:-}" != 1 ]; then
echo "== 1b. Reconnaissance vocale livrée"
ok=""; for i in $(seq 1 30); do
  curl -s --max-time 5 -H "Authorization: Bearer $J" http://127.0.0.1:8765/mac/etat | grep -q '"voix": *true' && { ok=1; echo "reconnaissance prête en ${i} s"; break; }
  sleep 1
done
[ -n "$ok" ] || echc "reconnaissance vocale absente"
fi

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
sans_python
osascript -e 'quit app id "app.orso.mac"' || true
sleep 6
[ -z "$(restes)" ] || { restes; echc "processus restés à la fin"; }
pgrep -fl "pilote_mac.py" && echc "un moteur Python tourne encore"

echo "== 5. Aucun reste de l'ancienne version"
[ ! -e "$HOME/Library/LaunchAgents/com.pilote-mac.gardien.plist" ] || echc "ancien lanceur présent"
echo "RECETTE OK"
