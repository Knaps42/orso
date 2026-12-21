# ORSO — cahier des charges d'implémentation privacy-first

**Statut : spécification à implémenter.** Ce document ne prouve pas que les protections existent déjà. Le code et les tests priment. La confidentialité est une contrainte bloquante, pas un score que la qualité du modèle ou la latence peut compenser.

## Mission de Claude

Auditer puis implémenter les protections réelles dans ORSO. Ne pas se limiter à la documentation.

1. Lire `AGENTS.md`, `docs/ETAT_PROJET_ET_PASSATION_LLM.md`, les architectures multi-cerveaux et multi-appareils, puis ce document.
2. Vérifier HEAD, branches, PR, CI et travaux concurrents. Ne jamais modifier `main`.
3. Cartographier tous les flux : micro/audio, mot d'activation, VAD, transcription, empreinte vocale, TTS, captures écran/OCR/accessibilité, presse-papiers, fichiers, prompts/réponses, mémoire, logs/crash reports, mises à jour, iPhone/Tailscale, LiveKit, Claude Code, API et outils.
4. Pour chaque flux, identifier source, destination réelle, contenu, déclencheur, rétention, chiffrement, fournisseur, consentement et possibilité de désactivation.
5. Livrer d'abord l'audit des écarts et risques, puis implémenter par petites tranches testées. Ne pas casser la voix ni le pilotage Mac.
6. Consigner preuves, fichiers, tests, limites et prochaines étapes dans le journal global.

**Ne demande jamais à l'utilisateur de coller un secret, token, cookie, mot de passe, credential ou donnée personnelle dans un chat, une issue ou un commit.** Utiliser Keychain macOS ou GitHub Actions Secrets selon le cas.

## Principe central : local-first, sans transfert implicite

ORSO doit rester utilisable en local. Aucune donnée ne quitte l'appareil sans nécessité, destination connue, minimisation et autorisation explicite. Si la capacité locale manque, ORSO doit l'indiquer. Aucun basculement silencieux vers le cloud.

Attention à la distinction essentielle : **Claude Code exécuté dans un terminal local n'est pas une inférence locale** lorsque ses prompts sont envoyés à Anthropic. Même règle pour Codex CLI et les autres clients d'agents distants. L'interface doit identifier le vrai destinataire des données.

## Classification obligatoire

- **D0 Public** : documentation et données publiques.
- **D1 Opérationnel** : état d'une tâche, nom d'outil, métriques techniques agrégées.
- **D2 Personnel** : conversations, transcriptions, chemins de fichiers, contexte de travail.
- **D3 Sensible** : audio brut, empreinte vocale, captures écran, presse-papiers, fichiers privés, secrets, données financières/médicales.

Chaque fournisseur, outil et connecteur doit déclarer les classes qu'il reçoit et transmet. D3 est interdit vers le cloud par défaut. Les secrets/credentials ne doivent jamais entrer dans le contexte d'un LLM.

## Modes de confidentialité

Implémenter trois modes visibles, persistants et appliqués partout :

1. **Local strict — défaut** : modèles et outils locaux uniquement ; aucun CLI cloud, API distante, transcription/TTS distant ou télémétrie de contenu. Si indisponible localement, expliquer et s'arrêter ; pas de fallback distant.
2. **Cloud ponctuel** : autorisation pour une tâche précise, après affichage du fournisseur, des catégories de données envoyées et de la finalité.
3. **Cloud autorisé** : fournisseurs activés explicitement dans les réglages, avec catégories permises et budget. D3 reste bloqué sauf consentement distinct et spécifique si un cas d'usage est ultérieurement justifié.

La confidentialité est un **filtre bloquant** avant le routage, pas une préférence pondérée. Une délégation hérite des droits du parent et ne peut jamais les élargir.

## Règles par domaine

### Voix
- Wakeword, VAD, ASR, empreinte vocale et TTS locaux par défaut.
- « Hey Orso » doit être détecté localement via ONNX. LiveKit ne doit intervenir que pour l'entraînement, jamais dans l'écoute quotidienne.
- L'entraînement LiveKit utilise uniquement des voix synthétiques. Aucun enregistrement, audio, empreinte ou conversation de l'utilisateur ne doit être téléversé.
- Vérifier les permissions du workflow GitHub, la portée des secrets, les logs et artifacts. Publier seulement le modèle et les métriques strictement nécessaires.
- Aucun audio brut ou empreinte vocale dans logs, crash reports, analytics ou synchronisation.
- L'arrêt d'écoute doit couper effectivement le micro, les buffers et le détecteur, pas seulement fermer la session LLM.

### Écran, fichiers et outils Mac
- Capture écran, OCR, accessibilité, presse-papiers et lecture de fichiers sont des capacités distinctes.
- Ne jamais transmettre écran complet, presse-papiers ou fichier privé au cloud par défaut.
- Préférer extraction locale et partage du strict minimum utile.
- Pas de journalisation des frappes, du presse-papiers ou des contenus de fichiers.
- Actions sensibles avec confirmation. Contrôle distant désactivé par défaut, révocable immédiatement.

### Multi-LLM et agent
- Créer une passerelle unique de politique de données pour tous les fournisseurs. Aucun appel réseau métier ne doit contourner cette passerelle.
- Chaque requête déclare fournisseur/modèle, local ou distant, classes de données, finalité, coût si connu et ID de tâche.
- Distinguer clients CLI locaux et inférence réellement locale.
- Le contexte inter-agent est une fiche structurée minimale (objectif, contraintes, fichiers utiles, décisions, résultats), jamais l'historique intégral, les secrets ou la chaîne de pensée privée.
- Les abonnements/identifiants restent gérés par les clients officiels. Aucun contournement OAuth, quotas ou conditions d'utilisation.

### Secrets, stockage et logs
- Secrets locaux dans Keychain ; secrets CI dans GitHub Actions Secrets. Jamais en clair dans config, arguments, URL, exceptions, logs ou artifacts.
- Examiner les données D2/D3 persistées, permissions, chiffrement au repos, rétention et purge.
- Ne pas synchroniser D2/D3 Mac-iPhone sans opt-in distinct.
- Logs locaux limités aux événements techniques, durées, codes d'erreur et identifiants de corrélation. Pas d'audio, transcription complète, capture, presse-papiers, fichiers, prompts/réponses ou credentials par défaut.
- Redaction centralisée appliquée aussi aux exceptions et crash reports.
- Diagnostic temporaire seulement sur activation explicite, avec données collectées clairement affichées et expiration automatique.
- Télémétrie hors appareil désactivée par défaut.

### iPhone et réseau
- Réutiliser Tailscale/WireGuard ; pas de port public, serveur cloud ou relais ORSO ajouté sans justification et décision.
- Authentifier les appareils indépendamment du QR initial ; révocation, expiration et arrêt d'urgence.
- Le relais éventuel ne termine pas le chiffrement applicatif.
- Miroir d'écran sans archivage persistant par défaut ; l'iPhone reçoit uniquement le contexte minimal autorisé.

## Architecture technique à viser

Après audit, définir des contrats simples et indépendants des fournisseurs, par exemple :
- `DataClassification`, `PrivacyMode`, `PrivacyPolicy` ;
- déclaration de capacités/destinations pour fournisseurs et outils ;
- `DataTransferRequest` avec décision `allow | deny | require_confirmation` ;
- redactor central pour logs, erreurs et contexte agent ;
- audit local minimal sans contenu privé.

Réutiliser les conventions du dépôt si elles sont meilleures. Éviter l'abstraction excessive. La politique doit protéger les chemins existants, pas seulement les futurs connecteurs.

## Ordre des travaux

**P0 — Audit réel des flux.** Cartographier les destinations et appels actuels. Inspecter en priorité `app/cerveau.py`, `app/assistant.py`, `app/multi_cerveaux.py`, `app/oreille.py`, Swift, logs, workflows, mise à jour, Tailscale et parcours iPhone. Relever les données effectivement envoyées à Anthropic via Claude Code et les éventuels autres fournisseurs.

**P1 — Barrière exécutable.** Mode Local strict par défaut ; politique centralisée sur tous les chemins réseau existants ; aucun fallback cloud. Refus avant émission réseau.

**P2 — Minimisation/redaction.** Nettoyer logs, erreurs, exceptions et contexte inter-agents ; tests avec faux tokens, chemins personnels, transcriptions et contenus presse-papiers.

**P3 — Contrôles utilisateur.** Modes visibles, consentement ponctuel, fournisseurs autorisés, révocation, arrêt micro/écran, rétention et purge.

**P4 — Multi-cerveaux sous politique.** Raccorder le routeur au cycle réel seulement après contrat outils/permissions/confirmations. Priorité locale en mode strict.

**P5 — iPhone et accès distant.** Auditer puis sécuriser les flux distants selon cette politique. Ne pas commencer par un serveur cloud.

## Tests d'acceptation bloquants

Ajouter des tests unitaires, intégration et non-régression prouvant :

1. Local strict n'émet aucun appel réseau fournisseur, y compris si le modèle local est absent ou en erreur.
2. Aucun fallback distant silencieux.
3. D3 vers cloud refusé par défaut.
4. Cloud ponctuel sans consentement explicite bloqué.
5. Agent délégué incapable d'élargir les droits.
6. Secrets d'environnement absents des prompts.
7. Logs, erreurs et exceptions sans audio, transcription, captures, presse-papiers, contenu de fichiers ou secrets.
8. Workflow LiveKit n'accède à aucun enregistrement utilisateur.
9. Arrêt micro coupe effectivement capture et wakeword.
10. Confirmation des actions sensibles préservée ; contrôle distant désactivé par défaut.
11. Révocation d'un appareil bloque les connexions suivantes.
12. Tests existants voix, pilotage, routeur et recette toujours verts Intel et Apple Silicon.

Les tests réseau doivent utiliser des clients factices instrumentés et prouver qu'aucune requête n'a été émise. Tester seulement une valeur de réglage ne suffit pas.

## Contraintes Git et qualité

- Ne jamais modifier `main`. Branche dédiée et commit cohérent par tranche.
- Vérifier HEAD et travaux concurrents avant modification ; ne jamais écraser le travail d'un autre agent.
- Code, tests et documentation dans le même commit.
- Pas de dépendance cloud supplémentaire sans nécessité démontrée.
- Pas de télémétrie cachée, de transfert implicite ou de fallback silencieux.
- Pas de refonte esthétique hors périmètre.
- Ne jamais annoncer « privé », « local » ou « sécurisé » sans preuve de code et tests.
- Si un critère est impossible, expliquer précisément pourquoi et proposer une alternative locale.

## Première livraison attendue de Claude

Commencer par la matrice des flux réels et l'analyse du chemin Claude Code (quelles données partent chez Anthropic, dans quelles conditions, avec quelles options de compte/service). Ensuite proposer les points d'application de la politique et implémenter P1 avec tests anti-réseau. Ne pas commencer par ajouter des fournisseurs.

Compte rendu à chaque tranche : branche/SHA, fichiers, destinations externes, catégories de données transmises et conditions, tests réellement exécutés, risques résiduels, prochaine tâche.

**Critère principal : ORSO ne transmet aucune donnée privée à un service distant sans autorisation explicite, limitée et compréhensible par l'utilisateur.**
