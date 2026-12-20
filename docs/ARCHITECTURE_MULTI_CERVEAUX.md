# Architecture multi-cerveaux — première tranche

## Ce qui est ajouté

- `app/multi_cerveaux.py` : interface commune, connecteur Ollama local, connecteur API compatible OpenAI, routage et basculement avant émission.
- `tests/test_multi_cerveaux.py` : tests du choix gratuit, du fallback, de l'absence de fournisseur et de la sérialisation.
- Aucun secret n'est stocké dans le dépôt ; les clés distantes sont lues depuis l'environnement.

## Mode gratuit

1. Installer Ollama depuis https://ollama.com.
2. Télécharger un modèle adapté à la mémoire du Mac, par exemple `ollama pull qwen2.5:7b` (7B peut être trop lourd sur un Mac ancien ; choisir un modèle 3B/4B si nécessaire).
3. Le service Ollama doit écouter sur `127.0.0.1:11434`.
4. Le routeur privilégie Ollama et n'active aucune API payante sans clé explicitement fournie.

Le modèle et son inférence tournent sur le Mac. Le coût par requête est nul, hors électricité et matériel. Les performances dépendent fortement de la puce, de la mémoire et du modèle téléchargé.

## Connecteurs distants et abonnements

Les connecteurs API sont optionnels et entraînent la facturation du fournisseur. Une clé API n'est pas un abonnement ChatGPT, Claude Pro ou Grok. Ce code ne contourne pas les connexions officielles et ne récupère ni cookies ni jetons de session. Les abonnements ne sont intégrables que via les interfaces officiellement autorisées pour une application tierce ; aucun connecteur OAuth universel n'est promis.

## Limites explicites de cette tranche

Cette première couche est autonome et testable, mais n'est pas encore branchée à la boucle d'agent MCP/mac de `cerveau.py`. Elle ne doit donc pas être présentée comme remplaçant déjà Claude dans l'application installée. Le prochain chantier est l'adaptateur d'outils commun (schémas, appels, résultats, interruptions) puis le branchement progressif dans le cycle de tâche, avec tests de non-régression du pilotage et des confirmations de sécurité.

Le streaming texte est fourni par les connecteurs ; le streaming audio/vidéo temps réel et le contrôle vocal ne sont pas implémentés par cette tranche.
