# Instructions générales pour les agents IA qui travaillent sur ORSO

Ce fichier s'applique à **tout le dépôt** et à toutes les tâches : architecture, code macOS, iPhone, voix, vision, multi-LLM, mémoire, sécurité, interface, packaging, tests, CI et documentation.

## Avant de commencer

1. Lire `docs/ETAT_PROJET_ET_PASSATION_LLM.md` en premier.
2. Lire les documents d'architecture pertinents et les fichiers réellement concernés.
3. Vérifier la branche, le dernier commit, l'état de travail et les derniers workflows GitHub.
4. Comparer la documentation au code : le code et les tests priment sur une description ancienne.
5. Consulter les décisions et travaux déjà réalisés par les autres agents pour éviter de refaire, contredire ou écraser leur travail.

## Travailler ensemble entre plusieurs LLM

- Traiter les notes de projet comme une mémoire commune persistante entre ChatGPT, Claude, Codex, Gemini, Grok, modèles locaux et tout autre agent autorisé.
- Ne jamais supposer qu'un autre LLM a accès à l'historique de cette conversation. Tout contexte nécessaire à la reprise doit être écrit dans le dépôt.
- Avant une tâche, lire les décisions, le journal des travaux et les tâches en cours. Si un autre agent travaille déjà sur les mêmes fichiers, coordonner ou choisir un périmètre indépendant.
- Après une tâche, mettre à jour la note globale et les documents spécialisés concernés dans le même commit que le code.
- Enregistrer les décisions, leur justification factuelle, les alternatives écartées, les dépendances, les risques, les tests et les prochaines étapes.
- Les agents peuvent se demander mutuellement une revue, une analyse ou un test via les outils de collaboration disponibles ; ne pas prétendre qu'une revue a eu lieu sans résultat consigné.
- Partager un **état de tâche structuré** : objectif, contraintes, faits vérifiés, décisions, fichiers touchés, commandes/tests exécutés, résultats, erreurs, prochaine action. Ne jamais demander ni transmettre la chaîne de pensée privée d'un modèle.

## Règles Git et CI

- Ne jamais travailler directement sur `main`. Utiliser `feature/multi-brain-core` ou une branche de travail dédiée.
- Avant de modifier, vérifier le HEAD de la branche et les changements récents pour éviter les mises à jour concurrentes.
- Regrouper tous les fichiers d'une même tranche cohérente dans **un seul commit**. Éviter un commit par fichier : cela déclenche inutilement les workflows et notifications.
- Ne jamais écraser le travail d'un autre agent. En cas de divergence, récupérer les changements et résoudre proprement.
- Vérifier le diff avant commit ; ne pas inclure de secrets, données personnelles, caches, binaires ou fichiers générés inutiles.
- Exécuter les tests ciblés, puis les tests de non-régression pertinents. Vérifier le résultat des workflows GitHub.
- En cas d'échec CI, récupérer les logs et identifier la cause avant de déclarer le travail terminé. Ne jamais affirmer qu'un test ou un build a réussi sans preuve.
- Ne pas désactiver silencieusement des contrôles CI pour faire disparaître des erreurs ou des notifications.

## Documentation obligatoire après chaque tranche

Mettre à jour `docs/ETAT_PROJET_ET_PASSATION_LLM.md` avec :
- date et commit ;
- objectif et résultat réel ;
- fichiers créés/modifiés ;
- décisions prises et raisons ;
- tests réellement exécutés et résultats exacts ;
- échecs, limites et éléments non vérifiés ;
- tâche suivante et éventuels conflits/dépendances.

Mettre à jour les documents spécialisés concernés. Garder cette note globale courte, factuelle et navigable ; placer les détails techniques dans les documents dédiés.

## Exigences de qualité

- Pas de fonctionnalités fictives, de stubs présentés comme terminés, ni de promesses sans preuve.
- Préserver les comportements existants et ajouter des tests de non-régression.
- Préserver les garde-fous de confirmation pour les actions sensibles.
- API payantes désactivées par défaut, coût explicite et plafonds configurables.
- Ne jamais contourner OAuth, abonnements, quotas ou conditions d'utilisation des fournisseurs ; utiliser les clients officiels dans les limites autorisées.
- Ne jamais exposer de secrets, mots de passe, tokens ou données privées dans le dépôt ou les logs.
- Privilégier les protocoles et contrats indépendants des fournisseurs pour que les LLM puissent être remplacés.
- Toute capacité doit annoncer ses limites et sa disponibilité réelle ; ne pas déduire une capacité d'un simple nom d'appareil ou de modèle.

## Compte rendu final obligatoire

À la fin de chaque intervention, indiquer brièvement :
1. commit SHA et branche ;
2. fichiers modifiés ;
3. comportement effectivement obtenu ;
4. tests exécutés et résultats ;
5. points non résolus ;
6. prochaine tâche recommandée.

Ne pas laisser une autre IA deviner ce qui a été fait ou ce qui reste à faire.
