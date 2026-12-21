# ORSO — audit des flux de données (P0) et barrière appliquée (P1-P3)

Audit du 21/12/2026 sur la branche `fix/ecoute-0.13`, par Claude, d'après le code (pas la doc).
Spécification : `docs/CAHIER_DES_CHARGES_PRIVACY_FIRST.md`. Code de la politique : `app/confidentialite.py`.

## 1. Matrice des flux réels

| Flux | Source → destination réelle | Classe | Déclencheur | Avant cette tranche | Maintenant |
|---|---|---|---|---|---|
| Écoute (micro) | micro → app Swift → moteur local 127.0.0.1:8765 (`/micro_app`) | D3 | permanent | local, jamais stocké | inchangé ; **coupure réelle** du micro (menu « Couper le micro » ou « coupe le micro ») |
| VAD, transcription, empreinte vocale | Silero, Parakeet, CAM++ (sherpa-onnx) dans le moteur | D3 → D2 | chaque phrase | local | inchangé |
| Mot d'activation « Hey Orso » (ChatGPT) | ONNX local (`livekit.wakeword`) | D3 | permanent si le modèle existe | local ; modèle pas encore entraîné | inchangé |
| Entraînement du mot d'activation | runner GitHub → LiveKit (voix **de synthèse** seulement) | D0 | manuel | secrets visibles de tout le job | secrets limités aux 2 étapes, refus si un audio est suivi dans le dépôt, artifact gardé 7 j |
| Demande + texte de la fenêtre active + souvenirs | moteur → **Claude Code (CLI local) → Anthropic** | D1, D2 | chaque tâche IA | envoyé sans politique | **barrière** : Local strict = Claude Code n'est même pas lancé ; au cas par cas = accord par tâche |
| Captures d'écran (`voir`, `zoomer`, `regarder` pauvre, 1er message) | moteur → Claude Code → Anthropic | **D3** | quand le texte ne suffit pas | envoyées sans accord | accord distinct : par tâche (oui/non à la voix), ou permanent (« autorise les captures ») |
| Réponses de Claude, actions | Anthropic → moteur → bulle (UDP 127.0.0.1:8766) | D2 | chaque tâche | local | inchangé |
| Routeur multi-cerveaux (ChatGPT, prototype non branché) | moteur → Ollama local ou OpenAI / xAI | D1, D2 | aucun pour l'instant | repli **silencieux** vers une API distante | filtre avant routage ; sans politique fournie = Local strict ; repli distant seulement si le fournisseur est activé |
| Journal `~/.pilote-mac/journal.log` | disque local | D1 (+D2 avant) | toujours | transcriptions et réponses en clair | caviardage central (clés, jetons, cartes, IBAN, e-mails, chemins `/Users/…`), traces comprises ; contenu seulement en **diagnostic temporaire** (fichier `diagnostic` ou canal d'essai, expirés après 48 h) ; fichier en 0600 |
| iPhone (page, miroir, presse-papiers) | Mac → iPhone via Tailscale (WireGuard, appareils de l'utilisateur) | D2, D3 | ouverture de la page, bouton « presse » | non audité de bout en bout | inchangé : **P5 à faire** |
| Mise à jour automatique | GitHub Releases → Mac (téléchargement public) | D0 | 30 min | aucune donnée envoyée hormis la requête HTTP | inchangé |
| Modèles vocaux | GitHub (sherpa-onnx) → Mac, empreinte SHA-256 vérifiée | D0 | installation | idem | inchangé |
| Clés et identifiants | Claude Code gère son compte ; clé API éventuelle dans le trousseau | secret | — | variables `ANTHROPIC_*` retirées de l'environnement de Claude Code | testé : aucune clé dans la commande ni l'environnement |

## 2. Le chemin Claude Code (ce qui part chez Anthropic)

Claude Code s'exécute sur le Mac, mais **l'inférence a lieu chez Anthropic** : ce n'est pas du local.
Quand une tâche passe par l'IA, partent : la consigne de l'utilisateur, le texte de la fenêtre active (arbre
d'accessibilité), les souvenirs validés utiles, puis les résultats des outils (texte des fenêtres, et images
d'écran si autorisées). Claude Code est lancé avec `--tools ""` (pas de fichiers, pas de terminal, pas de web),
`--no-session-persistence`, télémétrie, rapports d'erreurs et trafic non essentiel désactivés.
La rétention et l'usage de ces données chez Anthropic dépendent du compte (abonnement grand public ou API) et
de ses réglages : à vérifier par l'utilisateur dans son compte, Orso ne peut pas le garantir.

## 3. Modes (P1, P3)

- **Local strict** (défaut d'une nouvelle installation) : commandes locales seulement (ouvrir une appli ou un
  site, son, réponses immédiates) ; Claude Code n'est pas lancé ; une demande qui exigerait l'IA reçoit
  une explication, sans repli.
- **Au cas par cas** : « Je peux envoyer ta demande et le texte de la fenêtre active à Claude (Anthropic) ? »
  avant chaque tâche ; l'accord meurt avec la tâche.
- **Claude autorisé** : texte (D1, D2) vers Anthropic sans redemander ; captures (D3) avec accord distinct.

Migration : une installation où l'utilisateur avait déjà validé l'étape « Claude » passe en « Claude autorisé »
**texte seulement**, annoncé une fois dans la bulle. Commandes vocales : « mode local strict », « demande-moi
avant d'utiliser Claude », « autorise Claude », « autorise / interdis les captures », « quel mode de
confidentialité ». Le canal d'essai et l'IA ne peuvent pas les changer. Menu : ligne « Confidentialité : … ».

## 4. Tests (bloquants)

`tests/test_confidentialite.py` (14 tests) et `tests/test_multi_cerveaux.py` : Local strict ne lance aucun
processus et n'écrit rien (faux instrumentés), pas de repli distant silencieux, D3 refusé sans accord distinct,
au cas par cas sans accord bloqué, délégation incapable d'élargir, secrets d'environnement absents, journal
et traces caviardés, expiration du diagnostic.

## 5. Restes connus

- P5 iPhone/Tailscale : révocation d'appareil, expiration, miroir sans archivage : non audité ici.
- Le menu montre le mode mais ne le change pas (la voix le fait) ; à ajouter dans la fenêtre de réglages.
- Le routeur multi-cerveaux n'est toujours pas branché au cycle agent (P4).
- Captures envoyées à Claude : le masquage des zones « privé » existant reste la seule minimisation de l'image.
