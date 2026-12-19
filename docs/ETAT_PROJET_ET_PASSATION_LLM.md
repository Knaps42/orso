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

Branche de travail utilisée : `feature/multi-brain-core`

Ne jamais modifier `main` directement. Vérifier le HEAD de la branche avant toute intervention.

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

## 5. CI, notifications et discipline des commits

Des commits précédents ont déclenché plusieurs workflows GitHub en peu de temps, avec des tests en échec et des notifications répétées.

Éléments consignés lors de l'intervention précédente :
- plusieurs runs liés à des commits de la tranche capacités ont échoué au job `tests` ;
- le job Mac a été ignoré car dépendant du job tests ;
- les logs détaillés n'ont pas été récupérés à ce moment-là ; la cause précise de l'échec n'est donc pas établie ;
- un changement du workflow a désactivé le déclenchement sur push de `feature/multi-brain-core`, tout en gardant les déclencheurs main et pull request.

Ces éléments doivent être revalidés sur GitHub avant d'en tirer une conclusion actuelle. Le correctif de déclencheur ne signifie pas que les tests sont réparés. Ne pas supprimer d'autres contrôles CI sans décision documentée.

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
| P0 | Fiabilité CI | Récupérer les logs des runs en échec, reproduire les tests et corriger la cause. | Échec historique non diagnostiqué. |
| P0 | Audit du flux agent | Cartographier la boucle complète assistant → cerveau → outils → résultat → voix/UI. | Couplage Claude à examiner. |
| P1 | Multi-cerveaux | Définir le contrat agent/outils commun et brancher progressivement le routeur au cycle réel. | Prototype autonome. |
| P1 | Connexion iPhone | Vérifier le parcours Tailscale/QR existant depuis LAN puis réseau mobile. | Documenté, pas validé bout en bout ici. |
| P1 | État ORSO sur iPhone | Faire remonter état de tâche, événements, erreurs et arrêt d'urgence. | À auditer/implémenter. |
| P2 | Miroir d'écran | Prototype ScreenCaptureKit + transport sur tailnet, mesurer latence et stabilité. | Non démontré. |
| P2 | Contrôle distant | Commandes typées, permissions, confirmation et arrêt d'urgence. | Non démontré bout en bout. |
| P2 | Compagnon IA iOS | App native, détection runtime Foundation Models et tâche bornée. | Architecture seulement. |
| P3 | Voix temps réel multi-moteurs | Séparer audio streaming/TTS/VAD des agents CLI et tester le barge-in. | À auditer. |
| P3 | Revue sécurité | Menaces, secrets, logs, permissions, sessions distantes et données personnelles. | À formaliser et tester. |

## 9. Journal de travail — à compléter par chaque agent

Ajouter une entrée récente en haut à chaque tranche. Ne pas effacer les entrées précédentes.

### 2026-12-19 — mémoire commune multi-LLM
- Objectif : étendre la demande de passation au projet ORSO entier, et pas seulement à l'application iPhone.
- Documents créés : `AGENTS.md` (règles globales) et `docs/ETAT_PROJET_ET_PASSATION_LLM.md` (mémoire commune et tableau des chantiers).
- Commit de création de `AGENTS.md` : `b08056de9b0d0d1721cc6a14cee54fe6e3c3a0d4`.
- Commit de création de la mémoire globale : `f89363b4711ba497d7c6ea3bcdea072af649d500`.
- Tests : aucun test logiciel exécuté ; modification documentaire uniquement.
- Prochaine action : auditer la CI en échec et cartographier le flux agent complet, puis consigner les preuves.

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
