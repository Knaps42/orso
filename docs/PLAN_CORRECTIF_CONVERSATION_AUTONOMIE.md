# ORSO — plan correctif : conversation continue, écoute fiable et autonomie

**Branche d'audit :** `fix/ecoute-0.13`  
**Branche de ce document :** `docs/interaction-autonomy-corrective-plan`  
**Priorité :** P0 — fiabilité de l'interaction avant l'ajout de fonctionnalités  
**Objectif :** rapprocher l'expérience ORSO d'un assistant de bureau réellement conversationnel et autonome, en prenant Skydive comme référence fonctionnelle citée par le propriétaire du projet, sans prétendre reproduire son architecture.

Ce document est un constat technique et un cahier de correction. Il ne signifie pas que les corrections sont déjà implémentées.

---

## 1. Diagnostic exécutif

Les défauts signalés par l'utilisateur sont cohérents avec plusieurs choix d'architecture observés dans la branche auditée :

1. **Il faut répéter « Orso » trop souvent.** La détection du nom d'appel, l'ouverture de session et la continuité de conversation sont trop dépendantes de règles lexicales et de fenêtres temporelles. Le réveil dédié « Hey Orso » est optionnel et dépend de la présence d'un modèle entraîné.
2. **ORSO coupe les phrases.** L'ASR est configuré en reconnaissance hors-ligne par segments. Le VAD clôt un segment après 0,6 seconde de silence et limite la durée d'une prise à 20 secondes. La logique de recollage ne garantit pas qu'une phrase inachevée soit conservée jusqu'à son achèvement.
3. **ORSO perd le fil.** Chaque tâche appelle `self.cerveau.tuer()` en fin d'exécution. La tâche suivante recrée donc une session fournisseur. Une deque d'historique existe, mais elle n'est pas équivalente à une session conversationnelle durable et cohérente.
4. **ORSO est trop peu autonome.** La séparation entre commandes locales reconnues et demandes libres, les refus anticipés et les erreurs d'outils empêchent parfois de laisser l'agent analyser, planifier, agir, vérifier puis corriger.
5. **Les notifications sont trop éphémères et peu explicites.** Les cartes disparaissent rapidement, la pile est limitée et les libellés ne rendent pas toujours évident ce qu'ORSO a compris, ce qu'il fait, ce qui bloque et ce qu'il attend.

Le problème est systémique : écoute, segmentation audio, gestion des tours de parole, session du cerveau, mémoire, boucle d'outils et interface doivent être corrigées ensemble.

## 2. Constats vérifiables dans le code audité

### 2.1 Réveil et écoute continue

Fichier : `app/oreille.py`

- `Attention.accepter()` repose encore sur des règles lexicales telles que `ORDRE` et `ORDI` pour décider si une phrase sans nom d'appel doit être acceptée.
- La conversation continue dépend de l'état `continu` et de la session ouverte. Hors de ces fenêtres, une phrase naturelle peut être ignorée.
- Le détecteur `hey_orso.onnx` est chargé uniquement si le modèle est présent. En son absence, le système revient aux commandes vocales reconnues.
- L'ASR utilise `OfflineRecognizer.from_transducer`, donc une transcription par segment et non une reconnaissance véritablement incrémentale.
- Le VAD est configuré avec `min_silence_duration = 0.6` et `max_speech_duration = 20`. Ces seuils peuvent couper les pauses de réflexion ou les phrases longues.
- L'empreinte vocale et la voie micro Mac/iPhone ajoutent des branches de décision supplémentaires. Elles ne doivent pas empêcher une conversation déjà ouverte de se poursuivre.

**Effet utilisateur :** répétition du mot d'appel, phrases non prises en compte, fin de phrase perdue, sensation de devoir parler comme à un système de commandes.

### 2.2 Continuité du cerveau et mémoire

Fichier : `app/pilote_mac.py`, notamment `lancer()`, `premier_message()` et le bloc `finally`.

- Chaque tâche se termine par `await self.cerveau.tuer()`.
- La mémoire persistante est consultée via `self.memoire.contexte(consigne)`, mais le contexte est reconstruit à chaque tâche.
- L'historique `self.histoire` est une deque bornée ; elle ne garantit pas que les échanges pertinents soient transmis au cerveau suivant.
- Les corrections arrivant pendant une tâche sont traitées dans une boucle distincte. La transition entre réponse, interruption et nouvelle consigne doit être fiabilisée.
- Le projet possède plusieurs notions proches mais distinctes : tâche, session fournisseur, mémoire persistante, historique UI, suite de tâches. Leur contrat n'est pas assez clair.

**Effet utilisateur :** perte des références, répétition des consignes, oubli du sujet précédent après une action ou un changement de sujet.

### 2.3 Filtrage des demandes et autonomie

Fichier : `app/pilote_mac.py`, notamment `lire_ordres()`, `comprendre()`, `ordonner()` et `outil()`.

- Les commandes reconnues localement et les demandes libres suivent des chemins différents.
- Le filtrage lexical peut décider qu'une phrase n'est pas une commande avant qu'elle soit soumise au cerveau conversationnel.
- Les commandes directes ont une grammaire limitée ; les formulations naturelles ou composées peuvent échouer.
- La boucle d'outils doit être évaluée sur sa capacité à observer l'état réel, planifier plusieurs étapes, exécuter, vérifier le résultat et récupérer après une erreur.
- Les erreurs d'outils ne doivent pas se transformer en arrêt définitif si une autre voie sûre permet d'atteindre l'objectif.

**Effet utilisateur :** ORSO attend des formulations précises, s'arrête au premier obstacle et laisse trop souvent à l'utilisateur le soin de décomposer la tâche.

### 2.4 Notifications et retour d'état

Fichier : `mac/bulle.swift`.

Les durées observées dans la version auditée sont courtes : environ 3 à 3,5 secondes pour les cartes de reconnaissance/action, environ 5 secondes minimum pour une réponse et un plafond autour de 18 secondes pour les réponses longues. La pile est limitée à trois cartes.

**Effet utilisateur :** l'information disparaît avant lecture ; le statut, l'erreur, la demande d'autorisation et le résultat ne sont pas assez différenciés.

---

## 3. Spécification des corrections

### P0 — Fiabiliser l'écoute et ne plus exiger le nom d'appel à chaque phrase

Comportement attendu :

- Après un seul « Orso » ou « Hey Orso », ouvrir une session conversationnelle persistante.
- Tant que cette session est active, accepter les phrases naturelles sans exiger le nom d'appel ni une formulation de commande.
- Le mot d'appel sert à réveiller l'assistant, pas à authentifier chaque phrase.
- Ne pas confondre une phrase adressée à ORSO avec une commande système. Une question, une réflexion, une correction ou un changement de sujet doivent arriver au cerveau.
- Garder un mécanisme de fin de conversation clair : « Orso, tu peux dormir », bouton d'arrêt ou expiration configurable après une période d'inactivité réelle.
- Ajouter un indicateur visible et non ambigu : micro actif, session ouverte, écoute suspendue, traitement en cours.
- Le réveil doit fonctionner de manière fiable sans dépendre d'une transcription parfaite du nom d'appel. Le modèle dédié doit être livré, testé et calibré ; si absent, afficher clairement le mode de repli.
- Distinguer la détection du locuteur, le mot d'appel et l'autorisation d'accès. Une empreinte vocale ne doit pas être un filtre lexical caché.

Confidentialité impérative : wakeword, VAD, ASR et empreinte restent locaux par défaut. Aucun envoi audio au cloud. Aucun mode cloud ne doit être activé silencieusement.

### P0 — Ne plus couper les phrases

Comportement attendu :

- Passer à une reconnaissance incrémentale/streaming si elle est techniquement viable sur les Mac Intel et Apple Silicon ciblés, ou mettre en place une accumulation robuste des segments avec conservation des chevauchements.
- Ne jamais envoyer une transcription provisoire comme si elle était terminée.
- Détecter les fins de phrase linguistiques, les pauses de réflexion et les hésitations ; ne pas prendre une courte pause pour une fin de tour certaine.
- Si une phrase semble inachevée, attendre ou demander une clarification courte au lieu de transmettre une consigne tronquée.
- Gérer les phrases longues au-delà de 20 secondes sans perte ni coupure arbitraire.
- Conserver le début et la fin des segments ; éviter doublons, mots perdus et concaténations incorrectes.
- Permettre à l'utilisateur d'interrompre ORSO, mais ne jamais confondre une interruption d'ORSO avec une coupure de la phrase utilisateur.
- Ajouter un mécanisme de reprise : si la transcription est incertaine ou manifestement incomplète, ORSO doit pouvoir dire « Je crois que ta phrase a été coupée, continue » et reprendre sans redemander le mot d'appel.

Critères mesurables : taux de phrases tronquées, mots omis/dupliqués, délai de fin de tour, latence avant première réponse, performance par appareil et par voie micro.

### P0 — Une vraie conversation continue et une mémoire de session

Comportement attendu :

- Séparer explicitement **session conversationnelle**, **tâche en cours**, **historique d'affichage** et **mémoire persistante**.
- Ne pas détruire la session conversationnelle à chaque action terminée.
- Une action réussie ne doit pas mettre fin à la conversation.
- Conserver le sujet courant, les objectifs, les contraintes, les décisions prises, les résultats d'actions et les références utiles.
- Autoriser un changement de sujet puis un retour au sujet précédent.
- Comprendre les références naturelles : « reprends le premier point », « compare avec ce qu'on a vu », « non, je voulais dire l'autre fenêtre », « continue ».
- Lorsqu'une nouvelle tâche nécessite un contexte fournisseur, construire un résumé minimal et structuré à partir de la mémoire locale, puis appliquer la politique de confidentialité avant tout transfert.
- Ne jamais transmettre systématiquement tout l'historique, les captures anciennes, les secrets ou les données D3.
- Prévoir une commande explicite pour consulter, corriger et purger la mémoire.

Le maintien d'une session fournisseur ne doit pas être la seule solution : le système doit rester cohérent si Claude Code redémarre, si un autre cerveau prend le relais ou si le réseau est coupé.

### P0 — Accroître l'autonomie de l'agent

ORSO doit fonctionner en boucle agentique :

1. Comprendre l'objectif, les contraintes et le résultat attendu.
2. Inspecter le contexte utile : application active, fenêtre, fichiers ou état système autorisés.
3. Élaborer un plan interne et identifier les actions nécessaires.
4. Exécuter plusieurs actions sûres sans demander une validation à chaque étape.
5. Vérifier réellement les résultats après chaque étape importante.
6. Corriger les erreurs récupérables et choisir une autre voie si nécessaire.
7. Informer l'utilisateur du résultat, des limites et des actions non réalisées.

Principes :

- Ne pas demander à l'utilisateur de reformuler une demande déjà comprise.
- Ne pas demander confirmation pour chaque clic banal ou étape réversible.
- Demander une confirmation avant les actions sensibles, irréversibles, financières, destructrices, d'envoi/publication ou de partage de données.
- Si une permission manque, expliquer précisément laquelle et proposer une alternative sûre.
- Si un outil échoue, diagnostiquer puis réessayer raisonnablement ou changer de méthode ; ne pas boucler indéfiniment.
- Maintenir une progression visible et permettre l'interruption immédiate.
- Distinguer « terminé », « partiellement terminé », « bloqué » et « échec ».
- Ne jamais prétendre qu'une action a réussi sans vérification de son résultat.
- Les agents délégués héritent strictement des autorisations et de la politique de confidentialité de la tâche parente.

L'autonomie ne doit pas contourner les garde-fous. Le bon objectif est moins de confirmations inutiles, pas moins de sécurité.

### P1 — Notifications lisibles, persistantes et explicites

Comportement attendu :

- Reconnaissance de la demande : rester visible jusqu'à la prise en compte par le cerveau, puis être consultable dans l'historique.
- Action en cours : rester visible pendant l'action et être mise à jour, pas remplacée par une succession de cartes fugitives.
- Réponse/résultat : rester visible jusqu'à fermeture manuelle ou remplacement explicite ; aucune disparition automatique pendant la lecture.
- Demande d'autorisation : persistante jusqu'à réponse ou expiration clairement indiquée.
- Erreur/blocage : persistante jusqu'à acquittement ou résolution.
- Afficher un titre explicite et une phrase claire : « J'ai compris », « Je travaille », « J'ai terminé », « J'ai besoin de ton autorisation », « Je suis bloqué ».
- Afficher la prochaine étape et, en cas de blocage, la cause concrète.
- Ne pas tronquer silencieusement les réponses. Prévoir une vue développée pour les textes longs.
- Ajouter un historique consultable des notifications et résultats récents.
- Ne pas dépendre uniquement d'une couleur ou d'une icône pour exprimer un statut.
- Les notifications persistantes ne doivent pas masquer l'écran ni empêcher le contrôle de l'utilisateur.

### P1 — Interruptions et gestion des tours de parole

- L'utilisateur peut interrompre ORSO à tout moment.
- ORSO doit arrêter la parole immédiatement, sans perdre la consigne utilisateur qui suit.
- Une nouvelle consigne pendant une action doit être classée : interruption, correction, ajout ou tâche suivante.
- « Non, pas ça » doit corriger l'action en cours, pas ouvrir une tâche sans contexte.
- « Fais aussi… » doit compléter la tâche actuelle si cela reste cohérent.
- « Après, fais… » doit être ajouté à une file explicite et visible.
- Éviter les doubles exécutions lorsque l'ASR répète une phrase ou lorsqu'un événement est reçu deux fois.

---

## 4. Confidentialité : contraintes non négociables

Les corrections d'expérience ne doivent pas affaiblir le cahier des charges privacy-first :

- Local strict reste le mode par défaut.
- Aucun fallback cloud silencieux si le modèle local est absent, lent ou en erreur.
- Aucun audio brut, empreinte vocale, capture d'écran, presse-papiers, fichier privé ou secret envoyé au cloud par défaut.
- Toute demande cloud ponctuelle indique fournisseur, classes de données et finalité, puis exige un consentement explicite.
- Les autorisations sont limitées à la tâche et révocables.
- Les journaux ne contiennent pas de transcription privée, d'audio, de capture, de secret ou de prompt complet.
- Les résumés mémoire transmis au cloud sont minimisés et soumis à la politique.
- Les tests doivent instrumenter les clients réseau et prouver qu'aucun appel distant n'est émis en mode Local strict.

---

## 5. Plan d'implémentation recommandé

### Étape A — Mesurer avant de modifier

Produire un rapport de référence sur Intel et Apple Silicon :

- délai entre mot d'appel et ouverture de session ;
- taux de réveil manqué et faux réveils ;
- taux de phrases coupées, perdues ou dupliquées ;
- latence ASR et latence jusqu'à la première réponse ;
- taux de demandes naturelles rejetées avant le cerveau ;
- taux de réussite de tâches multi-étapes ;
- nombre de confirmations inutiles ;
- durée et lisibilité des notifications.

Fournir des journaux synthétiques ou anonymisés, sans conserver ni téléverser les enregistrements utilisateur.

### Étape B — Corriger l'écoute et le découpage

Livrer une session vocale continue, la conservation des segments, la gestion des phrases longues et des fins de tour. Ajouter des tests déterministes avec corpus audio synthétique et tests de régression des pauses, hésitations, interruptions et phrases longues.

### Étape C — Corriger la session et la mémoire

Définir les objets et contrats de session/tâche/mémoire. Supprimer la destruction systématique de la conversation à chaque fin de tâche, sans conserver une session fournisseur comme unique source de vérité. Ajouter des tests de références croisées, changements de sujet, corrections et reprise après redémarrage.

### Étape D — Renforcer l'autonomie

Mettre en place une boucle planifier → observer → agir → vérifier → récupérer. Définir les niveaux de risque et les seuils de confirmation. Ajouter des scénarios multi-étapes réels et reproductibles.

### Étape E — Refaire les retours d'état

Mettre en place les notifications persistantes, les statuts explicites, l'historique et les demandes d'autorisation qui ne disparaissent pas prématurément.

### Étape F — Validation globale

Aucune livraison n'est considérée terminée tant que les scénarios d'acceptation ci-dessous ne passent pas sur Mac Intel et Apple Silicon. Documenter les limites réelles et les différences entre appareils.

---

## 6. Tests d'acceptation obligatoires

### Écoute et phrase complète

1. Dire « Orso » une seule fois, puis tenir une conversation de plusieurs minutes sans répéter le nom à chaque phrase.
2. Poser une question, ajouter une précision, changer de sujet, revenir au sujet initial.
3. Faire une pause naturelle au milieu d'une phrase : ORSO ne doit pas envoyer une phrase tronquée.
4. Prononcer une phrase longue de plus de 20 secondes : aucun segment ne doit être perdu.
5. Interrompre ORSO pendant sa réponse puis donner une nouvelle consigne : la nouvelle consigne doit être comprise.
6. Tester micro Mac et micro iPhone, avec bruit ambiant raisonnable.
7. Vérifier que les phrases d'une tierce personne ne déclenchent pas une action sensible.

### Continuité et compréhension

8. Demander une tâche, puis dire « ajoute aussi… » sans répéter le contexte.
9. Changer de sujet, puis dire « revenons à ce qu'on disait avant ».
10. Corriger une interprétation : ORSO doit mettre à jour l'objectif sans repartir de zéro.
11. Redémarrer le cerveau fournisseur au milieu d'une session : le contexte utile doit être restauré depuis la mémoire locale.
12. Vérifier qu'aucun historique privé complet n'est transféré par défaut.

### Autonomie

13. Demander une tâche Mac multi-étapes formulée naturellement : ORSO doit planifier, exécuter et vérifier.
14. Introduire un obstacle récupérable : ORSO doit diagnostiquer et tenter une autre méthode sûre.
15. Vérifier qu'il ne demande pas une confirmation pour chaque action réversible et non sensible.
16. Vérifier qu'il demande confirmation pour les actions sensibles ou irréversibles.
17. Vérifier qu'il annonce précisément ce qui a échoué au lieu de prétendre avoir terminé.

### Notifications

18. Une réponse ne disparaît pas avant lecture.
19. Une demande d'autorisation reste visible jusqu'à réponse ou expiration annoncée.
20. Une erreur reste visible jusqu'à acquittement ou résolution.
21. Une tâche longue affiche son avancement et son état final.
22. L'utilisateur peut consulter les derniers échanges et résultats.

### Confidentialité

23. En Local strict, aucun appel réseau fournisseur n'est émis, y compris lors d'une erreur locale.
24. Aucun fallback distant silencieux.
25. Les données D3 restent bloquées par défaut.
26. Les agents délégués ne peuvent pas élargir les autorisations.
27. Les logs et rapports de crash ne révèlent aucun contenu privé.

---

## 7. Exigences de livraison à Claude

Avant de coder, lire `AGENTS.md` et `docs/CAHIER_DES_CHARGES_PRIVACY_FIRST.md`.

- Travailler sur une branche dédiée à partir de la branche de travail à jour ; ne pas toucher à `main`.
- Vérifier les commits et changements déjà présents avant toute modification. Ne pas écraser le travail existant.
- Commencer par reproduire les cinq défauts majeurs : répétition du mot d'appel, phrase coupée, perte de contexte, manque d'autonomie, notification fugace.
- Fournir les causes exactes, les tests de reproduction et les métriques initiales.
- Implémenter les corrections, pas seulement produire un rapport.
- Ne pas ajouter de fournisseur ou de fonctionnalité secondaire avant d'avoir stabilisé ces fondamentaux.
- Ajouter tests unitaires, tests d'intégration et scénarios de recette.
- Exécuter et rapporter les tests sur Intel et Apple Silicon ; ne pas déclarer un test passé s'il n'a pas été exécuté.
- Donner dans le compte rendu : branche, SHA, fichiers modifiés, comportements corrigés, tests exécutés et résultats, limites restantes, flux de données et destinations.
- Ne jamais déclarer ORSO « au niveau de Skydive » sans scénarios comparatifs reproductibles et résultats observés.

## 8. Définition du succès

L'utilisateur dit « Orso » une fois. ORSO reste disponible dans la conversation, comprend les phrases complètes, suit les références et les changements de sujet, agit de façon autonome sur les tâches autorisées, vérifie son travail et présente des retours clairs qui restent visibles. La confidentialité reste vérifiable et prioritaire.

**Priorité absolue : fiabilité de l'expérience quotidienne. Pas de nouvelle couche de fonctionnalités tant que ces critères ne sont pas atteints.**
