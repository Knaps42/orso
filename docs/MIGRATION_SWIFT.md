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
| 2 | Serveur local HTTP + WebSocket (page iPhone, MCP pour les agents, Siri) | à faire |
| 3 | Pilotage du Mac (accessibilité, clavier/souris, captures) ; curseur propre à Orso, clics envoyés à l'appli sans bouger la souris de l'utilisateur | écrit (branche `migr/mac`) : logique testée sur Linux, code macOS à compiler sur Mac — voir `docs/PILOTAGE_MAC_SWIFT.md` |
| 4 | Agent : session continue, autonomie, consignes, mémoire, confidentialité, accords, canal d'essai | à faire |
| 5 | Cerveaux : agents officiels (Claude Code, Codex, Gemini CLI), toutes les API (clés au trousseau), IA locales, Apple Foundation Models (Mac Apple Silicon + macOS 26), Siri sur iPhone | à faire |
| 6 | Terminal (accord pour supprimer, installer, sudo, publier) | à faire |
| 7 | Réseau Tailscale (Go en bibliothèque statique), vidéo vers l'iPhone | à faire |
| 8 | Bascule, suppression de Python | à faire |
| 9 | Démarrer avant la fin de la phrase (reconnaissance en direct) | après la bascule |
