# Instructions générales pour les agents IA qui travaillent sur ORSO

Ce fichier s'applique à tout le dépôt et à toutes les tâches : architecture, code macOS/iPhone, voix, vision, multi-LLM, mémoire, sécurité, interface, packaging, tests et CI.

## Avant de commencer
1. Lire `docs/ETAT_PROJET_ET_PASSATION_LLM.md`.
2. Lire les architectures et fichiers réellement concernés.
3. Vérifier branche, HEAD, PR, état du code et workflows récents.
4. Le code et les tests priment sur la documentation ancienne.
5. Consulter les travaux concurrents pour ne pas les écraser.
6. Pour toute tâche touchant aux données, lire `docs/CAHIER_DES_CHARGES_PRIVACY_FIRST.md`. La confidentialité prime sur qualité, latence, coût et commodité.

## Coopération entre LLM
- Le dépôt est la mémoire commune ; aucun agent ne présume avoir accès aux conversations des autres.
- Partager un état structuré : objectif, contraintes, faits, décisions, avancement, outils/résultats, fichiers, tests et suite.
- Ne jamais partager ni demander une chaîne de pensée privée.
- Une revue n'est déclarée faite que si son résultat est consigné.

## Règles Git et CI
- Ne jamais travailler directement sur `main`.
- Vérifier le HEAD avant modification et ne jamais écraser un travail concurrent.
- Regrouper une tranche cohérente dans un seul commit (code + tests + docs).
- Ne pas inclure secrets, données personnelles, caches ou binaires inutiles.
- Exécuter tests ciblés et non-régression ; vérifier les résultats CI.
- Ne jamais prétendre qu'un test/build passe sans preuve ; récupérer les logs en cas d'échec.

## Confidentialité — priorité absolue
- Appliquer `docs/CAHIER_DES_CHARGES_PRIVACY_FIRST.md`.
- Mode Local strict par défaut ; aucun fallback cloud silencieux.
- Tout transfert externe passe par une politique centrale, est minimisé, identifié et autorisé.
- Un CLI exécuté localement n'est pas nécessairement une inférence locale : identifier le véritable destinataire des prompts.
- Ne jamais transmettre audio brut, empreinte vocale, capture, presse-papiers, fichiers privés ou secrets au cloud par défaut.
- Secrets dans Keychain ou GitHub Actions Secrets ; ne jamais les demander dans le chat, issues ou commits.
- Logs et exceptions sans contenu privé ni credentials.
- Toute délégation hérite des autorisations du parent et ne peut les élargir.
- Si le mode interdit une capacité, la bloquer et expliquer la limite au lieu de contourner la règle.

## Documentation après chaque tranche
Mettre à jour `docs/ETAT_PROJET_ET_PASSATION_LLM.md` dans le même commit : date/SHA, objectif, fichiers, décisions, tests/résultats, limites et prochaine tâche. Mettre à jour les documents spécialisés concernés.

## Qualité
- Pas de stubs présentés comme terminés ni de promesses sans preuve.
- Préserver les comportements existants et garde-fous de confirmation.
- API payantes désactivées par défaut, coût explicite et plafonds configurables.
- Aucun contournement OAuth, abonnement, quota ou conditions d'utilisation.
- Contrats indépendants des fournisseurs ; disponibilité réelle explicitement annoncée.

## Compte rendu final obligatoire
Indiquer branche/SHA, fichiers, comportement obtenu, tests/résultats, points non résolus et prochaine tâche.