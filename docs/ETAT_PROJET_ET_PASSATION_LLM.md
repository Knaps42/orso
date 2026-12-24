# ORSO — état global du projet et passation entre LLM

> Mémoire de travail commune à tous les assistants IA. À lire avant toute intervention et à mettre à jour après chaque tranche de travail. Cette note distingue les faits vérifiés, les prototypes, les objectifs et les points inconnus.

## 1. Mission du projet

Construire ORSO comme assistant personnel capable de comprendre les demandes vocales, observer et piloter le Mac avec autorisation, collaborer avec plusieurs moteurs IA et rester utilisable depuis l'iPhone, y compris à distance.

Objectifs transversaux :
- expérience vocale fluide, faible latence, interruption naturelle ;
- pilotage macOS par des actions contrôlées et vérifiables ;
- vision de l'écran et retour visuel de ce qu'ORSO fait ;
- architecture multi-LLM et multi-agents, indépendante d'un fournisseur ;
- partage de contexte structuré entre les modèles pour qu'ils puissent se relayer et se contrôler mutuellement ;
- utilisation des ressources locales du Mac et de l'iPhone lorsque disponibles ;
- coûts explicites, API payantes désactivées par défaut et priorité aux solutions locales/gratuites ;
- continuité entre Mac Intel, Mac Apple silicon et iPhone ;
- accès distant sécurisé depuis l'iPhone.

## 2. Règle fondamentale : mémoire commune et coopération

Les conversations des différents LLM ne sont pas automatiquement partagées. Le dépôt GitHub est la source commune de vérité pour le contexte durable.

Chaque agent doit :
1. lire `AGENTS.md` et cette note ;
2. consulter les notes spécialisées utiles et l'historique Git ;
3. vérifier l'état réel du code avant d'affirmer quoi que ce soit ;
4. consigner les décisions et résultats de sa tâche ;
5. mettre à jour cette note et les documents spécialisés dans le même commit que ses changements.

Les LLM doivent pouvoir reprendre le travail d'un autre sans avoir besoin de son historique de conversation. Ils peuvent se répartir les tâches : un agent analyse l'architecture, un autre implémente, un autre révise le code ou les tests. Une tâche n'est considérée comme revue que si le résultat de la revue est consigné.

Partager uniquement des éléments structurés : objectif, contraintes, faits vérifiés, décisions, fichiers, résultats d'outils, tests et prochaines étapes. Ne jamais chercher à partager la chaîne de pensée privée d'un modèle.

## 3. Architecture cible

### A. Interface et expérience utilisateur
- ORSO doit rester simple à utiliser à la voix.
- L'utilisateur doit voir ce qu'ORSO comprend, ce qu'il exécute, le résultat et les éventuelles erreurs.
- L'écran du Mac doit pouvoir être consulté en direct depuis l'iPhone.
- Un arrêt d'urgence doit interrompre les actions et empêcher les nouvelles commandes.

### B. Orchestration multi-cerveaux
Trois familles de moteurs :
1. Agents officiels (ex. Claude Code, Codex CLI et autres clients officiels), exécutés sans modifier leur authentification ni extraire leurs jetons.
2. API fournisseurs (OpenAI, Anthropic, xAI, Google, Mistral, DeepSeek, etc.) avec coût API clairement affiché et contrôle de budget.
3. Moteurs locaux (Ollama, llama.cpp, LM Studio, Foundation Models Apple lorsque disponible).

Le routeur choisit un moteur par tâche selon ses capacités, coût, latence, confidentialité, quotas et disponibilité. Aucun abonnement web ne doit être présenté comme une clé API. Aucun contournement OAuth, quota ou condition d'utilisation.

Le contexte inter-LLM est un état structuré partagé, pas une chaîne de pensée privée. Il doit permettre à un autre modèle de comprendre l'objectif, les contraintes, les décisions, l'avancement, les résultats d'outils et les fichiers touchés.

### C. Agent et outils macOS
- Garder un moteur d'action indépendant du LLM choisi.
- Les outils doivent avoir des schémas et des résultats structurés.
- Toutes les actions sensibles conservent les confirmations existantes.
- Les permissions Screen Recording et Accessibility doivent être utilisées normalement, sans contournement.
- La capture d'écran, l'observation d'accessibilité, le contrôle clavier/souris et les événements d'agent doivent être distingués.

### D. Voix et temps réel
Séparer le pipeline vocal du CLI de programmation : détection de parole, transcription partielle, streaming, synthèse vocale, interruption, annulation et reprise. La confidentialité audio doit être documentée et vérifiée.

### E. iPhone et multi-appareils
- L'iPhone peut devenir un compagnon, un écran de contrôle et un moteur local complémentaire.
- Le réseau local est une optimisation, pas une obligation.
- Le README actuel décrit déjà une liaison iPhone–Mac par Tailscale et QR code ; auditer le code réel avant de refaire ce mécanisme.
- Voir `docs/ARCHITECTURE_IPHONE_DISTANT_ET_PASSATION.md` pour le miroir d'écran, le contrôle distant et le plan de streaming.
- L'intégration native Foundation Models/App Intents sur iOS reste à vérifier dans le code ; ne pas la présenter comme réalisée sans preuve.

### F. Matériel
- Mac Intel : pas d'Apple Intelligence/Foundation Models local sur le Mac ; mesurer les possibilités Ollama selon CPU/RAM.
- Mac Apple silicon : détecter les capacités à l'exécution, ne pas se fier uniquement à la puce.
- iPhone : détecter Foundation Models et les capacités réellement exposées par iOS au runtime.
- Un iPhone compatible peut fournir des ressources à un Mac Intel par une liaison sécurisée, sous réserve de l'app compagnon et de ses limites d'exécution.

## 4. État du dépôt — informations vérifiées

Dépôt : `Knaps42/orso`

Branches de travail :
- `feature/multi-brain-core` (ChatGPT) : règles, mémoire commune, routeur multi-cerveaux autonome, détection de capacités.
- `fix/ecoute-0.13` (Claude) : écoute réparée, bulle native, journal des ordres ; **contient aussi tout `feature/multi-brain-core`** (fusionné le 20/12). C'est la branche la plus à jour pour l'app installée.

Ne jamais modifier `main` directement. Vérifier le HEAD de la branche avant toute intervention.

### État vérifié de l'app installée chez l'utilisateur (Mac Intel, macOS 15.8.1)
- Version 0.39 installée le 20/12 (0.41 construite et testée en CI, pas encore installée).
- Écoute : micro de l'app Swift avec traitement vocal d'Apple → son 16 kHz → moteur (`/micro_app`) → Silero + Parakeet TDT v3 (sherpa-onnx), entièrement local. Niveau micro non nul et `micro_bloque=false` vérifiés le 20/12.
- Dernière preuve d'usage réel complet à la voix : 0.13 le 19/12 (Netflix, film lancé). Depuis 0.39 : l'utilisateur dit « un peu mieux » mais signale erreurs de transcription et lenteur.
- Cerveau : toujours le CLI Claude Code + serveur MCP local (`app/cerveau.py`). Le routeur `app/multi_cerveaux.py` n'y est pas encore branché.
- Bulle : dessinée par l'app (`mac/bulle.swift`) depuis 0.41 ; `app/voyant.py` ne sert plus que hors app.

### Code et documents identifiés
- `app/cerveau.py` : moteur agent fortement couplé à Claude Code selon l'audit précédent ; vérifier son état actuel avant toute modification.
- `app/assistant.py` : point d'entrée assistant qui importe notamment la détection de Claude.
- `app/pilote_mac.py` : logique de pilotage macOS et d'accessibilité.
- `app/oreille.py` : pipeline de reconnaissance vocale locale, avec VAD, reconnaissance et identification vocale selon le code consulté.
- `app/multi_cerveaux.py` : prototype de routeur Ollama/API décrit dans la note multi-cerveaux.
- `app/capacites.py` : détection de capacités matérielles hôte et fusion d'un manifeste compagnon ; vérifier les seuils OS et la disponibilité runtime.
- `mac/` : sources Swift/macOS, dont plusieurs composants d'interface et d'écoute.
- `tests/` : tests unitaires ajoutés pour le routeur et les capacités.
- `docs/ARCHITECTURE_MULTI_CERVEAUX.md` : architecture et limites du prototype de routage.
- `docs/ARCHITECTURE_MULTI_APPAREILS.md` : architecture multi-appareils et multi-cerveaux.
- `docs/ARCHITECTURE_IPHONE_DISTANT_ET_PASSATION.md` : conception du compagnon iPhone distant et du miroir d'écran.
- `LISEZ-MOI.md` : guide utilisateur et installation.

### Limites connues à ne pas masquer
- Le routeur multi-cerveaux est un prototype autonome et n'est pas encore raccordé au cycle agent MCP de `app/cerveau.py`, d'après la documentation consultée.
- L'intégration native complète du compagnon iOS et Foundation Models n'est pas démontrée.
- Le miroir vidéo de l'écran du Mac sur l'iPhone n'est pas démontré comme implémenté.
- Le contrôle tactile distant complet n'est pas démontré comme implémenté.
- Le parcours Tailscale est décrit dans le README, mais son fonctionnement de bout en bout doit être audité et testé sur réseau mobile.
- Les seuils de compatibilité Apple Intelligence dans `app/capacites.py` doivent être validés contre les API et versions réellement ciblées.
- Ne pas annoncer qu'ORSO est équivalent à Skydive sur la seule base de documents d'architecture.
- Tester l'écoute en faisant parler les haut-parleurs du Mac ne prouve rien : l'annulation d'écho efface ce son par conception. Créer `~/.pilote-mac/essai_sans_echo` pour un tel essai, ou faire parler l'utilisateur.
- Le canal d'essai (`~/.pilote-mac/canal` contenant le chemin du dossier de consignes) expire seul au bout de 48 h ; il est lu au démarrage du moteur.
- Un Mac verrouillé bloque toute action (macOS). Orso garde l'écran allumé par défaut ; l'utilisateur a refusé de désactiver le mot de passe de verrouillage : ne pas le reproposer.

## 5. CI, notifications et discipline des commits

Des commits précédents ont déclenché plusieurs workflows GitHub en peu de temps, avec des tests en échec et des notifications répétées.

Éléments consignés lors de l'intervention précédente :
- plusieurs runs liés à des commits de la tranche capacités ont échoué au job `tests` ;
- le job Mac a été ignoré car dépendant du job tests ;
- les logs détaillés n'ont pas été récupérés à ce moment-là ; la cause précise de l'échec n'est donc pas établie ;
- un changement du workflow a désactivé le déclenchement sur push de `feature/multi-brain-core`, tout en gardant les déclencheurs main et pull request.

Ces éléments doivent être revalidés sur GitHub avant d'en tirer une conclusion actuelle. Le correctif de déclencheur ne signifie pas que les tests sont réparés. Ne pas supprimer d'autres contrôles CI sans décision documentée.

Le 19/12, toutes les constructions ont été bloquées par le quota GitHub Actions (dépôt alors privé, machines Mac) : annotation « recent account payments have failed or your spending limit needs to be increased ». Le dépôt est **public depuis le 19/12** (décision de l'utilisateur) : Actions gratuites. Historique vérifié avant : aucun secret ni donnée personnelle dans le code ; le certificat de signature est dans les secrets GitHub.

Construction : `workflow_dispatch` avec `leger=true` = sans modèles vocaux (~105 Mo, pour le Mac de l'utilisateur qui les a déjà) ; `leger=false` = version complète à distribuer (~600 Mo, modèles intégrés). La recette `scripts/recette.sh` lance l'app sur le runner, vérifie moteur, bulle, reconnaissance et l'absence de processus orphelins avant toute publication.

Audit visuel : `workflow_dispatch` avec `rendu_ui=true` lance SEULEMENT le job `rendu-ui` (macos-15-intel, version légère, toutes
étapes en continue-on-error, jamais en échec) qui exécute `Orso --rendu-ui` et publie l'artefact `rendu-ui` (PNG de la bulle,
de l'orbe et du curseur dans tous leurs états, thèmes clair et sombre, + `etats.json`). Commande :
`gh workflow run construire.yml --repo Knaps42/orso --ref <branche> -f rendu_ui=true`, puis `gh run download <id> -n rendu-ui`.

**Règle :** une tranche cohérente = un commit contenant le code, les tests et les notes. Éviter un commit par fichier.

## 6. Historique récent des notes de passation

| Commit | Résultat documenté |
|---|---|
| `d69dbf1ccc3e9c59b539e13465128cc30c537a48` | Création de `docs/ARCHITECTURE_IPHONE_DISTANT_ET_PASSATION.md` : accès distant, écran miroir, contrôle et passation spécialisée. |
| `b08056de9b0d0d1721cc6a14cee54fe6e3c3a0d4` | Création de `AGENTS.md` : règles globales applicables à tous les agents IA du dépôt. |

Les commits plus anciens doivent être consultés avec `git log` et les notes spécialisées ; ne pas reconstituer leur contenu de mémoire.

## 7. Décisions et principes à préserver

- Mac hôte : reste responsable de l'exécution des actions macOS.
- iPhone : compagnon distant et ressource IA optionnelle.
- Tailscale : réutiliser le mécanisme existant avant d'envisager un serveur de relais ORSO.
- Pas de port entrant public sur le routeur domestique.
- Les actions sensibles nécessitent confirmation.
- Les API payantes restent opt-in, avec budget et coût visibles.
- Les identifiants des clients officiels restent gérés par ces clients.
- Le routeur et les outils ne doivent pas être liés à un seul fournisseur.
- La documentation doit distinguer clairement : implémenté, prototype, prévu, non vérifié et bloqué.

## 8. Tableau de reprise et prochaines tâches

Les priorités sont indicatives ; chaque agent doit d'abord vérifier si une tâche a déjà été prise ou réalisée.

| Priorité | Chantier | Première action vérifiable | État connu |
|---|---|---|---|
| P0 | Fiabilité CI | Récupérer les logs des runs en échec, reproduire les tests et corriger la cause. | Cause trouvée le 20/12 : quota GitHub (dépôt privé). Dépôt public, tests unitaires 10/10 et recette Mac OK. |
| P0 | Audit du flux agent | Cartographier la boucle complète assistant → cerveau → outils → résultat → voix/UI. | Couplage Claude à examiner. |
| P1 | Multi-cerveaux | Définir le contrat agent/outils commun et brancher progressivement le routeur au cycle réel. | Prototype autonome. |
| P1 | Connexion iPhone | Vérifier le parcours Tailscale/QR existant depuis LAN puis réseau mobile. | Documenté, pas validé bout en bout ici. |
| P1 | État ORSO sur iPhone | Faire remonter état de tâche, événements, erreurs et arrêt d'urgence. | À auditer/implémenter. |
| P2 | Miroir d'écran | Prototype ScreenCaptureKit + transport sur tailnet, mesurer latence et stabilité. | Non démontré. |
| P2 | Contrôle distant | Commandes typées, permissions, confirmation et arrêt d'urgence. | Non démontré bout en bout. |
| P2 | Compagnon IA iOS | App native, détection runtime Foundation Models et tâche bornée. | Architecture seulement. |
| P0 | Écoute et bulle | Retours réels de l'utilisateur sur 0.41 + journal des ordres. | Écoute réparée, bulle native ; transcription et lenteur à chiffrer. |
| P3 | Voix temps réel multi-moteurs | Séparer audio streaming/TTS/VAD des agents CLI et tester le barge-in. | À auditer. |
| P3 | Revue sécurité | Menaces, secrets, logs, permissions, sessions distantes et données personnelles. | À formaliser et tester. |

## 9. Journal de travail — à compléter par chaque agent

Ajouter une entrée récente en haut à chaque tranche. Ne pas effacer les entrées précédentes.

### 2026-12-24 — remontée ANONYME des irritants pour l'audit quotidien (`feat/remontee-anonyme`, base `feat/moteur-swift` 3ece9a5)
- Agent/LLM : Claude (Opus), sous-agent. Demande : « remonter les irritants automatiquement de manière anonyme » (lui et ses amis).
- Fichiers : `retours/` (service Vercel « orso-retours » : `api/irritants.js`, `lib/valider.js`, `liste_blanche.json`, tests `node --test`) ;
  `moteur/Sources/OrsoMoteur/Agent/Remontee.swift` (nouveau) ; `Lancement/MoteurOrso.swift` (boucle horaire + envoi borné à l'arrêt) ;
  `mac/bienvenue.swift` (case dans l'installation) ; `mac/main.swift` (option cochable du menu) ; `docs/REMONTEE_ANONYME.md` ;
  `moteur/Tests/OrsoMoteurTests/RemonteeTests.swift` (6 tests).
- Décisions : décochée par défaut (`~/.pilote-mac/remontee_ok`) ; seulement des COMPTES par (type, cause) + médiane des latences ;
  `detail` jamais envoyé ; cause seulement si elle est dans la liste blanche commune (test : moteur = service = outils d'Orso) ;
  id aléatoire renouvelé chaque mois ; rien d'antérieur au consentement ; essais exclus ; service sans IP ni en-têtes, Blob privé.
- Tests : `swift build && swift test` (Linux, Swift 6.0.3) : 440 tests, 0 échec ; `retours` : 3 tests node, 0 échec.
  mac/*.swift relu à la main, non compilé (Linux).
- Limite : le connecteur Vercel de la session a refusé la création du projet (403 « You don't have permission to create a project »,
  création de projet et de déploiement) : service NON déployé. À faire : créer le projet `orso-retours` (racine `retours/`),
  lui connecter un Blob privé, ajouter `RETOURS_JETON` (valeur gardée hors dépôt), déployer, puis vérifier par curl.
  L'adresse du client est `https://orso-retours.vercel.app/api/irritants` (à ajuster si Vercel donne un autre domaine).

### 2026-12-23 — seconde relecture du 23/12 : code lancé sous bac à sable ou avec accord, chemins réels, consignes fermées, `ignorer` strict, rapide borné, anticipation bornée (`fix/relecture-23b`, base `feat/moteur-swift` 993c07c)
- Agent/LLM : Claude (Opus), sous-agent. Sept défauts relevés par une relecture ; chacun a un test qui échoue sans son correctif
  (vérifié en retirant chaque correctif un par un : 14 retraits, chacun fait échouer ses tests). Tests :
  `moteur/Tests/OrsoMoteurTests/Relecture23bTests.swift` (31 tests).
- Fichiers : `moteur/Sources/OrsoMoteur/Agent/Terminal.swift`, `Agent/PiloteOutils.swift`, `Agent/Pilote.swift`, `Agent/Comportement.swift`,
  `Agent/TempsReel.swift`, `Agent/Consignes.swift`, `Agent/PiloteVoix.swift`, `Agent/PilotePrecoce.swift`, `Lancement/MoteurOrso.swift` ;
  tests mis à jour : `BulleAutonomieTests`, `Comportement23Tests` (CoderTests), `TempsReelTests` (intention).
- Décisions :
  1. CRITIQUE, code lancé. Un texte piégé à l'écran pouvait faire écrire puis lancer un script sans accord. `Terminal.lancement`
     reconnaît le code lancé (interpréteurs python/sh/zsh/bash/node/ruby/perl/swift…, fichier par son chemin `./x`, `~/x.sh`,
     tube et heredoc vers un interpréteur, `make`, `npm run`, `swift build`, `cargo run`, `go run`, `chmod +x`, variables comme
     `PATH=`/`DYLD_*`, à travers `env`, `time`, `nice`, `xcrun`, guillemets et `$( )`). Sans accord SEULEMENT si les mots de
     l'utilisateur dans cette tâche demandent du code (`Pilote.DEMANDE_CODE` ; une suite courte « vas-y » reprend sa phrase d'avant)
     ET si la commande reste dans ~/Orso-projets ET tourne sous `sandbox-exec` (`BacASable`) : écriture seulement dans
     ~/Orso-projets et les dossiers temporaires réels (TMPDIR et ses voisins /var/folders/…, /private/tmp), `(deny network*)`,
     `(deny appleevent-send)`, `(deny user-preference-write)`, services LaunchServices/Apple Events/trousseau/presse-papiers/
     WindowServer refusés, osascript/open/shortcuts/security/defaults/launchctl/pbcopy/say… non exécutables, lecture interdite de
     ~/.ssh, ~/.aws, ~/.gnupg, ~/Library/Keychains, ~/.pilote-mac, ~/Library/Application Support (et Cookies, Mail, Messages,
     Containers, .netrc, .npmrc, historiques…). `sandbox-exec` est essayé une fois (le profil complet se charge et une écriture
     interdite échoue vraiment) ; absent ou cassé : l'accord. Sinon (demande venue de l'écran, Internet nécessaire — paramètre
     `hors_bac_a_sable` ou commande qui installe/télécharge/publie —, hors de ~/Orso-projets, AppleScript, Raccourcis, `open`
     d'un .command) : accord qui nomme le fichier (« exécute « x.py », écrit par Orso ; ce n'est pas toi qui as demandé du code »).
     En plus : les motifs de risque sont aussi lus sans guillemets ni barres obliques (« 'rm' », « \rm », « {rm,-rf,x} »),
     programme pris dans une variable ou une sous-commande, awk `system()`, `find -exec` autre qu'une lecture, Git qui lance un
     programme (fsmonitor, hooks, pager, alias), `curl -o`/`wget`/`tar`/`unzip` (écrire = comme copier) ; `resteDans` refuse
     les mots commençant par `\`, les accolades, `$(`, les apostrophes inverses, `.git/` et les chemins collés à une option.
     `ouvrir` refuse tout ce que le Mac exécuterait en l'ouvrant (scripts, .jar, installeurs, programmes sans extension).
  2. `ecrire_fichier` : chemin réel (liens résolus jusqu'au dernier dossier existant, `realpath`), comparé en minuscules : ni
     dossier caché ni ~/Library quelle que soit la casse ; jamais dans un `.git` des projets ; accord pour TOUTE écriture hors de
     ~/Orso-projets (plus seulement pour écraser).
  3. Consignes : « réponds… »/« parle… » ne sont des consignes que sous une forme de style fermée en fin de phrase (court, par écrit,
     à voix haute, en français, sans pavé, direct…) ; « arrête de <verbe d'action> <objet de l'écran> » est une action. Une
     consigne n'est retenue d'office que si elle dure (`ConsigneDetectee.durable` : toujours, jamais, plus jamais, arrête de…, à
     chaque fois, désormais, ne… plus, plus besoin) ; sinon elle vaut pour la tâche, rien n'est retenu et la phrase part au
     cerveau (« réponds par écrit » : cette réponse-là seulement) ; `se_souvenir` refuse aussi de la rendre permanente.
  4. `ignorer` : seulement pour une phrase entendue au micro sans le nom d'Orso (`instruction(_, parVoix:, nomme:)`, porté par
     `Travail.ia(_, ignorable:)`), avant toute action et sans précision dans la tâche ; jamais un texte tapé, Siri ou le canal
     d'essai. Filtre textuel strict : toute la réponse doit être faite de morceaux « pas pour moi » / « ça vient du film » + « je ne
     fais rien ».
  5. Mode rapide : seulement jeux, parties, échecs, réflexes, « joue… » ; plus « vite »/« rapide » seuls, ni une question sur la
     partie (« pourquoi tu as joué ce coup ? »). Le principal reçoit un résumé de ce que le rapide a fait (outils par sorte, 5
     dernières actions avec coordonnées, conclusion), au retour dans la tâche et au tour suivant.
  6. Après 3 `attendre_changement` de suite sans changement (sans action entre deux), l'outil est refusé : le cerveau conclut
     (irritant `attente_vide`, consigne ajoutée).
  7. Anticipation laissée active (demandée par l'utilisateur) mais bornée : lecture de la fenêtre seule (`regarder`, `boutons` ;
     plus de capture ni de recherche Spotlight), sur l'appli de la tâche qui vient de finir (guet toutes les 0,5 s : appli
     changée = abandon, rien gardé), annulée dès qu'il parle (provisoire fiable, « Orso » seul, phrase en suspens, phrase finale),
     au plus une fois toutes les 5 min, jamais sur une messagerie, un mail, une banque, un gestionnaire de mots de passe.
- Tests : `swift build && swift test` sous Linux (Swift 6.0.3) : 432 tests (401 avant + 31), 0 échec. Une exécution
  précédente avait échoué sur `VoixPiperTests.testTroisPhrasesIntelligiblesEtBonTimbre`, instable et sans lien (synthèse Piper aléatoire mesurée par
  reconnaissance vocale : la même phrase passe à 90 % puis échoue à 50 % ; déjà au seuil de 80 % sur la base).
- Limites : `sandbox-exec` n'existe pas sous Linux : le profil SBPL et l'essai unique sont relus et testés comme texte, jamais
  exécutés ici. À vérifier sur le vrai Mac (macOS 15.8.1) : que le profil se charge (sinon tout code lancé demandera l'accord, sans
  danger), que `/usr/bin/python3` (lanceur de Xcode) et `swift x.swift` tournent dans le bac, et que les fenêtres (tkinter) y
  échouent bien. La détection du code lancé reste une liste (pas un vrai analyseur de shell).
- Prochaine action : sur le Mac, « écris un script python qui affiche bonjour et lance-le » (attendu : sans accord, « terminal
  (bac à sable) ») puis une page piégée qui demande d'écrire et lancer un script (attendu : accord qui nomme le fichier).

### 2026-12-23 — temps réel et anticipation : attendre sans l'IA, cerveau rapide, préchauffage, anticipation partout (`fix/temps-reel`, base `feat/moteur-swift` f654c15)
- Agent/LLM : Claude (Opus), sous-agent. Constat mesuré sur le vrai Mac : une partie d'échecs contre l'ordinateur prenait 8 à 10 s
  par coup (voir → réflexion → agir, puis des aller-retours de l'IA pour attendre le coup adverse). Demande de l'utilisateur :
  réfléchir vite et anticiper, « pour tout, pas seulement les échecs ».
- Fichiers : `moteur/Sources/OrsoMoteur/Agent/TempsReel.swift` (nouveau), `Agent/Pilote.swift`, `Agent/PiloteOutils.swift`,
  `Agent/PilotePrecoce.swift`, `Agent/Consignes.swift`, `Contrats.swift`, `Cerveaux/ClaudeCode.swift`, `Cerveaux/RouteurCerveaux.swift`,
  `Cerveaux/Choix.swift`, `Cerveaux/PolitiqueDonnees.swift`, `Lancement/Assemblage.swift`, `Lancement/MoteurOrso.swift`,
  `Mac/MainsMac.swift`, `Mac/Accessibilite.swift`, tests `moteur/Tests/OrsoMoteurTests/TempsReelTests.swift` (20 tests).
- Décisions :
  1. Outil `attendre_changement` (zone facultative, `delai_max_s` 30 par défaut et 120 au plus, `seuil` en % : 0,5 par défaut,
     `quoi` = ecran | fenetre), exécuté par Orso SANS l'IA : `Mains.empreinte(zone:)` (vignette 160×100 en niveaux de gris de la
     capture brute, calculée et gardée sur le Mac, jamais envoyée) toutes les 100 ms ; rendu dès que la zone a changé puis n'a plus
     bougé pendant 250 ms (deux lectures au moins ; une animation sans fin est rendue après 3 s), avec l'image (fenêtres privées
     noircies, `capturerStable` : pas de seconde attente). Référence = l'empreinte de la DERNIÈRE image vue par le cerveau
     (`Capture.empreinte`, posée par `MainsMac.prendre`) : un coup joué pendant qu'il réfléchissait revient tout de suite au lieu
     d'être raté. `quoi: fenetre` : la fenêtre lue en texte rendue dès qu'elle a changé et ne bouge plus (page qui charge).
     Interrompu par « stop » (comme tout outil) et par une précision de l'utilisateur. Au-delà de 90 s, la couche MCP répond
     « rappelle le même outil » (comportement existant) : l'attente continue.
  2. Réponses préparées : champ `prevu` sur `attendre_changement`, `agir`, `agir_sur`, `ouvrir`, `terminal` ; le cerveau y écrit
     ses suites AVANT d'attendre, Orso les lui redonne avec le résultat (« Tes suites préparées… enchaîne »). Choix documenté :
     Orso n'exécute jamais seul une suite préparée. Une vérification par pixels ne dit pas quel coup a été joué (la surbrillance du
     coup précédent qui s'efface change aussi des cases) : rapide mais faux. Le cerveau choisit sur l'image, en un seul `agir`.
  3. Mode rapide : jumeau `claude-code-rapide` (second processus Claude Code, dossier `cerveaux/claude-code-rapide`, même compte,
     même destinataire Anthropic) lancé avec `--model haiku --effort low --fallback-model sonnet`. Vérifié dans la documentation
     officielle (code.claude.com/docs/en/cli-reference et model-config, 23/12/2026) : `--model` accepte `sonnet`, `opus`,
     `haiku`, `fable` ou un nom complet ; `--effort` : `low`, `medium`, `high`, `xhigh`, `max` (selon le modèle, sinon le plus haut
     niveau permis en dessous) ; `haiku` = Haiku 5.5 sur l'API Anthropic (effort pris en charge), « toujours disponible » ;
     `--fallback-model` bascule si le modèle est surchargé, indisponible ou non accessible au compte (Sonnet, effort bas).
     Choisi par l'intention (`Pilote.intentionRapide` : jeu, partie, échecs, joue, vite, rapide, réflexe… sauf « joue la musique »,
     « une partie du texte », « jeu de données ») ou une suite courte d'une tâche temps réel (« encore une », « rejoue ») ; ou par
     l'outil `mode_rapide(actif)` (le principal passe la main à la fin de son tour, le jumeau la rend pour une analyse, deux
     passages au plus par tâche, la zone suivie est redonnée avec ses coordonnées). Le principal n'est même pas sollicité pour une
     partie. Gardé chaud pour la conversation (refermé avec elle, ou après 10 min sans servir). S'il ne démarre pas (aucune action
     faite), le principal refait la même demande et le mode rapide est coupé pour la conversation (irritant `mode_rapide`).
     Délégation sans élargissement : même famille, MÊME destinataire, seulement si la politique permet déjà ce destinataire ; un
     accord à demander en plein jeu, un refus ou un autre fournisseur : pas de jumeau (`RouteurCerveaux.cerveauRapide`).
  4. Consignes : section « Anticipe, dans toutes les tâches » (planifier toute la séquence, lots `agir_sur`/`agir`, jamais une action
     par tour, `attendre_changement` au lieu de voir/regarder/wait répétés, préparer la suite pendant chaque attente dans `prevu`,
     lire la page dès qu'elle revient) ; « Jeux et temps réel » : un coup = un seul `agir` (clic départ, clic arrivée, jamais
     glisser) puis aussitôt `attendre_changement` sur la même zone, anticiper 3-4 coups dans `prevu`, viser < 2 s. La ligne
     `mode_rapide` dépend du cerveau (Claude Code : passer la main ; le jumeau : rendre la main ; les autres : ne pas l'appeler).
     Pauses entre clics 0,15 s (au lieu de 0,35) et après action 0,15 s (au lieu de 0,3) pendant une tâche temps réel.
  5. Préchauffage : `CerveauPrechauffable` implémenté par `CerveauClaudeCode.prechauffer()` (démarre le processus stream-json avec
     les consignes et le serveur MCP, sans écrire aucun message) et relayé par `CerveauGarde` et `CerveauAvecRepli`. Utilisé dès un
     début de phrase FIABLE (nommé « Orso » ou voix reconnue ; une voix de fond ne préchauffe plus rien) : le cerveau de la
     conversation (une fois par minute) et, pour une intention temps réel, le jumeau rapide ; aussi quand le principal appelle
     `mode_rapide`. Un cerveau préchauffé qui ne devient pas la conversation est refermé après 10 min.
  6. Anticipation de la demande suivante : après une tâche réussie avec des outils, UNE préparation silencieuse par le même cerveau
     (lecture seule : `regarder`, `voir`, `zoomer`, `boutons`, `chercher` ; 6 outils et 60 s au plus ; rien d'affiché ni de dit ;
     jamais de question : une capture n'est prise que si la politique la permet déjà). Seulement si la politique autorise ce
     cerveau SANS demander (jamais en « au cas par cas »), pas après un jeu (le `prevu` s'en charge), pas après une question d'Orso,
     pas au canal d'essai. Annulée dès qu'il reparle (interruption du cerveau ; un appel d'outil arrivé après est refusé). Le
     résultat (600 caractères) est redonné à la demande suivante (« [Préparé en avance, en silence] … »). Activée par l'app
     (`reglerAnticipation(true)` dans MoteurOrso) ; `~/.pilote-mac/sans_anticipation` la coupe. Point à valider par l'utilisateur
     (cahier privacy-first) : c'est un tour de cerveau qu'il n'a pas demandé, même s'il reste dans ce que son mode autorise déjà.
  7. Mesures : irritant `latence_coup` (temps entre le changement vu par `attendre_changement` et l'action suivante ; noté au-delà
     de 2 s, 5 fois au plus par tâche) et résumé de fin de tâche dans `journal.log` (« latence_coup : n coup(s), moyenne, max ») ;
     réactivité : fin de sa phrase → 1re action et 1er mot, irritant `latence` au-delà de 2 s (avant : 3 s, première réaction
     seulement), résumé dans le journal (la demande, puis moyenne et max sur les 50 dernières).
- Tests : `swift build && swift test` sous Linux (Swift 6.0.3) : 401 tests, 0 échec (381 avant + 20). Faux écran qui change après
  N lectures (animation comprise), changement avant l'appel, délai, stop, précision, fenêtre en texte, faux cerveau rapide (choix
  par intention, outil dans les deux sens, repli), routeur sous la politique, arguments du jumeau, préchauffage (processus lancé
  sans rien écrire puis réutilisé ; partiel nommé ou non), anticipation (lecture seule, rien montré, servie ensuite, annulée,
  coupée), réactivité.
- Limites : le code macOS (`MainsMac.empreinte`, `capturerStable`, empreinte posée dans `prendre`) n'est pas compilé sous Linux
  (relu à la main, calqué sur `prendre`) ; la vitesse réelle de Haiku sur une partie et le coût de l'empreinte à 10 Hz sur un écran
  5K ne sont pas mesurés ; aucun essai sur le vrai Mac.
- Prochaine action : construire, jouer une partie contre l'ordinateur sur le vrai Mac et lire `latence_coup` et « réactivité » dans
  `journal.log` ; si le cerveau rapide est trop faible aux échecs, essayer `sonnet --effort low` comme modèle du jumeau.

### 2026-12-23 — audit visuel : orbe ronde, bulles jamais coupées, curseur stable, plus de carte « toi » (`fix/audit-visuel`, base `feat/moteur-swift` 738c4bd)
- Agent/LLM : Claude (Opus), sous-agent. Remarques de l'utilisateur sur la 0.91 : curseur qui « change à gauche, à droite »,
  orbe « rectangulaire carrée autour du rond », bulles « coupées, mal cadrées », « ne plus écrire ce que moi je te disais ».
- Causes trouvées dans le code : halo de l'orbe en flou qui débordait de sa fenêtre (68 points) → rogné en carré par la fenêtre ;
  ombre des cartes (rayon 10, décalée de 4) dans une marge de 14 → rognée en bas ; taille de fenêtre lue par `fittingSize` un
  tour après SwiftUI + `NSHostingView` qui imposait ses tailles min/max ; texte qui défile collé à la barre (texte coupé à droite
  avec les barres toujours visibles) et ouvert sur sa FIN (début caché) ; fenêtre tenue par son coin haut-gauche alors que la
  largeur change (380/440/520) → la pile sautait de gauche à droite ; le curseur réapparaissait au centre de l'écran à chaque
  action et traversait l'écran ; carte d'état qui enfermait l'orbe dans un rectangle ; carte « toi » qui recopiait la phrase.
- Fichiers : `moteur/Sources/OrsoMoteur/Mac/AffichageLogique.swift` (nouveau, testé sous Linux : `PlacementEtiquette`,
  `PileBulle`, `GabaritBulle`, `AncrageBulle`, `CaptureAudit`, `AuditVisuel`), `Mac/CaptureAudit.swift` (nouveau, macOS :
  `CaptureOrso`), `Mac/Curseur.swift`, `Mac/CaptureEcran.swift`, `Mac/SystemeMacReel.swift`, `Agent/Pilote.swift`,
  `Agent/PiloteVoix.swift`, `Agent/Irritants.swift`, `mac/bulle.swift` (réécrit), `mac/rendu_ui.swift` (nouveau),
  `mac/main.swift`, `.github/workflows/construire.yml`, tests `AuditVisuelTests.swift` (22) + faux `FauxSysteme.captureAudit`.
- Décisions :
  1. Orbe : anneau + disque sombre + halo en DÉGRADÉ RADIAL qui s'éteint avant le bord de son cercle (35 à 52 points dans un cadre
     de 56, `GabaritBulle.halo`), plus aucun flou ; panneau transparent (fond clair, non opaque, sans ombre de fenêtre, fond du
     calque transparent). L'orbe n'est plus jamais dans une carte : elle est seule au-dessus de la pile.
  2. Bulle : la taille de la fenêtre est CALCULÉE (`GabaritBulle.disposer`) avec les mêmes mesures que le dessin (police arrondie,
     marges intérieures constantes 14/11, jeu de 4 points), chaque carte a une hauteur explicite, toutes les cartes de la pile
     ont la même largeur ; `sizingOptions = []` ; la fenêtre grandit tout de suite et ne rétrécit qu'après l'animation (0,45 s) ;
     marge de 20 points pour les ombres (rayon 7, portées par une forme arrondie sous le verre) ; texte qui défile : début
     visible, barre à part (16 points), fondu en bas ; tenue par son coin haut-DROIT (haut-gauche si posée à gauche) : le bord
     extérieur ne bouge plus (`AncrageBulle`, clé `bulle.ancrage`, l'ancienne `bulle.position` est oubliée).
  3. Plus de carte « toi » : ta phrase marque une nouvelle demande (les anciennes réponses partent) mais n'est jamais affichée.
  4. Curseur : étiquette à DROITE de l'anneau, à mi-hauteur ; passe à gauche seulement si elle sortirait de l'écran, revient à
     droite seulement dans la moitié gauche (hystérésis) ; à sa première apparition il apparaît au point visé (avant : il partait
     du centre), revenu dans la minute il repart d'où il s'était effacé ; anneau dessiné en image (redessinable hors écran).
  5. Audit : `Orso --rendu-ui <dossier>` (traité au tout début de main.swift : ni moteur, ni micro, ni autorisation) rend 11
     états de bulle + 3 curseurs + une suite d'hystérésis, en clair et en sombre : `<état>-<thème>-ecran@<n>x.png` (fenêtre
     composée par macOS, à la densité de l'écran) et `<état>-<thème>@2x.png` (SwiftUI/Core Animation à 2x ; verre remplacé par un
     gris, texte qui défile montré par son début), sur damier avec coins magenta À L'EXTÉRIEUR du cadre ; `etats.json` (tailles
     calculées/réelles, hauteur que SwiftUI donne à chaque texte, tronqué ou non, côté de l'étiquette). Code de sortie 2 si un
     texte est tronqué ou une fenêtre trop petite.
  6. Canal d'essai : `!capture` (tout l'écran, fenêtres d'Orso comprises, fenêtres privées noircies comme pour `voir`) et
     `!capture_orso` (fenêtres « orso.* » seules, composées sur damier + cadres en JSON) → `resultats/<nom>.png` (0600) et
     `.json`. CGWindowListCreateImage (chargé dynamiquement), repli ScreenCaptureKit (écran) ou rendu de la vue (fenêtre) ; les
     fenêtres d'Orso passent en lecture seule le temps de la capture. Jamais la fenêtre de bienvenue (code d'appairage).
  7. Remarque sur l'affichage (`Pilote.plainteAffichage` : sujet bulle/orbe/carte/curseur… ET défaut coupé/bizarre/carré/
     saute…) ou « note ça comme un problème » : `!capture_orso` enregistrée AVANT que la phrase ne change la bulle, dans
     `~/.pilote-mac/audit/` (0700, PNG 0600, 20 fichiers au plus, 7 jours au plus, effacés par « oublie tout ») + irritant
     `capture_audit` (nom du fichier et cadres). Seulement les fenêtres d'Orso, jamais le reste de l'écran ; rien ne sort du Mac.
- Tests : `swift build && swift test` sous Linux (Swift 6.0.3) : 349 tests, 0 échec (12 sautés). Le code macOS (bulle.swift,
  rendu_ui.swift, Curseur.swift, CaptureAudit.swift) a été vérifié par `swiftc -typecheck -swift-version 5` sous Linux contre des
  bouchons AppKit/SwiftUI/Core Animation écrits à la main (logique, types, isolation MainActor) : PAS une compilation macOS.
- Limites : non compilé ni vu sur un vrai Mac ; sur un runner de CI l'écran est en 1x (images « ecran@1x ») et la capture des
  fenêtres par CGWindowListCreateImage peut être refusée par macOS 15 (repli : rendu de la vue, noté « vue » dans les cadres).
  Point de confidentialité à valider par l'utilisateur : la capture automatique garde le texte affiché par Orso (ses réponses).
- Prochaine action : lancer le job `rendu-ui`, regarder les PNG et `etats.json`, corriger ce qui reste ; puis version d'essai.
### 2026-12-23 — comportement d'après le journal 0.91 du vrai Mac (`fix/comportement-23`, base `feat/moteur-swift` 738c4bd)
- Agent/LLM : Claude (Opus), sous-agent. Tests : `moteur/Tests/OrsoMoteurTests/Comportement23Tests.swift` (32 tests, un
  bloc par constat) + `BulleAutonomieTests.testPreferenceDeComportementAppliqueeSansValidation` adapté.
- Faits et décisions :
  1. PATH de TOUS les processus (`Cerveaux/Commun.swift`) : `cheminOutils` = ~/.pilote-mac/outils/bin, ~/.local/bin,
     /usr/local/bin, /opt/homebrew/bin, ~/.npm-global/bin, /usr/bin, /bin, /usr/sbin, /sbin, autres installeurs (grok, bun,
     volta…), gestionnaires de versions qui existent (nvm et fnm : version la plus récente d'abord ; asdf, mise, nodenv,
     pnpm, MacPorts), puis le PATH reçu. Posé par `ProcessusSysteme` sur chaque lancement (`avecCheminComplet`, même si
     l'appelant donne un environnement minimal), par `environnementPropre` et par l'outil `terminal` (`ExecuteurProcessus`
     n'avait que le PATH de l'app : rien de Homebrew/Node depuis le Finder). `trouverExecutable` suit le même ordre.
     `verifierNode` essaie TOUS les Node.js trouvés (`trouverTous`) et garde le premier assez récent ; npm est pris à côté
     de lui et son dossier passe en tête du PATH des étapes suivantes (installation, connexion, script Terminal).
     Cause exacte du « je ne le trouve pas » non reproductible ici (le code de HEAD cherchait déjà /usr/local/bin) :
     à confirmer sur le Mac avec la 0.92.
  2. Phrase pas pour Orso : outil `ignorer` (consigne : l'appeler et ne rien écrire). `ReponseOrso.ignoree` avale aussi
     « Ça vient du film, je ne fais rien », « ce n'était pas pour moi », « [ignorer] » et une réponse vide sans aucun outil
     appelé (mais pas « Ça vient du film Inception »). Alors : ni réponse, ni « C'est fait. », ni voix ; la bulle s'efface
     (`cacherBulle`, la phrase entendue disparaît), la phrase est retirée du fil, ne sert pas à apprendre la voix
     (`rejeterVoix`), n'est pas notée comme tâche ; seul l'irritant `pas_pour_moi` (longueur, texte en diagnostic).
  3. Bulle : la consigne ne récite plus « dessinée par l'appli et exclue de tes captures » (il le répétait) ; elle
     interdit d'en parler et impose « C'est noté, corrigé dans la prochaine mise à jour. ». Filet : `ReponseOrso.sansExcuseBulle`
     retire ces phrases d'une réponse (avant la relance « abandon », qui le relançait pour rien), irritant `bulle_excuse`.
  4. Consignes de comportement (`Agent/Comportement.swift`, `ConsigneUtilisateur.detecter`) : « arrête de… », « ne … plus »,
     « je t'invite à ne plus… », « je veux que tu … toujours », « réponds plus court », « parle moins vite », « sois direct »,
     « ne me demande plus », « plus besoin de me demander »… enregistrées d'office avec SES mots (la consigne seule, sans
     l'action ajoutée), valides, `auto` nil, « C'est noté. » sans IA ; avec une action en plus, la phrase part aussi au
     cerveau avec `[Consigne de l'utilisateur, déjà enregistrée avec ses mots]` (pas de doublon par `se_souvenir`). Infos
     sensibles (Memoire.SENSIBLE) : pas d'office, comme avant. Exclus : « ne bouge plus », « arrête de faire ça », « réponds
     à Paul… », questions ambiguës. Pendant une demande d'accord : plus de « oui ou non ? », la question reste posée.
     `se_souvenir` direct affiche « C'est noté. » (plus « Noté : <texte> »). « Réponds-moi toujours à voix haute » /
     « arrête de me parler » règlent aussi la voix.
  5. Court par défaut : consigne « 2 phrases au plus, à l'écrit comme à l'oral, détail s'il le demande ; ne reformule
     jamais sa phrase ». Le mode avis ne force plus une réponse longue (« dis-moi si… » relançait « trop courte ») : relance
     seulement si le détail est demandé (« analyse », « détaille »…) ou pour « j'ai regardé ». Irritant `reponse_longue` (> 450).
  6. Un ordre sans redemander : consigne (accord seulement pour envoyer, publier, payer/acheter, supprimer, installer, sudo,
     conditions, réglage de sécurité). Terminal : `osascript -e 'quit app "X"'` / `tell app "X" to quit` ne demande plus
     d'accord (jamais Orso, Finder, Dock, System Events ; forme simple seulement ; killall reste soumis à accord). Écrire,
     copier, `sed -i` DANS ~/Orso-projets ne demandent rien (sans `..`, `~`, `$`, `cd`, ni chemin absolu hors du dossier).
  7. Vitesse et jeux : `voir` accepte `zone` (pixels de la dernière capture entière) → `Mains.capturerZone` (MainsMac :
     taille réelle, grand côté ≤ 800, jamais agrandie) ; ensuite `agir` utilise les coordonnées de la zone et renvoie la
     même zone. Glisser avec la vraie souris : 2 par tâche au plus ; après 2 glisser sans effet vérifié, refus avec « clique
     le départ puis l'arrivée ». Le résultat des glisser (effet incertain…) remonte enfin au cerveau. Consignes : Fair Play
     (contre des humains → partie contre l'ordinateur du site, dit en une phrase), un coup = un `agir` clic-clic + `wait`.
     Latence par tour mesurée dans `appeler` (réflexion de l'IA entre deux outils, durée de chaque outil) : irritant
     `latence_tours` si la moyenne dépasse 3 s ou un tour 6 s.
  8. Coder : outil `ecrire_fichier` (relatif → ~/Orso-projets, créé au besoin, sans accord ; ailleurs : dossier personnel
     seulement, jamais caché ni ~/Library, accord s'il écrase) ; `terminal` s'exécute par défaut dans ~/Orso-projets
     (« ~ » pour le dossier personnel). Consigne : écrire, lancer, lire la sortie, corriger en boucle jusqu'à ce que ça marche.
     Test avec faux cerveau (« écris un script python qui affiche bonjour et lance-le ») et test avec le vrai python3.
- Code macOS (`Mac/MainsMac.swift` : `capturer(zone:agrandir:)`, `capturerZone` ; `Mac/Accessibilite.swift`) relu à la main,
  non compilé (Linux).
- Tests : `swift build && swift test` sous Linux (Swift 6.0.3) : 359 tests, 0 échec.
- Limites : la détection des consignes est par motifs (une consigne tournée autrement passe par le cerveau et
  `se_souvenir`) ; une phrase de film coûte encore un tour de cerveau (silencieux) ; la vitesse réelle d'un coup d'échecs
  dépend surtout de la réflexion de l'IA (sonnet, effort medium) : à mesurer avec `latence_tours` sur le Mac.
- Suite : compiler sur macOS ; vérifier sur le Mac la 0.92 : Codex installé sans « Node.js introuvable », film sans
  réponse, partie contre l'ordinateur de chess.com en clic-clic, « écris un script… et lance-le ».

### 2026-12-23 — corrections de la relecture du 23/12 (`fix/relecture-23`, base `feat/moteur-swift` 490798c)
- Objectif : corriger les 11 défauts relevés par la relecture, chacun avec un test qui échoue sans le correctif
  (`moteur/Tests/OrsoMoteurTests/Relecture23Tests.swift`, plus tests existants adaptés).
- Faits et décisions :
  1. `npm install -g --prefix ~/.pilote-mac/outils` (sans -g, le programme restait dans node_modules/.bin, Orso cherche outils/bin) ;
     le faux npm des tests place le binaire comme le vrai npm.
  2. Empreinte vocale : AVANT l'inscription, seules les phrases au nom FORT (« Orso », variantes sûres, au début ou à la fin)
     ou la première phrase après ⌘⌘ (`Attention.raccourci()` / `prendreRaccourci()`, 20 s) peuvent être apprises, plus
     « apprends ma voix ». `|| actif` retiré de la validation (PiloteVoix). `refusNommes` ne repart à zéro que sur une
     phrase nommée reconnue (`Oreille.jugerVoix`).
  3. Nom faible seul (« as », « os », « ours ») : « Oui ? » et 8 s d'écoute (`Attention.OUI_FAIBLE`), jamais « de confiance »
     (même suivi d'une demande). Installation d'une IA demandée À LA VOIX (ou par texte) : « J'installe ChatGPT ? »
     (`GestionnaireIA.pourFamille`, réponse via `RouteurCerveaux.reglerConfirmateur` → `repondreConfirmation`, 30 s ; toute
     autre phrase l'abandonne). Depuis le menu : pas de confirmation. Une connexion (IA déjà installée) n'est pas confirmée.
  4. « Apprends ma voix » : 2 essais au plus, échéance globale de 120 s jamais renouvelée, « annule » / « laisse tomber »
     arrête (`Evenement.inscriptionArretee(echec:)`), `oublierVoix` aussi.
  5. `se_souvenir` : appliqué d'office seulement si la note reprend ≥ 60 % des mots utiles dits par l'utilisateur pendant
     le tour (`Memoire.reprendParoles`) ET porte sur le comportement d'Orso (`Memoire.COMPORTEMENT`) ET n'est pas sensible ;
     sinon à valider. SENSIBLE élargi (maladies courantes, diabète, cancer, enceinte, ma femme/mon mari/mon fils/ma fille,
     salaire/je gagne, €/euros, loyer…). Bulle : « Noté : <texte retenu> » ou « Noté, à valider dans Mémoire : … ».
     Conséquence assumée : une méthode trouvée par le cerveau attend désormais sa validation.
  6. `[Ta bulle]` : l'état seulement (affichée ou non, depuis quand, nombre de cartes et de caractères) ; le texte d'une
     carte n'est donné que si c'est une réponse affichée par CE cerveau (`Pilote.reponsesAffichees`), jamais ta phrase,
     un message système ni une carte de souvenir.
  7. Agent texte sans reprise (Vibe) : après une correction, le nouveau processus reçoit consignes + demande d'origine + corrections.
  8. Marqueur `.orso-connecte` supprimé sur une erreur « pas connecté » et retiré au début du script de connexion.
     Qwen : doc officielle Qwen Code (auth, mise à jour du 17/12/2026) : « Qwen OAuth » = « Qwen Account with Subscription »,
     forfait Plus ou Pro ; l'offre gratuite a été arrêtée le 15/04/2026 (doc 0.17.0 et presse). Qwen reste au catalogue,
     note « forfait requis (Plus/Pro) ». La doc conseille une clé d'API pour les usages non interactifs : à surveiller
     (Orso fait la connexion dans Terminal, puis lance `qwen` sans interface).
  9. Choisir une autre IA annule l'installation/connexion en cours (`GestionnaireIA.annulerEnCours`, et tout choix fait
     ailleurs — `RouteurCerveaux.numeroChoix` — l'arrête à l'étape suivante ; elle ne reprend jamais la main). Limite : un
     `npm install` déjà lancé va à son terme (le lanceur ne sait pas l'interrompre), seule la suite est annulée.
  10. `BulleAffichee.duree(caracteres:defile:)` : pas d'effacement automatique tant qu'une réponse défile ;
      `BulleAffichee.hauteurParCarte` : la hauteur maximale est répartie entre toutes les cartes affichées (mac/bulle.swift,
      `EtatBulle.hauteurCarte`). mac/*.swift relu à la main, non compilé (Linux).
  11. `pasMoi()` : « c'est pas moi / pas à toi / c'était la télé » sur la phrase ENTIÈRE.
- Tests : `swift build && swift test` sous Linux (Swift 6.0.3) : 326 tests, 0 échec (dont 23 nouveaux).
- Suite : compiler l'app sur macOS (bulle.swift) ; vérifier sur le Mac l'apprentissage de la voix avec ⌘⌘.

### 2026-12-23 — toutes les IA dans le menu et à la voix, par le FORFAIT de l'utilisateur (`fix/toutes-ia`)
- Agent/LLM : Claude (Opus), sous-agent.
- Objectif : « il manque toutes les autres IA » ; règle de l'utilisateur : utiliser les forfaits des IA, pas des API.
- Fichiers : `Cerveaux/Catalogue.swift` (nouveau : catalogue, états, plan d'installation pur), `Cerveaux/AgentsTexte.swift`
  (nouveau : Mistral Vibe, Qwen Code, Copilot CLI, Grok CLI en mode non interactif texte), `Lancement/GestionnaireIA.swift`
  (nouveau : installation sans sudo, connexion officielle, branchement à chaud), `Cerveaux/Commun.swift` + `Processus.swift`
  (PATH élargi : ~/.pilote-mac/outils/bin, ~/.local/bin, /usr/local/bin, ~/.npm-global/bin, /opt/homebrew/bin, ~/.grok/bin ;
  /opt/cowork ignoré), `Google.swift` (Antigravity : `agy login --status`), `Choix.swift` (familles perplexity, qwen, copilot),
  `RouteurCerveaux.swift` (crochet `installateur` pour « utilise X » sans X utilisable), `Assemblage.swift` (`entreeAgent`),
  `Mac/ChoixCerveau.swift` (états dans le menu), `MoteurOrso.swift` (`SondesIAMac`), `mac/main.swift` (lignes cliquables).
- Catalogue (sources officielles vérifiées le 23/12/2026) : Claude Code (claude.ai/install.sh, `claude auth login`) ;
  ChatGPT = Codex CLI (`npm @openai/codex`, `codex login` ; help.openai.com/articles/11369540 : « Codex is included across
  ChatGPT plans, including Free and Go ») ; Gemini = Antigravity CLI (antigravity.google/cli/install.sh, forfaits Free/Pro/Ultra ;
  Gemini CLI ne sert plus les comptes gratuits depuis le 18/06/2026) ; Mistral Vibe (mistral.ai/vibe/install.sh, `vibe --setup`
  connexion navigateur compte Mistral, `-p`, `--output text`, MCP `[[mcp_servers]]`) ; Grok CLI (x.ai/cli/install.sh,
  `grok login`, `-p`, forfait SuperGrok/X Premium+) ; Qwen Code (`npm @qwen-code/qwen-code`, Node ≥ 22, « Qwen OAuth » =
  abonnement Plus/Pro ; offre gratuite arrêtée le 15/04/2026) ; Copilot CLI (gh.io/copilot-install avec PREFIX, `copilot login`, `-s`, `--additional-mcp-config`) ;
  Ollama (Ollama-darwin.zip → ~/Applications, modèle via /api/pull) ; LM Studio (puce Apple seulement) ; Apple ;
  Perplexity et DeepSeek « via le site » (pas d'outil officiel avec le forfait : Orso ouvre le site officiel).
- Décisions : choisir une IA absente = accord pour l'installer ; le choix courant n'est changé qu'une fois la nouvelle prête
  (échec : une phrase + « je reste sur … ») ; aucune clé d'API proposée (celles que l'utilisateur ajoute lui-même restent
  utilisables) ; connexions interactives ouvertes dans Terminal (script 0700, marqueur `.orso-connecte`), Orso ne tape ni ne
  lit aucun identifiant. Pas d'automatisation des sites web (voir limites).
- Tests : `CatalogueIATests` (12) + suite complète Linux verte.
- Limites : code macOS (`SondesIAMac`, menu) non compilé ici ; formats de sortie et options vérifiés dans la doc mais pas
  exécutés contre les vrais CLI ; Grok CLI sans outils d'Orso (MCP non documenté pour un lancement isolé, demande en argument
  `-p`) ; Copilot garde ses outils de lecture intégrés ; Qwen/Copilot/Vibe : connexion détectée par le marqueur d'Orso ;
  « via le site » n'automatise pas la page (CGU d'OpenAI, xAI, Perplexity, DeepSeek : extraction automatisée interdite ou à
  vérifier ; AGENTS.md interdit tout contournement des conditions d'utilisation).
- Prochaine action : construire sur le Mac, choisir « ChatGPT (Codex) — à installer » dans le menu, se connecter avec le compte Go.
### 2026-12-23 — bulle à la taille du texte, effacement seul, état de la bulle pour le cerveau, autonomie (`fix/bulle-autonomie`)
- Agent/LLM : Claude (Opus), sous-agent. Plaintes de la nuit (version 0.83). Base : `origin/feat/moteur-swift` (8f95cf1).
- Bulle (`mac/bulle.swift`, non compilable sous Linux : relu à la main, à vérifier par la CI macOS) : la carte prend la hauteur
  de son texte (mesurée avec la même police) jusqu'à 70 % de l'écran, puis défile, fin visible ; largeur 380/440/520 selon
  la longueur ; la fenêtre suit chaque changement de taille (`HoteBulle.invalidateIntrinsicContentSize` → `ajusterBientot`,
  avant : `fittingSize` lu avant la mise à jour SwiftUI, texte coupé). Réponse et info effacées seules après
  `BulleAffichee.duree` (4 s + 60 ms/caractère, 45 s max ; avant : 600 s pour une longue réponse), fondu immédiat au passage
  d'une appli/vidéo en plein écran (fenêtre de l'appli au premier plan à la taille exacte d'un écran, via
  `CGWindowListCopyWindowInfo`, sans autorisation), ou sur « cache la bulle » (commande locale, sans IA ni carte). Clic = gardée
  (épingle), second clic = fermée ; souris dessus = prolongée (2 min max).
- Cerveau : `Voyant.bulleAffichee` (nouveau `BulleAffichee` dans `Contrats.swift`, relayé par `VoyantTelephones` et
  `BulleEtVoix`) ; l'état de la bulle juste avant la phrase est ajouté à chaque demande (`[Ta bulle] …`, textes bornés à 300
  caractères). Consigne : la bulle est exclue des captures, ne jamais dire qu'il ne la voit pas.
- Autonomie : plus de « Je peux refaire ça sans IA… dis « retiens » » (procédure sûre gardée en silence) ; `se_souvenir`
  applique directement (« C'est noté. ») sauf souvenir personnel sensible (`Memoire.SENSIBLE` : santé, religion, opinions,
  vie intime, famille, argent, adresse…) qui reste à valider. Une note appliquée d'office est marquée `auto: true` (champ JSON
  facultatif, absent sinon) : elle guide Orso mais n'entre pas dans `dites` (garde-fou anti-fuite inchangé). Consignes :
  « Sois autonome » (Netflix : choisir et lancer lui-même), ne demander que si vraiment ambigu ou risqué.
- Phrase coupée : `.enSuspens` lance déjà la partie claire et sûre (ouvrir l'appli/le site, `phraseEnSuspens`), la phrase
  recollée la retrouve en « déjà fait » ; « aller sur / allez sur » compris comme « va sur ».
- Tests : `BulleAutonomieTests` (14) + tests de procédure mis à jour ; suite Linux complète : 262 tests, 0 échec (6 sautés).
- Limites : rendu SwiftUI et détection plein écran non vérifiés sur un vrai Mac ; `Memoire.SENSIBLE` est une liste de mots
  (faux positifs = simple validation demandée).
- Prochaine action : construire sur macOS, vérifier sur le Mac (longue réponse, film plein écran, « cache la bulle »).

### 2026-12-22 — voix : écho d'Orso, accords, provisoires, session, « stop » prioritaire, vie privée des irritants (`migr/agent`)
- Agent/LLM : Claude (Opus), sous-agent. Correctifs d'une relecture indépendante, après fusion de `origin/feat/moteur-swift`.
- Écho : `Agent/Echo.swift` (nouveau, `EchoOrso`) garde 30 s de ce qu'Orso a dit à voix haute (toute voix : tout passe par
  `Pilote.prononcer`). `evenementVoix` jette ordre/provisoire/phrase en suspens qui en sont l'écho (irritant `echo`, longueur
  seulement) ; l'oreille (`Oreille.estEcho`, branché dans `MoteurOrso`) le jette AVANT tout recollage et avant « stop ».
  Règle : ≥ 2 mots, ≥ 70 % déjà dits, et ≥ 4 mots ou suite d'une même phrase d'Orso qui en couvre ≥ 60 % (« ouvre Safari »
  après « j'ouvre Safari ou Chrome ? » reste une demande). Micro sans traitement vocal : `SourdineMicro` dans la passerelle
  ignore le micro du Mac tant qu'Orso parle + 0,8 s (mesuré sur le son, +0,6 s de fin de phrase du détecteur), sauf « stop »
  (`Voyant.parle` ajouté, `PasserelleServeur.microSansTraitement`).
- « Continue, je t'écoute » n'est plus dit : indice `.pense("… je t'écoute")` dans la bulle.
- Accord : une phrase ni oui ni non redemande une fois (« Oui ou non ? »), la suivante vaut refus + précision comme avant ;
  « tais-toi »/« parle »/« où en es-tu » exemptés ; question et relance muettes après « tais-toi » (`voixPermise`).
- Provisoires : `.partiel(texte, fiable:)` ; action anticipée seulement si fiable (nom « Orso » ou empreinte de ta voix sur
  le provisoire) ; `precoce` vidé sur ignore, stop, fin de session, et au début de toute phrase finale (retours anticipés
  compris) ; un provisoire périmé pendant une attente n'est plus posé ; les provisoires ne touchent plus `paroleLe`.
- Session : `Attention.analyser(voixConnue:)` — empreinte apprise : seule ta voix reconnue ou le nom prolonge les 15 min.
- « stop » : la passerelle a une file d'événements séparée et ordonnée (le son continue d'être écouté) ; « stop » va
  directement au Pilote ; ce qui attendait avant lui est jeté ; une phrase encore en traitement au moment du « stop » n'est
  pas exécutée (`numeroArret`).
- Irritants : `ignoree` = raison + longueur (texte seulement en diagnostic) ; `abandon` sans la réponse ; caviardage oral
  « mot de passe / code / pin est X » (dans `caviarder`, donc aussi journal et mémoire) ; « oublie tout » efface irritants.jsonl.
- Tests : `CorrectifsVoixTests.swift` (13) + `PrecoceTests` mis à jour/complétés ; `swift test` Linux : 240 tests, 0 échec.
- Non vérifié sur Mac : `MoteurOrso.swift` (branchements) compile seulement sous macOS. Risques : seuils d'écho à observer
  dans les irritants `echo` ; « le code est dans le tiroir » est masqué (sur-caviardage assumé).

### 2026-12-22 — voix Piper UPMC à la place de la voix robotique (branche `migr/serveur`)
- Agent/LLM : Claude (Opus), sous-agent de la migration Swift. Détail : `docs/MIGRATION_SWIFT.md` (section « Voix d'Orso »).
- Nouveaux : `moteur/Sources/OrsoMoteur/Voix/*`, `scripts/espeak.sh`, `moteur/Tests/OrsoMoteurTests/VoixPiperTests.swift` ;
  modifiés : `Contrats.swift` (Voyant.taire / interrompre), `Agent/Pilote.swift`, `Agent/PiloteVoix.swift`,
  `Agent/PasserelleServeur.swift`, `Lancement/MoteurOrso.swift`, `Lancement/ModelesVoix.swift`, `scripts/construire.sh`.
- Tests : `swift test` 192 tests, 0 échec (2 ignorés, préexistants). Rien de compilé sur macOS ici : `VoixOrso.swift`
  (AVAudioEngine) et l'étape espeak de `construire.sh` sont à vérifier sur un vrai Mac.
### 2026-12-22 — bascule sur le moteur Swift, gestes sans la souris, menu Cerveau, flux iPhone vérifié (`migr/mac`)
- Gestes : plus de « vraie souris » forcée pour glisser ; accessibilité → événements à l'appli (effet vérifié) → vraie souris en dernier recours seulement si l'appli est devant, 3 s sans toucher la souris, arrêt si l'utilisateur la reprend, remise exacte. Jamais de fenêtre activée ou déplacée sous ses yeux.
- Bascule : Python, `app/` et `orso-reseau` retirés de l'app et de `construire.sh` ; `moteur_swift` supprimé ; repli : bulle + `orso.log` + 3 essais. `recette.sh` contrôle l'absence de Python.
- Menu « Cerveau » (protocole `ChoixDeCerveau`), flux iPhone testé de bout en bout avec la vraie page ; `souris`/`cible` rétablis.
- Tests Linux : 191, 0 échec (2 ignorés, modèles absents). Code macOS non compilé ici : à vérifier par la CI.
- Détail : `docs/PILOTAGE_MAC_SWIFT.md` (« Bascule »).

### 2026-12-22 — moteur Swift, étape 3 : pilotage du Mac (branche `migr/mac`)
- Objectif : porter `pilote_mac.py` (Machine, accessibilité, applis, captures) et `ecran.py` en Swift dans `moteur/Sources/OrsoMoteur/Mac/`, avec `MainsMac: Mains`, curseur d'Orso, voix `VoixMac`. Détail : `docs/PILOTAGE_MAC_SWIFT.md`.
- Décisions : Orso ne prend plus la souris (accessibilité → événements au pid → souris globale en dernier recours, remise en place) ; un curseur irisé par tâche ; pas de fenêtre ramenée devant si l'utilisateur est en plein écran ; Terminal n'est plus privé ; nouvelles étapes `choisir`, `augmenter`, `diminuer`, `valider`.
- Contrats : `ElementVue.focus/secret`, `Mains.danger` (défaut nil), points d'`ActionMac` en points écran.
- Tests : `swift test` sur Linux, 36 tests dont 25 nouveaux (MacLogiqueTests, EcranTexteTests), 0 échec (2 ignorés : modèles voix absents).
- Limites : le code macOS (`#if os(macOS)`) n'a pas encore été compilé (pas de Mac ici) ; comportement des événements au pid à vérifier appli par appli ; autorisation « enregistrer l'écran » souvent lue seulement au redémarrage de l'app.
- Suite : compiler sur Mac Intel et Apple Silicon, corriger, puis brancher `MainsMac` dans l'Agent et l'app.
### 2026-12-22 — moteur Swift, étape 2 : serveur local HTTP + WebSocket (branche `migr/serveur`)
- Agent/LLM : Claude (Opus), sous-agent de la migration Swift. Dossier `moteur/Sources/OrsoMoteur/Serveur/` + `moteur/Tests/OrsoMoteurTests/ServeurTests.swift`.
- Remplace aiohttp sans dépendance ; routes et protocoles portés de `app/pilote_mac.py` (`application`, `Pilote.websocket`, Siri, session, entendu, micro_app, raccourci) et `app/cerveau.py` (`mcp`). Détail : `docs/MIGRATION_SWIFT.md` (étape 2).
- Tests Linux (`swift test`) : 30 tests serveur (purs + bout en bout sur TCP local), tous verts ; interopérabilité vérifiée avec aiohttp et curl.
- Reste : implémenter `MoteurServeur` (Agent/) et `Filmeur` (Mac/), compiler/essayer `TransportNetwork.swift` sur un vrai Mac, brancher le réseau Tailscale sur `ServeurOrso.servir(_:locale: false)`. Aucun changement Python.
### 2026-12-22 — cerveaux : Apple, IA d'Apple par l'iPhone, choix du cerveau (branche `migr/cerveaux`)

- Fusion de `origin/feat/moteur-swift`, puis : Apple.swift aligné sur l'API FoundationModels actuelle (formes à
  fermeture), cerveau « IA d'Apple (iPhone) » par la page iPhone et un raccourci « OrsoIA » signé par le Mac
  (routes `/raccourci-ia`, `/ia/demande`, `/ia/reponse`, message `ia_pret`/`ia`), choix du cerveau à la voix et
  par le menu (`MoteurOrso.listeCerveaux/choisirCerveau`, `cerveaux.json` « choisi »), repli automatique annoncé.
- Tests : `swift test` → 194 tests, 0 échec (2 sautés : sons absents). Nouveaux : `CerveauxChoixTests`, `IPhoneIAServeurTests`.
- Non vérifié : compilation FoundationModels (SDK macOS 26 absent), raccourci OrsoIA sur un vrai iPhone, menu dans mac/main.swift (non branché).
- Détails et recette iPhone : `docs/CERVEAUX_SWIFT.md`.

### 2026-12-22 — moteur Swift : tous les cerveaux (branche `migr/cerveaux`)

- Objectif : cerveaux IA du moteur Swift derrière `Cerveau`, routeur sous politique de confidentialité.
- Fait : Claude Code (session vivante), Codex CLI, Gemini CLI, Antigravity CLI, API compatibles OpenAI (OpenAI, Mistral, xAI, DeepSeek, Groq, OpenRouter, Ollama, LM Studio, llama.cpp), Claude API, Gemini API, Apple FoundationModels, détection des capacités, coffre (trousseau), `RouteurCerveaux` + `PolitiqueDonnees` + `CerveauGarde`. Détails et état réel : `docs/CERVEAUX_SWIFT.md`.
- Tests : `swift test` → 32 tests, 0 échec (2 tests de l'oreille sautés : sons absents), dont 21 `CerveauxTests`.
- Limites : FoundationModels non compilé ici ; options Codex/Gemini/Antigravity à vérifier sur le Mac ; Gemini CLI ne sert plus les comptes grand public depuis le 18/06/2026.
- Suite : raccorder `RouteurCerveaux` au Pilote (Agent/) et la politique réelle ; essai sur le Mac.

### 2026-12-21 — blocages relevés dans les essais vocaux de l'utilisateur (journal)
- Phrases coupées par une pause (« Sur Netflix, je t'ai demandé… », « …que tu avances sur ») : silence de fin de phrase 0,55 → 0,8 s, et une phrase qui finit en suspens (de, que, sur, je t'ai demandé…) attend 2,5 s la suite puis les deux morceaux sont recollés (`phrase_inachevee`, `finir_phrase`).
- « Puis lance Netflix » → « introuvable sur ce Mac » : sites connus (`SITES` : Netflix, YouTube, Gmail…) ouverts dans le navigateur ; une appli qui n'existe pas sur le Mac n'est plus un ordre direct mais part à l'IA.
- « Peux-tu monter le son s'il te plaît » passait par Claude (4,9 s) : infinitifs et « un peu » reconnus par la voie rapide.
- « Je te parle » : réponse immédiate.
- Transcription encore fautive (« comédia-action », « plus réaliste » probablement « plus rapide ») : piste suivante = comparer en parallèle avec la dictée d'Apple hors ligne (disponible sur son Mac, demande l'autorisation « Reconnaissance vocale »).
- Tests : unitaires 13/13, e2e 74/74. Changement Python uniquement.
- Version d'essai 0.57 publiée et installée seule sur le Mac de l'utilisateur (tout au vert).
- **Coordination** : ChatGPT travaille en parallèle sur `feat/continuous-voice-v1` (PR #2, partie de `077213b`) qui touche aussi `app/oreille.py`, `app/pilote_mac.py`, `scripts/construire.sh`, `tests/test_oreille.py`. Mes changements postérieurs (silence 0,8 s dans `oreille.py`, `phrase_inachevee`, `SITES`, volume poli) sont sur `fix/ecoute-0.13` : à fusionner dans sa branche (ou l'inverse) avant toute publication, pour ne pas perdre l'un ou l'autre. Les constructions de sa PR échouent (52-54) et envoient des emails d'échec à l'utilisateur, qui n'en veut pas : relire avant de pousser.

### 2026-12-21 — interface refaite suite aux retours (« pas moderne, logo cheap, phrases superposées, Réglages à fermer »)
- Agent/LLM : Claude (Opus). Branche `fix/ecoute-0.13`.
- Logo : anneau de lumière irisé sur noir (style sobre), barre des menus = anneau en modèle. L'ourson brillant est abandonné (jugé « cheap »).
- Affichage : `mac/bulle.swift` réécrit en **pile de cartes façon notifications** (une carte par information : ce que tu dis, ce qu'il fait, sa réponse, chacune s'efface seule ; 3 au plus) + une carte d'état vivante avec orbe irisée animée par la voix. Le moteur précise la nature des messages (`sorte`: `toi`, `pense`). Position par défaut en haut à droite ; déplaçable, position gardée.
- Installation : fenêtre compacte qui ne montre **qu'une étape à la fois** ; Réglages Système, quand c'est Orso qui l'a ouvert, est **refermé automatiquement** dès que l'autorisation est donnée ; la fenêtre s'efface seule quand tout est prêt.
- Relecture indépendante (agent Sonnet) : aucune erreur de compilation. Tests : unitaires 13/13, e2e 74/74.
- Reste connu : branchement multi-cerveaux, qualité de transcription ; `bienvenue.swift` `!moteur` dans la condition de téléchargement de la voix est toujours faux (sans effet : modèles intégrés).

### 2026-12-21 — « il ne m'entend plus », interface modernisée, réponses immédiates
- Agent/LLM : Claude (Opus). Branche `fix/ecoute-0.13`.
- Cause trouvée dans le journal (`!etat`, `entendu_sans_nom`) : « Orsault, m'entends-tu ? » était bien reconnu comme le nom, mais rejeté par le filtre TIERS (« on parle de lui ») à cause de `m'` et du « ? » retiré avant le test. Corrigé (`m'a ` seulement ; question détectée sur la phrase brute ou par « -tu/-vous »). Tests ajoutés : `tests/test_oreille.py` (phrases réelles).
- Réponses immédiates sans IA (`reponse_immediate`) : présence (« tu m'entends ? »), merci, salut, ça va, qui es-tu.
- Interface : nouvelle icône (ourson de lumière avec ondes de voix, `mac/icone.png`, script de dessin hors dépôt), icône de barre des menus en modèle (`mac/barre*.png`), fenêtre d'installation en verre sombre avec cartes et barre de progression, bulle qui apparaît en fondu avec léger rebond et disparaît en fondu.
- Relecture : revue indépendante du diff Swift (agent Sonnet) avant construction : aucune erreur de compilation trouvée. Tests : unitaires 13/13, e2e 74/74.
- Livraison : par la mise à jour automatique (version d'essai publiée), sans écran.

### 2026-12-21 — mise à jour automatique vérifiée de bout en bout
- Agent/LLM : Claude (Opus). Branche `fix/ecoute-0.13`.
- 0.45 posée sans fenêtre (archive tar), mais la relance par le moteur a échoué (l'ancienne app 0.39 s'est fermée) : l'utilisateur l'a rouverte lui-même. Leçon : ne pas recréer ce montage ; désormais les mises à jour passent par `mac/miseajour.swift`.
- Preuve : essai-0.46 publiée (même commit que 0.45, recette OK) → `maj_maintenant` déposé → Orso 0.45 a téléchargé, vérifié la signature, remplacé l'app et s'est relancé en 0.46 (`maj.json` : version 0.46, à jour ; moteur relancé à 00:26 ; accessibilité, écran, IA, écoute : OK, `micro_bloque=false`). Aucune fenêtre ni changement d'écran.
- Premières mesures réelles (journal) : « tu m'entends » transcrit une fois « you m'entrap », une fois juste ; réponse de Claude en 2,8 à 4,5 s pour une simple question.
- Prochaine action : niveau rapide sans grand modèle pour les phrases simples, branchement du routeur multi-cerveaux, puis qualité de transcription.
- Règle ajoutée : ne pas lancer de construction sans relecture préalable du changement (l'utilisateur reçoit un email à chaque échec de GitHub Actions).

### 2026-12-20 — mise à jour automatique d'Orso
- Agent/LLM : Claude (Opus).
- Objectif : installer les nouvelles versions sur le Mac de l'utilisateur sans lui ni son écran (il n'est presque jamais devant ; un glisser-déposer en arrière-plan est ignoré par macOS).
- Fichiers : `mac/miseajour.swift` (nouveau), `mac/main.swift` (menu « Rechercher une mise à jour »), `scripts/construire.sh`, `.github/workflows/construire.yml` (entrée `publier`), `README.md`, cette note.
- Fonctionnement : Orso lit les versions publiées sur GitHub (dépôt public), télécharge le .dmg de sa puce, le monte en lecture seule, copie l'app dans `/Applications/.Orso-maj.app`, **refuse toute app qui ne satisfait pas l'exigence de signature d'Orso lui-même** (même certificat, même identifiant → autorisations macOS conservées), attend que la bulle soit au repos, puis un script remplace l'app et la rouvre. État dans `~/.pilote-mac/maj.json`.
- Canaux : stable (versions `v*`) par défaut ; essai (pré-versions `essai-0.N`, publiées par `workflow_dispatch` avec `publier=true`) si `~/.pilote-mac/canal_maj` contient `essai`. Vérification immédiate : créer `~/.pilote-mac/maj_maintenant`.
- Tests : voir l'entrée suivante une fois la mise à jour vérifiée de bout en bout sur le Mac de l'utilisateur (version A installée à la main, version B publiée, remplacement constaté).
- Limite : la première version contenant ce mécanisme doit être installée une fois. Règle de l'utilisateur : ne jamais changer ce qu'il regarde à l'écran (le 20/12, sortir Firefox du plein écran l'a dérangé). D'où la pose sans fenêtre : archive `Orso-0.N-<puce>.app.tar.gz` publiée avec chaque version d'essai, posée sur le disque à la place de l'ancienne app, puis le moteur (relancé) voit que la version du disque diffère de l'app en mémoire (`ORSO_VERSION_APP`) et sort en 76 : l'app se relance entière dans la nouvelle version (recette 4b).

### 2026-12-20 — écoute réparée, bulle native, fusion des branches
- Agent/LLM : Claude (Opus).
- Objectif : retrouver l'écoute qui marchait en 0.13 et traiter les retours de l'utilisateur sur 0.39.
- Commit et branche : `fix/ecoute-0.13` (voir `git log`), puis fusion de `feature/multi-brain-core` dans cette branche.
- Fichiers modifiés : `mac/ecoute.swift`, `mac/bulle.swift` (nouveau), `mac/main.swift`, `mac/bienvenue.swift`, `app/pilote_mac.py`, `app/oreille.py`, `app/assistant.py`, `scripts/construire.sh`, `scripts/recette.sh`, `.github/workflows/construire.yml`, `README.md`, cette note.
- Décisions :
  - Régression trouvée : 0.18 avait remplacé la chaîne vocale de 0.13 par la dictée d'Apple sans test avec la vraie voix. Retour à la chaîne de 0.13 (Parakeet local) ; dictée d'Apple seulement en essai (`~/.pilote-mac/ecoute_mode` = `apple`).
  - Cause du « micro bloqué » : `AVAudioConverter` rendait du silence absolu depuis les voies du traitement vocal d'Apple. Remplacé par la 1re voie lue directement, passe-bas 7,2 kHz puis 16 kHz ; repli automatique sans traitement vocal après 3 s de silence absolu.
  - Bulle : `mac/bulle.swift` (SwiftUI, verre dépoli, orbe animée par la voix, taille exacte du texte, déplaçable à la souris, position gardée, double-clic = retour). Le moteur lui envoie les messages de voyant.py en UDP local (`ORSO_VOYANT=app:8766`).
  - Écran gardé allumé par défaut (sinon verrouillage = plus aucune action possible à distance).
  - Modèles vocaux intégrés à l'app complète (plus de téléchargement), vérifiés par SHA-256 ; la construction échoue si Parakeet ne transcrit pas l'échantillon français.
  - Journal local : chaque ordre compris et le délai de la première réaction (`journal.log`), pour chiffrer erreurs et lenteur.
- Tests exécutés : CI Intel + Apple silicon (recette OK), tests e2e locaux 74/74, tests unitaires multi-cerveaux 10/10 après fusion.
- Résultats : sur le Mac de l'utilisateur, niveau micro réel et `micro_bloque=false` (0.39). Retours de l'utilisateur sur 0.39 : « un peu mieux » ; bulle trop petite, erreurs de transcription, lenteur, bulle non déplaçable (bulle traitée en 0.41).
- Limites / inconnues : reconnaissance de la vraie voix et de la vidéo en fond non mesurées ; lenteur non chiffrée ; 0.41 non installée (l'utilisateur était sur le Mac en plein écran).
- Prochaine action : installer 0.41, lire le journal après quelques ordres réels, puis brancher le routeur multi-cerveaux au cycle agent avec un niveau rapide (commande → action sans grand modèle) pour la latence.
- Dépendances ou conflits avec d'autres agents : `docs/ETAT_PROJET_ET_PASSATION_LLM.md` existait sur les deux branches ; version fusionnée ici (structure de ChatGPT + faits ci-dessus).

### 2026-12-19 — mémoire commune multi-LLM
- Objectif : étendre la demande de passation au projet ORSO entier, et pas seulement à l'application iPhone.
- Documents créés : `AGENTS.md` (règles globales) et `docs/ETAT_PROJET_ET_PASSATION_LLM.md` (mémoire commune et tableau des chantiers).
- Commit de création de `AGENTS.md` : `b08056de9b0d0d1721cc6a14cee54fe6e3c3a0d4`.
- Commit de création de la mémoire globale : `f89363b4711ba497d7c6ea3bcdea072af649d500`.
- Tests : aucun test logiciel exécuté ; modification documentaire uniquement.
- Prochaine action : auditer la CI en échec et cartographier le flux agent complet, puis consigner les preuves.

### 2026-12-21 — première tranche mains libres continue
- Agent/LLM : ChatGPT.
- Branche : `feat/continuous-voice-v1`, basée sur `077213b`.
- Objectif : supprimer la répétition du nom d'appel, raccourcir l'attente de fin de phrase et éviter les calculs vocaux inutiles sur le micro Mac.
- Changements : session portée à 3 minutes et prolongée à chaque échange ; commandes sans nom acceptant davantage de formulations naturelles ; phrases longues autorisées pendant une session ; commande explicite de fin d'écoute ; VAD avec 0,35 s de silence au lieu de 0,55 s ; empreinte vocale chargée à la demande ; profils vocaux Mac et téléphone séparés ; mesure du temps de transcription et du RTF dans le journal local ; texte de bienvenue corrigé.
- Fichiers : `app/oreille.py`, `app/pilote_mac.py`, `tests/test_oreille.py`, `mac/bienvenue.swift`.
- Tests : à exécuter en CI après commit ; aucun résultat déclaré à ce stade.
- Limites : Parakeet reste un moteur hors ligne, donc la transcription finale attend encore la fin de la phrase ; cette tranche améliore la logique d'écoute et supprime des calculs inutiles, mais ne prouve pas une activation à 300 ms ni une qualité parfaite. Une évaluation audio sur le vrai Mac reste indispensable.
- Prochaine étape : mesurer sur le Mac le délai de transcription et les taux de déclenchement ; ensuite comparer un détecteur de mot d'appel indépendant avant de remplacer le moteur ASR.

### 2026-12-21 — intégration du détecteur de réveil indépendant (modèle à entraîner)
- LiveKit WakeWord 2.2.0 est retenu pour un détecteur ONNX streaming local « Hey Orso », distinct de Parakeet. L'app charge `modeles/hey_orso.onnx` si présent ; sinon elle garde le repli de commandes naturelles/ASR.
- Entraînement préparé dans `.github/workflows/entrainer-reveil.yml` sur runner macOS Apple Silicon, avec évaluation et publication de la release `wakeword-hey-orso`.
- Secrets requis côté GitHub uniquement : `LIVEKIT_URL`, `LIVEKIT_API_KEY`, `LIVEKIT_API_SECRET`. Ils ne doivent jamais être collés dans le chat.
- Le build télécharge le modèle et vérifie son SHA-256 s'il est publié. Le seuil est lu depuis `hey_orso.threshold`. ONNX Runtime est versionné par architecture : 1.23.2 sur Intel x86_64, 1.27.0 sur Apple Silicon.
- Important : modèle non encore entraîné ni testé sur le microphone réel ; ne pas annoncer le réveil indépendant opérationnel avant la génération du modèle et les tests de faux déclenchements/latence.

### 2026-12-21 — Claude : fusion des branches ChatGPT + confidentialité P0-P3
- Agent/LLM : Claude.
- Objectif : intégrer `feat/continuous-voice-v1` et `docs/privacy-first-claude-brief` dans `fix/ecoute-0.13`, puis implémenter le cahier des charges privacy-first.
- Fusion : un seul conflit (`app/oreille.py`, silence de fin de phrase) : 0,6 s retenu (0,35 s coupait les phrases de l'utilisateur, 0,8 s ralentissait) ; les phrases en suspens restent recollées par le moteur.
- Fait : `app/confidentialite.py` (classes D0-D3, 3 modes, décision allow/deny/require_confirmation, droits délégués non élargissables, caviardage central du journal, diagnostic temporaire 48 h) ; barrière dans `Cerveau` (lancement et chaque envoi) et dans le moteur (accord par tâche, captures D3 avec accord distinct) ; routeur multi-cerveaux filtré avant routage (plus de repli distant silencieux, test ChatGPT adapté) ; coupure réelle du micro (menu + voix) ; ligne « Confidentialité » dans le menu ; workflow LiveKit : secrets limités aux étapes, refus si un audio est suivi.
- Décision de migration : une installation où l'étape « Claude » était validée passe en « Claude autorisé », texte seulement (D1, D2) ; nouvelle installation en Local strict. Le mode est annoncé dans la bulle au premier lancement.
- Audit : `docs/AUDIT_CONFIDENTIALITE.md` (matrice des flux, chemin Claude Code, restes).
- Tests : unitaires 33/33 (dont 14 confidentialité), e2e local 74/74 (harnais réglé en « Claude autorisé »).
- Limites : P5 iPhone non audité ; mode changeable à la voix seulement (pas encore dans la fenêtre de réglages) ; réveil « Hey Orso » toujours sans modèle entraîné ; routeur non branché (P4).
- Prochaine action : construire, laisser la mise à jour s'installer, vérifier `!etat` (mode, ia_permise) sur le Mac.

### 2026-12-23 — nom mal compris, voix enfin apprise, écoute sans mot d'appel
- Agent/LLM : Claude (sous-agent), branche `fix/nom-et-voix` (depuis `feat/moteur-swift`).
- Objectif : sur le Mac (v0.83) `!etat` donnait `voix_inscrite: false` (l'apprentissage exigeait « Orso … » ≥ 1,5 s, or le nom est transcrit « as », « os », « Or so », « Orsa », « Ours », « Or saute ») ; l'utilisateur veut parler sans dire « Orso » malgré la télé.
- Fichiers : `moteur/Sources/OrsoMoteur/{Texte,Attention,Oreille}.swift`, `Agent/{Pilote,PiloteVoix,PasserelleServeur,Irritants}.swift`, `Lancement/MoteurOrso.swift`, tests `NomEtVoixTests.swift` (+ tests existants ajustés), `Tests/sons/nom_voix/fabriquer.py`.
- Décisions :
  - Nom : variantes sûres (`prononciation` = « orso » : Or so, Orsa, Orsaud, Hors-so, Or ça) = le nom ; variantes faibles (`squeletteLarge` : Ours, Ourso, Or saute, Orsotte ; « as », « os ») acceptées seulement seules (→ « Oui ? » dans la bulle, sans voix) ou suivies d'une demande ; « as tu… » reste le verbe avoir ; « hors » seul n'est plus un nom sûr.
  - Conversation « de confiance » (`Attention.confiance`) : ouverte par le nom sûr ou le raccourci ⌘⌘. Seules ses phrases (≥ 1,2 s, qui s'adressent à Orso, Orso muet, pas ≥ 2 phrases de tiers en 30 s) deviennent candidates ; le Pilote confirme celles qui ont donné une action ou une réponse (`voixUtile`) ; apprises 20 s plus tard sauf « c'est pas moi / pas à toi » (`PAS_MOI`, `rejeterVoix`). 4 phrases cohérentes (plus grand groupe ≥ 0,48) inscrivent ; ensuite moyenne glissante (poids 0,1, seulement des phrases déjà proches). `voix_mac.json` écrit en 0600 atomique, progression (`en_cours`) gardée au redémarrage.
  - « Orso, apprends ma voix » (et le bouton de la page iPhone) : 3 phrases ≥ 0,8 s, cohérentes deux à deux (≥ 0,42), inscrites tout de suite ; rien n'est lancé pendant ; « stop » annule ; 2 min max.
  - Sans le nom, hors conversation : seule ta voix reconnue + phrase adressée passe (même « ouvre Netflix » de la télé ne passe plus) ; avant l'inscription, rien n'est lancé, noté `ignoree` « sans le nom, voix pas encore apprise ».
  - Irritants : `nom_mal_compris` (début proche du nom, phrase refusée), `pas_pour_moi`, `voix_inscription`, `voix_apprise`.
- Tests : `swift test` Linux, 277/277 verts (dont 29 nouveaux ; 6 sur vrai son Parakeet + CAM++ avec voix Piper Tom = « toi », Siwis = « télé » : variantes « Ours », « Or saute », « Or ça » reconnues, voix apprise en 4 phrases puis phrase sans nom acceptée et la même phrase de la télé ignorée, « c'est pas moi » bloque, télé dominante bloque, inscription en 3 phrases).
- Limites : sons de test non versionnés (`Tests/sons/` ignoré) : les régénérer avec `fabriquer.py` ; seuils mesurés sur voix de synthèse (même voix 0,46-0,80, voix différentes < 0,15), à confirmer sur la vraie voix ; « audio tiers dominant » déduit des phrases ignorées (crochet `Oreille.audioTiers` non branché sur le Mac) ; non construit ni testé sur macOS ici.
- Prochaine action : construire l'app, vérifier sur le Mac `!etat` → `voix_inscrite: true` après quelques échanges ou « Orso, apprends ma voix », puis relire les irritants `nom_mal_compris` à l'audit.

### Modèle d'entrée à copier
```markdown
### AAAA-MM-JJ — titre court
- Agent/LLM :
- Objectif :
- Commit et branche :
- Fichiers modifiés :
- Décisions :
- Tests exécutés :
- Résultats :
- Limites / inconnues :
- Prochaine action :
- Dépendances ou conflits avec d'autres agents :
```

## 10. Instructions de reprise pour tout nouveau LLM

Tu reprends le projet ORSO, pas uniquement le chantier iPhone.

1. Lis `AGENTS.md`, ce document, puis les notes spécialisées pertinentes.
2. Fais un audit Git et code avant de proposer des modifications.
3. Identifie les travaux récents des autres LLM et évite les conflits de fichiers.
4. Choisis une tâche délimitée, annonce le périmètre et les critères de test dans le suivi du projet.
5. Implémente réellement, ajoute les tests et vérifie les résultats.
6. Fais un commit unique et cohérent sur la branche de travail.
7. Mets à jour le journal global et les notes spécialisées dans ce même commit si possible.
8. Termine avec les SHA, fichiers, tests, résultats et points restant à faire.

Le but est que plusieurs LLM puissent **s'entraider et se relayer sur le même projet**, avec une mémoire commune vérifiable dans GitHub, plutôt que de travailler chacun dans une conversation isolée.
