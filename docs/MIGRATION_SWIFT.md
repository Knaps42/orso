# Migration du moteur d'Orso vers Swift (tout dans l'app)

Décision de l'utilisateur (21/12/2026) : plus de Python ni de module réseau séparé dans le Moniteur
d'activité. Tout le moteur passe dans l'app Orso (Swift). Branche : `feat/moteur-swift`.

**Aux autres agents :** ne plus faire évoluer le moteur Python (`app/*.py`) sauf correctif urgent ;
les nouveaux comportements se codent dans `moteur/` (Swift).

## Méthode
1. Le moteur Swift (`moteur/Sources/OrsoMoteur`) est construit à côté de l'ancien, dans la même app.
   L'Orso installé continue de fonctionner pendant la migration.
2. La logique sans AppKit compile aussi sur Linux (`cd moteur && swift test`) avec la même
   bibliothèque sherpa-onnx (API C, version 2.0.4 = celle des modèles) : tests sur vrais modèles et
   voix de synthèse, jamais de voix d'utilisateur (les sons de test ne sont pas suivis dans Git).
3. Essai sur le Mac de l'utilisateur par le canal d'essai, sans toucher à son écran.
4. Bascule quand le moteur Swift fait tout ce que faisait l'ancien ; Python et le module réseau
   séparé (Go compilé en bibliothèque dans l'app) disparaissent.

## Étapes
| # | Morceau | État |
|---|---|---|
| 1 | Voix : Silero, Parakeet, CAM++ via l'API C ; Attention (« Orso » une seule fois) ; phrases recollées ; 60 s ; empreinte apprise seule | fait, testé sur Linux et compilé sur Mac |
| 2 | Serveur local HTTP + WebSocket (page iPhone, MCP, Siri) | fait (`Serveur/`), compilé sur Mac ; `MoteurServeur` implémenté par Agent/ (en cours) |
| 3 | Pilotage du Mac ; curseur propre à Orso ; clics sans prendre la souris | fait (`Mac/`, `docs/PILOTAGE_MAC_SWIFT.md`) : clics, glisser et défilements par l'accessibilité ou envoyés à l'appli, vraie souris en dernier recours (3 s de calme, remise en place) ; SystemeMac, flux iPhone, micro |
| 4 | Agent : conversation continue, autonomie, consignes, mémoire, confidentialité, accords, canal d'essai | fait (`Agent/`, `docs/AGENT_SWIFT.md`), compilé sur Mac |
| 5 | Cerveaux : Claude Code, Codex, Gemini CLI, Antigravity, API (OpenAI-compatibles, Anthropic, Gemini), IA locales, Apple FoundationModels | fait (`Cerveaux/`, `docs/CERVEAUX_SWIFT.md`) ; Apple jamais compilé (SDK macOS 26) |
| 6 | Terminal (accord pour supprimer, installer, sudo, publier) | fait dans Agent/ |
| 7 | Réseau Tailscale (Go en bibliothèque liée), vidéo vers l'iPhone | réseau lié et compilé ; vidéo en cours |
| 8 | Bascule : le moteur Swift est le seul (plus de Python ni d'`orso-reseau` dans l'app ni lancés), repli propre si le moteur ne démarre pas | fait sur `migr/mac` (22/12), à vérifier par la CI macOS et la recette |
| 9 | Démarrer avant la fin de la phrase (reconnaissance en direct) | après la bascule |

## Étape 2 — serveur local (dossier `Serveur/`)
- Sans dépendance : HTTP/1.1 (keep-alive, Content-Length, chunked, 100-continue, limites 16 Kio d'en-têtes / 4 Mio de corps),
  WebSocket RFC 6455 (SHA-1 maison testé RFC 3174, trames 7/16/64 bits, fragments, ping/pong, battement 20 s, fermeture avec code,
  64 Kio par message texte ou binaire), routeur méthode + chemin (`{param}`, `*`, HEAD), JSON strict (`ValeurJSON`).
- Transports : `EcouteurPOSIX`/`FluxPOSIX` (Linux et macOS), `EcouteurNetwork`/`FluxNetwork` (`#if canImport(Network)`, 127.0.0.1
  + interface de bouclage). Entrée générique `ServeurOrso.servir(flux, locale: false)` pour le futur réseau Tailscale intégré :
  une connexion non locale est refusée par les routes réservées à ce Mac, quel que soit `Host`.
- Routes portées de `application()` : `/`, `/micro.js`, `/icone.png` (PNG dessiné sans PIL), `/ws`, `/siri`, `/session`, `/entendu`,
  `/micro_app`, `/raccourci`, `/raccourci/{code}/Orso.shortcut` (plist à l'identique, signé par `shortcuts sign`), `/mcp`,
  `/mac`, `/mac/etat`, `/mac/action`. Pages servies depuis le dossier de ressources (page.html, mac.html inchangées).
- Sécurité conservée : Origin = Host pour /ws, jeton ≥ 32 caractères en temps constant, 1 s puis fermeture 4401 « jeton »,
  Bearer pour Siri/raccourci (1 s d'attente si faux), Bearer secret + aucun Origin pour MCP, /session /entendu /micro_app /mac*
  depuis ce Mac seulement (+ pas d'en-tête Tailscale-User-Login pour /mac*). Journal : événements techniques seulement.
- Logique métier derrière le protocole `MoteurServeur` (Serveur/MoteurServeur.swift) ; MCP sur le protocole `Outils`.
- Images vers le téléphone : contrôle de flux de `video.py` porté (`FluxImages` : zone, niveaux réseau, confirmations, en-tête
  `>BI4H`) ; l'encodage (H.264 PyAV ou JPEG) est derrière le protocole `Filmeur`, **à écrire** (VideoToolbox / ImageIO sur Mac).
- Essai d'interopérabilité fait avec un vrai client aiohttp 3.14 et curl (WebSocket, 4401, images, MCP en flux).

## Voix d'Orso : Piper fr_FR UPMC (locuteur 0), à la place de la voix robotique
- `moteur/Sources/OrsoMoteur/Voix/` : `Phonemiseur.swift` (texte nettoyé → propositions → espeak-ng en programme séparé →
  IPA NFD, même convention que piper_tts 1.9.2, vérifiée mot à mot dans les tests), `SynthesePiper.swift` (sherpa-onnx 2.0.4,
  `SherpaOnnxGenerationConfig.phoneme_codepoints`, annulable), `VoixPiper.swift` (phrase par phrase, première phrase jouée
  dès qu'elle est prête, `taire` immédiat, reconnaissance de l'écho d'Orso), `VoixOrso.swift` (macOS : AVAudioEngine,
  repli sur `VoixMac` si le modèle ou espeak-ng manque ; `~/.pilote-mac/voix_moteur.txt` = « mac » force la voix du Mac).
- `Voyant` a deux nouvelles méthodes avec implémentation par défaut : `taire()` (stop, arrêt) et `interrompre(par:)`
  (l'utilisateur reprend la parole ; ignoré si c'est l'écho d'Orso).
- espeak-ng 1.52.0 : `scripts/espeak.sh` (sources officielles, sha256 vérifié, CMake sans audio, universel puis `lipo -thin`,
  données fr + en ≈ 0,9 Mo, licence GPL livrée à côté) ; `construire.sh` le pose dans `Contents/Resources/espeak` et le signe.
- Modèle (≈ 77 Mo, sha256 vérifié, identique à la release officielle `tts-models`) téléchargé au premier lancement dans
  `~/.pilote-mac/modeles/vits-piper-fr_FR-upmc-medium` ; la voix du Mac parle en attendant.
- Essais Linux : 3 phrases synthétisées par le code Swift, réécoutées par Parakeet (81 à 100 % des mots), timbre CAM++
  0,93 avec l'extrait UPMC choisi (0,19 Tom, 0,27 Siwis) ; premier son prêt en ≈ 0,2 s.
