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
    code=$(curl -s --max-time 5 -o /dev/null -w '%{http_code}' http://127.0.0.1:8765/mac || true)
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
lsof -nP -iUDP:8766 2>/dev/null | grep -q Orso || echc "bulle absente (l app n écoute pas le port 8766)"

if [ "${ORSO_LEGER:-}" != 1 ]; then
echo "== 1b. Reconnaissance vocale livrée et micro de l'app accepté"
J=$(cat "$HOME/.pilote-mac/jeton")
ok=""; for i in $(seq 1 30); do
  curl -s --max-time 5 -H "Authorization: Bearer $J" http://127.0.0.1:8765/mac/etat | grep -q '"voix": *true' && { ok=1; echo "reconnaissance prête en ${i} s"; break; }
  sleep 1
done
[ -n "$ok" ] || echc "reconnaissance vocale absente"
PYA=/Applications/Orso.app/Contents/Resources/python/bin/python3
"$PYA" - "$J" "$ICI/sortie/essai-fr.wav" <<'PYEOF' || echc "le moteur refuse le son de l'app"
import asyncio, sys, wave, aiohttp
async def go():
    w = wave.open(sys.argv[2]); d = w.readframes(w.getnframes())
    async with aiohttp.ClientSession() as s:
        async with s.ws_connect("ws://127.0.0.1:8765/micro_app", headers={"Authorization": "Bearer " + sys.argv[1]}) as ws:
            for i in range(0, len(d), 3200):
                await ws.send_bytes(d[i:i + 3200]); await asyncio.sleep(.1)
            await asyncio.sleep(3)
asyncio.run(go())
PYEOF
sleep 2
grep -q "son de l'app" "$HOME/.pilote-mac/journal.log" || { tail -20 "$HOME/.pilote-mac/journal.log"; echc "le moteur n'a pas ouvert le micro de l'app"; }
grep -B2 -A12 "Traceback" "$HOME/.pilote-mac/journal.log" | tail -40 || true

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
osascript -e 'quit app id "app.orso.mac"' || true
sleep 6
[ -z "$(restes)" ] || { restes; echc "processus restés à la fin"; }

echo "== 4b. Version posée sur le disque pendant que l'ancienne tourne : le moteur demande la relance (code 76)"
ORSO_APP=1 ORSO_VERSION_APP=0.0-ancienne /Applications/Orso.app/Contents/Resources/python/bin/python3 \
  /Applications/Orso.app/Contents/Resources/app/pilote_mac.py --discret >/dev/null 2>&1; c=$?
[ "$c" = 76 ] || echc "le moteur n'a pas demandé la relance (code $c au lieu de 76)"

echo "== 6. Nouveau moteur Swift (tout dans l'app) — informatif pendant la migration, ne bloque pas la publication"
swift_ko() { echo "MOTEUR SWIFT : ÉCHEC ($*)"; grep -a "moteur Swift" "$HOME/.pilote-mac/orso.log" 2>/dev/null | tail -5; tail -15 "$HOME/.pilote-mac/journal.log" 2>/dev/null | cut -c1-200; }
touch "$HOME/.pilote-mac/moteur_swift"
open -a /Applications/Orso.app
pret=""; for i in $(seq 1 60); do
  [ "$(curl -s --max-time 5 -o /dev/null -w '%{http_code}' http://127.0.0.1:8765/mac || true)" = 200 ] && { pret=1; echo "moteur Swift prêt en ${i} s"; break; }
  sleep 1
done
if [ -z "$pret" ]; then swift_ko "ne répond pas après 60 s"; else
  pgrep -f "Orso.app/Contents/Resources/python" >/dev/null && swift_ko "Python tourne encore"
  pgrep -x orso-reseau >/dev/null && swift_ko "programme réseau séparé encore lancé"
  J=$(cat "$HOME/.pilote-mac/jeton")
  E=$(curl -s --max-time 5 -H "Authorization: Bearer $J" http://127.0.0.1:8765/mac/etat)
  echo "$E" | grep -q '"claude_installe"' && echo "moteur Swift : /mac/etat ok" || swift_ko "/mac/etat : $E"
  echo "processus d'Orso :"; pgrep -fl "/Applications/Orso.app/" || true
fi
osascript -e 'quit app id "app.orso.mac"' || true
sleep 6
[ -z "$(restes)" ] || { restes; swift_ko "processus restés après Quitter"; pkill -9 -f "/Applications/Orso.app/" || true; }
rm -f "$HOME/.pilote-mac/moteur_swift"

echo "== 5. Aucun reste de l'ancienne version"
[ ! -e "$HOME/Library/LaunchAgents/com.pilote-mac.gardien.plist" ] || echc "ancien lanceur présent"
echo "RECETTE OK"
