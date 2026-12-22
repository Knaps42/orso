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
| 1 | Voix : Silero, Parakeet, CAM++ via l'API C ; Attention (« Orso » une seule fois, tout passe en conversation ; tâche en cours = conversation ouverte) ; phrases en suspens recollées ; phrases de 60 s ; empreinte apprise seule | fait, testé sur Linux |
| 3 | Pilotage du Mac (accessibilité, clavier/souris, captures) ; curseur propre à Orso, clics envoyés à l'appli sans bouger la souris de l'utilisateur | écrit (branche `migr/mac`) : logique testée sur Linux, code macOS à compiler sur Mac — voir `docs/PILOTAGE_MAC_SWIFT.md` |
| 2 | Serveur local HTTP + WebSocket (page iPhone, MCP pour les agents, Siri) | code + tests Linux faits (`moteur/Sources/OrsoMoteur/Serveur/`, branche `migr/serveur`) ; transport Network.framework à compiler et essayer sur Mac ; `MoteurServeur` à implémenter par Agent/ |
| 4 | Agent : session continue, autonomie, consignes, mémoire, confidentialité, accords, canal d'essai | fait, 52 tests Linux — voir `docs/AGENT_SWIFT.md` |
| 5 | Cerveaux : agents officiels (Claude Code, Codex, Gemini CLI), toutes les API (clés au trousseau), IA locales, Apple Foundation Models (Mac Apple Silicon + macOS 26), Siri sur iPhone | à faire |
| 6 | Terminal (accord pour supprimer, installer, sudo, publier) | fait dans Agent/ (outil `terminal`) |
| 7 | Réseau Tailscale (Go en bibliothèque statique), vidéo vers l'iPhone | réseau lié et compilé sur Mac ; encodage vidéo (Filmeur) à faire |
| 8 | Bascule, suppression de Python | à faire |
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
