# ORSO — architecture multi-cerveaux et appareils Apple

## Objectif

Faire d'ORSO un orchestrateur indépendant du fournisseur, capable de choisir un moteur selon ses capacités, ses coûts, son état de connexion et l'appareil disponible. « Tous les LLM du marché » signifie une architecture extensible et un catalogue de connecteurs maintenable, pas la promesse irréaliste d'une intégration native et testée de chaque modèle commercial existant.

## Trois familles de connecteurs

1. **Agents officiels avec authentification propre** : Claude Code, OpenAI Codex CLI, Grok Build, Meta Muse Code et tout agent équivalent qui fournit un parcours de connexion et une interface d'exécution autorisés. ORSO lance le client officiel non modifié et lui laisse gérer son OAuth, son abonnement, son quota et ses mises à jour. Aucun jeton privé n'est extrait ni réutilisé par ORSO.
2. **API de modèles** : OpenAI, Anthropic, xAI, Google Gemini, Mistral, DeepSeek, Cohere, etc. Chaque connecteur annonce explicitement sa facturation API, ses capacités et ses limites. Un abonnement web ne devient jamais une clé API.
3. **Moteurs locaux et standards** : Ollama, llama.cpp, LM Studio et serveurs compatibles OpenAI/Anthropic. Détection des modèles réellement installés, de leurs capacités et des ressources matérielles.

Les protocoles ouverts (par exemple MCP pour les outils, et ACP/JSON-RPC lorsqu'un agent les prend réellement en charge) doivent être privilégiés aux intégrations spécifiques. Un adaptateur CLI propriétaire reste isolé derrière le même contrat d'agent.

## Matrice matérielle

### Mac Intel (dont les anciens Mac de l'utilisateur)

- Aucun accès à Apple Intelligence / Foundation Models / nouvelle Siri AI sur le Mac Intel.
- Orso conserve la capture/commande macOS, la reconnaissance vocale locale déjà intégrée, et les connecteurs d'agents/API.
- Ollama peut être proposé après mesure RAM/CPU/espace disque ; ne pas promettre qu'un grand modèle tourne correctement sur chaque Intel.
- Les tâches lourdes sont déléguées à un autre appareil ou à un fournisseur distant, selon les préférences de coût et de confidentialité.

### Mac Apple silicon

- Détecter le matériel et macOS, puis vérifier à l'exécution la disponibilité réelle de Foundation Models dans un composant Swift natif.
- App Intents expose les actions et contenus Orso à Siri/Apple Intelligence.
- Foundation Models permet à Orso d'utiliser le modèle Apple accessible à l'application, mais ce n'est pas une API permettant de piloter la conversation privée de Siri.
- La nouvelle Siri AI a ses propres exigences système et régionales ; ne pas l'assimiler à la simple présence d'une puce M1.

### iPhone de l'utilisateur

- L'iPhone 16 Pro est compatible Apple Intelligence. Le compagnon Orso iOS doit interroger Foundation Models directement sur l'iPhone et annoncer ses capacités réelles au Mac par le canal privé déjà utilisé.
- Le téléphone peut traiter sur l'appareil les tâches prises en charge et renvoyer à Orso le résultat, les métadonnées de capacité et l'état d'exécution.
- App Intents permet à Siri de déclencher des actions Orso ; cela ne donne pas à Orso un accès général au moteur interne de Siri, à son historique privé ou à toutes ses fonctions système.
- Le modèle Apple local est une ressource distincte. Le modèle Private Cloud Compute est distant, soumis à disponibilité/quotas et ne doit pas être présenté comme du calcul local.
- Le compagnon doit pouvoir fonctionner comme moteur déporté, y compris lorsque le Mac hôte est Intel, avec consentement explicite et transport chiffré.

## Détection et routage

Chaque connecteur publie un manifeste : identifiant, type (agent/API/local/appareil), modèles disponibles, streaming, vision, audio, outils, taille de contexte, langues, latence observée, coût connu, état de connexion, mode d'authentification et contraintes d'utilisation.

Le routeur sélectionne un moteur par tâche, pas seulement par classement général. Il distingue :
- indisponibilité avant exécution ;
- quota ou authentification expirés ;
- échec avant premier contenu ;
- flux interrompu après émission ;
- action outil commencée ou terminée.

Pas de bascule automatique après une action irréversible ni après émission partielle sans reprise d'état vérifiée. Le contexte partagé est un état de tâche structuré (objectif, contraintes, faits, décisions, résultats d'outils, fichiers touchés), jamais la chaîne de pensée privée d'un autre modèle.

## Voix et temps réel

La voix reste une couche séparée des agents de programmation : VAD, transcription partielle, streaming bidirectionnel, TTS, interruption immédiate, annulation des tâches et reprise de parole. Un agent CLI de code n'est pas considéré comme un moteur audio temps réel.

## Sécurité et coût

- L'utilisateur se connecte dans chaque client officiel ; ORSO ne lit ni ne copie ses jetons.
- Les appels API payants sont désactivés par défaut, affichent le coût et peuvent avoir des plafonds.
- Les modèles locaux sont gratuits à l'usage mais consomment les ressources et l'électricité de l'appareil.
- Les actions macOS restent soumises au garde-fou central d'ORSO, quel que soit le modèle choisi.
- Le manifeste iPhone est reçu uniquement depuis un appareil authentifié sur le réseau privé ; aucune capacité n'est déduite d'un simple nom de modèle.

## État de mise en œuvre

La branche actuelle contient un prototype de routeur Ollama/API qui n'est pas encore raccordé au cycle agent MCP de `cerveau.py`. La détection hôte et les tests ajoutés dans cette tranche ne constituent pas encore l'intégration native Swift/iOS, ni une validation complète des agents du marché. Les prochaines étapes sont le registre de connecteurs, l'adaptateur d'agent officiel, le compagnon iOS Foundation Models/App Intents, puis le raccordement contrôlé au cycle agent et aux tests de bout en bout.
