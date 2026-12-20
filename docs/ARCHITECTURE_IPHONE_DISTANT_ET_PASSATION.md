# ORSO — compagnon iPhone, écran distant et reprise par un autre LLM

> Document de conception et de passation. Il décrit la cible et les décisions proposées ; il ne prétend pas que les fonctions non listées comme existantes sont déjà développées.

## Décision produit

L'iPhone doit pouvoir suivre et piloter ORSO depuis le même réseau **ou depuis Internet, où que se trouve l'utilisateur**. Le réseau local est une optimisation de latence, jamais une condition fonctionnelle.

L'expérience iPhone visée :
- afficher en direct l'écran du Mac ;
- montrer l'état d'ORSO et l'action en cours (raison lisible, outil, application/fenêtre ciblée, résultat, erreur) ;
- proposer pause, reprise et arrêt d'urgence ;
- permettre ensuite le pilotage tactile du Mac ;
- fournir, lorsque c'est utile et autorisé, les capacités locales de l'iPhone (Foundation Models, caméra, micro) au Mac.

Le Mac reste l'hôte qui exécute les actions macOS. L'iPhone est un compagnon/terminal distant et éventuellement un moteur de calcul déporté. Ne pas confondre miroir d'écran, contrôle distant et délégation IA : ce sont trois fonctions distinctes.

## Réseau : local et distant

### Choix de première version : réutiliser Tailscale

Le dépôt et le guide d'installation mentionnent déjà Tailscale sur l'iPhone, connecté au même compte que le Mac, avec appairage par QR code. Réutiliser cette infrastructure plutôt que créer immédiatement un serveur public ORSO.

- **Même LAN** : tenter une connexion directe sur le réseau local pour réduire la latence.
- **À distance** : utiliser l'adresse/identité Tailscale du Mac à travers le tailnet. Le téléphone peut être en 4G/5G ou sur un autre Wi-Fi.
- Tailscale tente une liaison WireGuard directe entre les appareils ; si les conditions réseau empêchent le direct, il peut relayer les paquets chiffrés via DERP. Le relais ne doit pas terminer le chiffrement applicatif.
- Ne pas exposer de port entrant sur la box et ne pas publier le flux vidéo sur un serveur tiers.
- Le Mac doit être allumé, connecté, ORSO lancé et autorisé à rester éveillé. Si le Mac est éteint, hors ligne ou si Tailscale est déconnecté, l'accès distant est impossible.
- Garder le QR code pour l'appairage initial, mais ne jamais considérer le QR seul comme une autorisation permanente : authentifier les deux appareils et permettre la révocation.

**À vérifier pendant l'implémentation :** le mécanisme exact d'appairage et de découverte actuellement présent dans l'application, la disponibilité du client Tailscale sur les versions iOS/macOS ciblées, les permissions et le comportement après veille/changement de réseau. Le README est une indication de configuration, pas une preuve de fonctionnement bout en bout.

### Transport du flux écran

Pour le prototype, privilégier une connexion persistante sur le tailnet et un protocole de streaming à faible latence. Deux options à mesurer avant de figer le choix :
1. WebRTC (vidéo H.264/HEVC, adaptation au débit, contrôle de congestion) ;
2. pipeline natif Apple avec ScreenCaptureKit + VideoToolbox côté Mac, décodage VideoToolbox côté iPhone et transport via Network.framework sur le tailnet.

Ne pas construire deux transports en parallèle. Faire un test de faisabilité et choisir celui qui donne la meilleure stabilité iOS/macOS et la meilleure latence.

Côté Mac :
- ScreenCaptureKit capture l'écran ou la fenêtre autorisée ;
- VideoToolbox encode le flux matériellement lorsque disponible ;
- transmettre aussi les événements structurés d'état ORSO, séparément de la vidéo.

Côté iPhone :
- décoder le flux et l'afficher dans une vue plein écran ;
- afficher un état de connexion (LAN direct / tailnet / indisponible), la latence et la qualité ;
- réduire automatiquement résolution/fréquence si le débit baisse ;
- suspendre proprement la vidéo lorsque l'app iOS passe en arrière-plan si les règles iOS l'imposent, puis reprendre au retour au premier plan.

Ne pas envoyer la vidéo à un LLM par défaut. La vidéo sert à l'affichage utilisateur ; les captures utiles à la compréhension de l'agent restent soumises à la politique de confidentialité et au consentement configurés dans ORSO.

## Contrôle distant du Mac

Le miroir d'écran est en lecture seule dans la première tranche. Le contrôle tactile vient ensuite :
- transmettre des commandes typées (clic, texte, touche, défilement), pas un flux arbitraire de gestes ;
- exécuter ces commandes par le moteur macOS déjà autorisé d'ORSO ;
- afficher une confirmation sur l'iPhone avant les actions sensibles ;
- conserver les mêmes garde-fous que le contrôle local : envoi, paiement, suppression, publication et actions irréversibles nécessitent une confirmation explicite ;
- bouton d'arrêt d'urgence toujours visible, qui annule les tâches en cours et bloque les nouvelles commandes distantes ;
- authentification forte de l'appareil, chiffrement, expiration de session, révocation et journal d'audit ;
- aucune commande distante si l'utilisateur n'a pas explicitement activé le contrôle distant.

## iPhone comme moteur IA complémentaire

Le compagnon iOS doit détecter les capacités réellement disponibles au runtime, et non déduire leur présence uniquement du modèle d'iPhone :
- disponibilité de Foundation Models ;
- modèle/variante et langues disponibles si l'API les expose ;
- App Intents et fonctions autorisées ;
- état batterie, réseau et disponibilité de l'application.

Le Mac peut envoyer une tâche bornée au compagnon ; l'iPhone renvoie résultat, statut, erreurs et métadonnées de capacité. Le téléphone ne doit pas recevoir automatiquement tout l'historique, tous les fichiers ou toutes les captures du Mac. Envoyer uniquement le contexte minimal nécessaire, avec consentement et règles de confidentialité.

Ne jamais extraire des identifiants privés Apple ni prétendre accéder au moteur interne de Siri. Foundation Models est une API d'application, pas un accès à la conversation privée de Siri. Prévoir un fallback si le téléphone est absent, verrouillé, en veille ou si le modèle n'est pas disponible.

## Architecture logicielle proposée

Séparer les responsabilités en composants avec contrats explicites :
1. **Pairing / identité** : identité du Mac, identité iPhone, approbation, révocation.
2. **Transport** : LAN direct ou tailnet, reconnexion, heartbeat, chiffrement et mesure réseau.
3. **Screen stream** : capture, encode, adaptation débit, decode, rendu.
4. **Agent events** : état de tâche, étape courante, outils, résultats, erreurs, demandes de confirmation.
5. **Remote control** : commandes typées, autorisations, confirmations, arrêt d'urgence.
6. **Device capability provider** : manifeste iPhone et exécution Foundation Models.
7. **Task context** : contexte structuré et portable entre LLM, sans chaîne de pensée privée.

Éviter un couplage du protocole distant à Claude Code ou à un fournisseur unique. Les événements doivent rester indépendants du moteur LLM.

Exemple de messages (schéma indicatif, à versionner) :
- `hello`: protocole, device_id, version app, capacités et état ;
- `session_state`: connected, transport, latency_ms, permissions ;
- `screen_config`: codec, width, height, fps, bitrate ;
- `agent_event`: task_id, phase, action_label, tool_name, status, timestamp ;
- `control_request`: request_id, typed_action, target, requires_confirmation ;
- `control_result`: request_id, status, result_summary ;
- `emergency_stop`: session_id, reason ;
- `capability_task` / `capability_result`: tâche bornée et résultat structuré.

Inclure `protocol_version`, identifiants de corrélation, limites de taille, validation stricte des messages et gestion des doublons.

## Sécurité et vie privée — exigences non négociables

- Pas de port public entrant sur le Mac.
- Pas de relais vidéo cloud propriétaire dans la première version.
- Chiffrement de transport Tailscale/WireGuard ; ajouter une identité applicative et une autorisation explicite par appareil.
- Le relais DERP éventuel transporte des paquets chiffrés ; ne pas y envoyer de vidéo en clair.
- Authentification, révocation et rotation des secrets ; aucun secret dans le dépôt, les logs ou les QR codes persistants.
- Ne jamais journaliser le contenu d'écran, mots de passe, presse-papiers ou frappes sensibles.
- L'écran miroir est privé : pas de capture ni d'enregistrement persistant par défaut.
- Le contrôle distant doit être désactivable instantanément depuis le Mac et l'iPhone.
- Les permissions macOS Screen Recording et Accessibility restent celles accordées à ORSO ; ne pas contourner les protections système.

## Plan de réalisation

### Étape 0 — audit avant codage
- Lire le parcours iPhone actuel, le QR code, Tailscale, le transport et les commandes vocales distantes.
- Identifier ce qui existe réellement dans `mac/`, `app/` et les éventuelles sources iOS.
- Vérifier les versions macOS/iOS minimum et le mécanisme de maintien éveillé déjà ajouté.
- Écrire les résultats et les tests existants avant de modifier le comportement.

### Étape 1 — état ORSO sur iPhone
- Connexion sécurisée via le tailnet existant.
- Afficher connexion, état agent, tâche, action, résultat, erreur et arrêt d'urgence.
- Pas encore de vidéo ni de commandes tactiles.
- Tester LAN, 4G/5G, changement Wi-Fi/4G, perte de réseau et reprise.

### Étape 2 — miroir d'écran distant
- Capture ScreenCaptureKit et transport vidéo choisi après prototype comparatif.
- Affichage iPhone avec adaptation du débit.
- Mesurer latence bout en bout, consommation CPU, batterie et stabilité sur LAN puis réseau mobile.
- Tests Mac Intel et Apple Silicon.

### Étape 3 — contrôle tactile sécurisé
- Commandes typées via les autorisations ORSO existantes.
- Confirmation des actions sensibles, arrêt d'urgence, révocation et tests d'abus.

### Étape 4 — moteur IA iPhone
- App native Swift avec Foundation Models si disponible.
- Tâches bornées et contexte minimal.
- Tests de fallback lorsque l'iPhone est indisponible.

## Critères d'acceptation

- Le même compagnon fonctionne en LAN et depuis un autre réseau via Tailscale.
- Aucune ouverture de port sur le routeur domestique.
- Le flux vidéo reste chiffré de bout en bout ; le relais éventuel ne voit pas le contenu.
- Le statut ORSO reste utilisable même si la vidéo est coupée.
- Déconnexion/reconnexion sans perdre l'état de la tâche.
- Le bouton d'arrêt arrête réellement les actions en cours et empêche les suivantes.
- Aucune action sensible ne peut être déclenchée sans confirmation explicite.
- Latence, fréquence, résolution, consommation et comportement en arrière-plan sont mesurés et consignés.
- Les tests sont exécutés et leurs résultats consignés ; ne jamais annoncer une fonction comme opérationnelle sur la seule base de ce document.

## État vérifié au moment de cette note

- `LISEZ-MOI.md` indique déjà une configuration Tailscale sur l'iPhone avec le même compte que le Mac et un QR code.
- `LISEZ-MOI.md` affirme que la liaison iPhone–Mac est chiffrée par Tailscale.
- `docs/ARCHITECTURE_MULTI_APPAREILS.md` décrit le compagnon iPhone comme moteur local déporté, mais précise que l'intégration Swift/iOS n'est pas encore réalisée.
- Le présent document est une conception et une passation, pas une preuve que le streaming vidéo ou le contrôle tactile existent.
- À la date de cette note, aucune validation bout en bout du miroir d'écran distant n'est consignée ici.

## Passation à un autre LLM — instructions de reprise

Tu reprends le dépôt ORSO. Lis ce document en entier, puis lis :
- `LISEZ-MOI.md` ;
- `docs/ARCHITECTURE_MULTI_APPAREILS.md` ;
- `docs/ARCHITECTURE_MULTI_CERVEAUX.md` ;
- `app/capacites.py` et ses tests ;
- le code actuel du parcours iPhone/Tailscale/QR code ;
- les sources Swift de capture d'écran et de contrôle macOS ;
- le workflow CI et les derniers résultats de tests.

Règles de reprise :
1. Commence par un audit factuel du code existant et de l'état Git ; ne suppose pas que la documentation correspond encore au code.
2. Ne touche jamais à `main` directement. Travaille sur `feature/multi-brain-core` ou une branche dédiée issue de celle-ci.
3. Regroupe les fichiers d'une même tranche dans un seul commit afin d'éviter plusieurs exécutions CI et notifications.
4. Avant toute modification, indique les fichiers concernés, le comportement actuel et le test qui prouvera le résultat.
5. Implémente une petite tranche verticale testable ; ne crée pas de faux écrans ou de fonctions simulées présentées comme terminées.
6. N'ajoute pas de serveur cloud, de port public, de dépendance payante ou de transfert de données personnelles sans nécessité démontrée.
7. Préserve le parcours Tailscale et vérifie son fonctionnement à distance avant d'ajouter un relais propriétaire.
8. Exécute les tests pertinents, récupère les logs en cas d'échec et consigne les résultats exacts. Ne déclare jamais « tests OK » sans preuve.
9. Mets à jour cette note et les documents de passation dans le même commit que les changements d'architecture.
10. Fournis à la fin : commit SHA, fichiers modifiés, tests réellement exécutés, résultats, limites restantes et prochaine tâche recommandée.

**Première tâche recommandée :** auditer le chemin iPhone existant et établir si le Mac est déjà joignable à distance par Tailscale depuis l'app compagnon. Ne pas commencer par développer un serveur de relais. Ensuite, réaliser un prototype minimal de flux d'écran sur le tailnet et mesurer sa latence.
