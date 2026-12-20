# ORSO — état du projet et passation entre IA

Note commune à toutes les IA qui travaillent sur ORSO (voir aussi `AGENTS.md` sur `feature/multi-brain-core`).
Factuelle et courte : ce qui est prouvé, ce qui ne l'est pas, la prochaine action.

## Dernière preuve d'usage réel à la voix (référence)

- **19/12/2026 ~09:40 UTC, Orso 0.13, Mac Intel de l'utilisateur (macOS 15.8.1)** : à la voix, Orso a ouvert Firefox → Netflix → profil, puis « lance une comédie » → recherche → lecture (« L'Aile ou la Cuisse »). Preuve : `consignes/resultats/v13.json` sur son Mac.
- Chaîne d'écoute de 0.13 : micro ouvert par le moteur Python (sounddevice) → détecteur Silero → empreinte vocale CAM++ → transcription Parakeet TDT v3 (sherpa-onnx), tout sur le Mac.

## Régression et cause

- 0.18 a remplacé cette chaîne par la dictée d'Apple (`SFSpeechRecognizer`) dans l'app Swift (`ORSO_ECOUTE=apple`), sans validation avec la vraie voix. Depuis, plus rien n'est entendu.
- Erreur de test de l'agent précédent (Claude) : lire une phrase par les haut-parleurs du Mac ne peut pas valider une écoute avec annulation d'écho (le son du Mac est retiré par conception).

## Correctif sur `fix/ecoute-0.13`

- L'app Swift garde le micro d'Apple avec annulation d'écho, mais par défaut envoie le son (16 kHz mono) au moteur par `ws://127.0.0.1:8765/micro_app`, qui le passe dans **la même chaîne que 0.13**.
- Dictée d'Apple : seulement si `~/.pilote-mac/ecoute_mode` contient `apple` (essai) ; l'autorisation « Reconnaissance vocale » n'est alors plus demandée par défaut.
- Essai par haut-parleurs : créer `~/.pilote-mac/essai_sans_echo` coupe l'annulation d'écho (diagnostic uniquement).
- Diagnostic : l'app écrit `~/.pilote-mac/ecoute.json` (mode, marche, envois, erreurs, dernier texte) ; `!etat` le renvoie dans `ecoute_app`.
- Modèles livrés dans l'app (`Contents/Resources/modeles`, variable `ORSO_MODELES`), vérifiés par SHA-256 au build ; la construction échoue si Parakeet ne transcrit pas l'échantillon français. Construction « légère » sans modèles (`workflow_dispatch`, `leger=true`) pour les essais sur le Mac de l'utilisateur, qui a déjà les modèles.

## 20/12 — retours de l'utilisateur sur 0.39 et correctifs (branche `fix/ecoute-0.13`)

- Cause du « micro bloqué » alors que tout était autorisé : l'`AVAudioConverter` rendait du silence absolu à partir des voies du traitement vocal d'Apple (Mac Intel). Corrigé : 1re voie prise directement, passe-bas 7,2 kHz (sinus cardinal fenêtré, 63 coefficients) puis 16 kHz ; repli sans traitement vocal si silence absolu 3 s. Vérifié sur son Mac : niveau micro non nul, `micro_bloque=false`.
- Retours 0.39 : bulle parfois trop petite pour le texte (bug voyant.py : texte de 504 px dans une bulle de 400 px), erreurs de transcription, lenteur, bulle impossible à déplacer, pas assez moderne.
- Correctifs : bulle redessinée par l'app (`mac/bulle.swift`, SwiftUI, verre dépoli, orbe animée par la voix, taille exacte du texte, déplaçable à la souris avec position gardée, double-clic = retour en haut). Le moteur lui envoie les mêmes messages qu'à voyant.py, en UDP local (`ORSO_VOYANT=app:8766`). voyant.py reste pour le mode sans app.
- Journal local `journal.log` : chaque ordre compris (texte) et le délai de la première réaction, pour mesurer erreurs de transcription et lenteur avec des chiffres.
- Lenteur : cause principale attendue = cerveau via Claude Code CLI (à mesurer avec le journal). Chantier suivant : brancher le routeur multi-cerveaux (`feature/multi-brain-core`) avec appels directs en flux et niveau rapide local.

## Non vérifié à ce jour

- Écoute de la vraie voix avec la chaîne ci-dessus depuis l'app Swift (à valider par l'utilisateur, puis banc vocal).
- Distinction voix / vidéo d'arrière-plan avec annulation d'écho.
- Accès iPhone par Tailscale (QR), raccourci Siri.

## Prochaine action

1. Valider l'écoute avec la vraie voix (« Orso, ouvre la calculette ») et lire `!etat`.
2. Seulement ensuite : fusionner sur `main`, construction complète, puis brancher les travaux multi-IA de `feature/multi-brain-core` sur les outils d'Orso.
