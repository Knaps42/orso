# Cerveaux du moteur Swift (`moteur/Sources/OrsoMoteur/Cerveaux/`)

Tranche du 22/12/2026, branche `migr/cerveaux`. Tous les cerveaux sont derrière le protocole `Cerveau`
(`Contrats.swift`). Tests Linux : `moteur/Tests/OrsoMoteurTests/CerveauxTests.swift` (21 tests).

## Fichiers

| Fichier | Contenu |
|---|---|
| `PolitiqueDonnees.swift` | `NiveauDonnees` (D0…D3, secret), `DemandeDonnees`, `DecisionDonnees` (autoriser / refuser / confirmer), protocole `PolitiqueDonnees`, `PolitiqueLocaleStricte` (défaut), `CerveauGarde` (vérifie chaque tour AVANT le vrai cerveau) |
| `RouteurCerveaux.swift` | choix par tâche : confidentialité (filtre) → images → disponibilité → ordre de l'utilisateur, local, coût, vitesse ; repli distant seulement vers un fournisseur autorisé, et annoncé ; `cerveauPour(tache:)` = forme de `SourceCerveaux` d'Agent/ |
| `ClaudeCode.swift` | Claude Code officiel, processus et conversation gardés vivants (stream-json), `preciser` écrit dans le flux |
| `Codex.swift` | Codex CLI (`codex exec --json`, reprise `resume <thread_id>`) |
| `Google.swift` | Gemini CLI (non interactif, stream-json, `--resume latest`) et Antigravity CLI `agy` (stream-json entrée/sortie, processus vivant) |
| `API.swift`, `FormatsAPI.swift` | boucle d'outils native ; formats compatible OpenAI, Anthropic Messages, Gemini ; préréglages OpenAI, Mistral, xAI, DeepSeek, Groq, OpenRouter, Ollama, LM Studio, llama.cpp, Claude API, Gemini API |
| `Apple.swift` | FoundationModels (`#if canImport(FoundationModels)`, `#available(macOS 26)`) |
| `Capacites.swift` | puce (et Rosetta), macOS, RAM, Apple Intelligence, Ollama, agents installés |
| `Coffre.swift` | `Coffre` : trousseau macOS (`CoffreTrousseau`, Security.framework) ; `CoffreMemoire` pour les tests |
| `TransportHTTP.swift` | `TransportHTTP` + `TransportURLSession` (éphémère, flux par délégué, Linux compris), lecteur SSE |
| `Processus.swift` | `Lanceur` / `ProcessusVivant` (Foundation.Process), environnement nettoyé des clés |
| `AgentsCLI.swift`, `Commun.swift`, `JSON.swift` | réglages communs des CLI, `ErreurCerveau` caviardée, `masquerSecrets`, `Budget`, `Tarif`, `JSON` |

## Règles appliquées (et testées)

- Local strict par défaut : sans politique fournie, le routeur refuse tout distant ; un fournisseur refusé
  n'est même pas sondé (aucun processus lancé, aucune requête : compteurs dans les tests).
- Un profil « local » qui pointe hors de 127.0.0.1/localhost est traité comme distant.
- API payantes désactivées par défaut ; tarif exigé (sinon le plafond ne peut être tenu) ; plafond vérifié
  avant chaque requête ; dépense par conversation lisible (`depense`).
- Clés : coffre uniquement, en en-tête (jamais `?key=`), retirées des erreurs (`masquerSecrets`).
- Agents CLI : environnement sans aucune clé (ANTHROPIC_*, OPENAI_*, GEMINI_*…), jeton MCP jamais en argument
  (fichier 0600 effacé à la fermeture, ou variable du seul processus pour Codex), demande par l'entrée standard.
- Images envoyées seulement si le cerveau les accepte ; une capture (D3) passe par la politique (accord distinct).

## État réel par cerveau

| Cerveau | Code | Testé sur Linux | À vérifier sur le Mac |
|---|---|---|---|
| Claude Code | port fidèle + session vivante | commande, env, MCP, vrai processus (2 tours, même PID), précision, interruption | précision pendant un tour (fusionnée ou tour suivant : géré par un délai de grâce de 2 s), `--replay-user-messages` |
| Codex CLI | `exec --json`, `resume`, `-c` documentés | commande, reprise, env, état de connexion | clés `-c` réellement acceptées par la version installée ; `resume … -` (entrée standard) ; SIGINT puis reprise ; offre Go incluse ? (non documenté) |
| Gemini CLI | stream-json, `--resume latest` | commande, réglages, flux | `GEMINI_CLI_SYSTEM_SETTINGS_PATH`, `tools.exclude` ; compte grand public coupé depuis le 18/06/2026 |
| Antigravity CLI | stream-json entrée/sortie | commande, MCP, flux | lancement sans `-p` ; règle `mcp(mac/*)` à ajouter par l'utilisateur dans `permissions.allow` |
| API compatibles OpenAI | complet | tool_calls en flux, SSE découpé, erreurs, budget, images, local | vrais serveurs (Mistral/Groq sans `stream_options`) |
| Claude API | complet | tool_use / tool_result en flux | — |
| Gemini API | complet | functionCall, signature renvoyée, clé en en-tête | schéma `parameters` sur les outils réels |
| Apple FoundationModels | écrit d'après la doc Apple | indisponibilité sur Linux | **non compilé** (pas de SDK macOS 26 ici) |

## Constat important (Linux)

Un processus lancé depuis un fil de Swift Concurrency hérite d'un masque où SIGINT et SIGTERM sont bloqués :
l'enfant ne s'arrête plus. `Processus.swift` lance donc depuis un fil dédié au masque vide, et attend la fin
par `waitpid` sur Linux. À vérifier aussi pour `Agent/Terminal.swift`.

## Raccordement (à faire par Agent/)

- `extension RouteurCerveaux: SourceCerveaux {}` (même signature `cerveauPour(tache:)`), routeur créé avec
  `confirmationParAppelant: true` puisque le Pilote obtient lui-même les accords.
- Adaptateur `Politique` (Agent/) → `PolitiqueDonnees` : mêmes valeurs brutes (« D1 »…), clés fournisseur
  identiques (`anthropic`, `openai`, `google`, `grok`…).
- `ConfigAgent` : URL et jeton du serveur MCP de Serveur/ (nom de serveur `mac`).


## Tranche du 22/12/2026 (2) : Apple, iPhone, choix du cerveau

### Apple Intelligence sur le Mac (`Apple.swift`)
- API revérifiée sur developer.apple.com : `LanguageModelSession(model:tools:instructions:)` prend un
  `@InstructionsBuilder` ; `respond(options:prompt:)` prend un `@PromptBuilder` et rend `Response<String>`
  (`.content`) ; `SystemLanguageModel.default.availability` ; `GenerationSchema(root:dependencies:) throws`.
  Le code utilise ces formes à fermeture (pas d'`instructions: String` ni de `respond(to: String)`).
- Tout est sous `#if canImport(FoundationModels)` + `@available(macOS 26.0, *)`. **Toujours pas compilé**
  (ni l'atelier Linux ni le runner macOS-15/Xcode 16 n'ont le SDK) : à vérifier à la première construction Xcode 26.
- Rôle « tâche courte » : le routeur met d'abord les petits modèles locaux (`tachesLongues: false`) pour les
  demandes courtes ; `RouteurCerveaux.texteLocal(_:)` = intention / résumé / reformulation par une IA LOCALE
  seulement (Apple du Mac, puis iPhone sur l'appareil, puis modèle local), nil sinon.
- Mac Intel (celui de l'utilisateur) : indisponible, la raison renvoie vers l'iPhone.

### IA d'Apple par l'iPhone (`IPhone.swift`, Serveur/, page iPhone)
Chemin : le Mac range la demande (`RelaisIPhone`) → `{"t":"ia"}` aux iPhone prêts (aucun texte) → la page
ouvre `shortcuts://x-callback-url/run-shortcut?name=OrsoIA&x-success=<page>` → le raccourci « OrsoIA »
fait `GET /ia/demande` (Bearer), « Utiliser le modèle » (`is.workflow.actions.askllm`,
`WFLLMModel = "Apple Intelligence on Device"`), puis `POST /ia/reponse {id, texte}` → Raccourcis rouvre la page.
Le texte ne passe jamais dans une URL. Sur l'appareil : `fournisseurDistant = nil` (le texte va seulement
du Mac à l'iPhone de l'utilisateur par le réseau privé) ; `"iphone_modele": "cloud"` = Private Cloud Compute,
fournisseur `apple-pcc`, soumis à la politique. `"iphone": false` dans cerveaux.json : jamais proposé.
Délai : 120 s, puis repli automatique sur le cerveau suivant.

**Recette iPhone (automatique)** — iPhone compatible Apple Intelligence (iPhone 15 Pro, 16 ou plus récent),
Apple Intelligence activée ; Apple indique iOS 27 ou plus pour « Utiliser le modèle » :
1. Ouvrir la page Orso sur l'iPhone, panneau Siri → « Ajouter l'IA d'Apple (OrsoIA) ».
2. Raccourcis s'ouvre : « Ajouter le raccourci », **sans le renommer** (OrsoIA). Le Mac l'a signé lui-même
   (`shortcuts sign`, il faut être connecté à iCloud sur le Mac).
3. Premier lancement : autoriser OrsoIA à joindre l'adresse du Mac → « Toujours autoriser ».
4. Garder la page Orso ouverte au premier plan. À chaque demande, si Safari demande « Ouvrir dans Raccourcis ? », toucher Ouvrir.

**Recette manuelle** (si le Mac n'a pas pu signer) : Raccourcis → + → nom « OrsoIA » :
1. « Obtenir le contenu de l'URL » : `<adresse>/ia/demande` (bouton « Copier l'adresse » de la page), méthode GET,
   en-tête `Authorization` = `Bearer <jeton>` (bouton « Copier le jeton »).
2. « Obtenir la valeur du dictionnaire » clé `texte` ; puis une seconde, clé `id` (toutes deux sur le contenu de l'URL).
3. « Utiliser le modèle » : modèle **Sur l'appareil**, invite = la valeur `texte`. Ne pas choisir ChatGPT (extension : OpenAI).
4. « Obtenir le contenu de l'URL » : `<adresse>/ia/reponse`, POST, corps JSON `id` = valeur `id`, `texte` = réponse du modèle, même en-tête.

**Reste manuel, sans contournement possible** : l'installation (un toucher), la page au premier plan (iOS ne
laisse pas une page en arrière-plan ouvrir Raccourcis), la confirmation éventuelle de Safari. La valeur
`WFLLMModel` vient de raccourcis exportés (non documentée par Apple) : si iOS refuse, choisir « Sur l'appareil »
dans l'action. Rien de ceci n'a encore été essayé sur un vrai iPhone.

### Choix du cerveau (`Choix.swift`, `RouteurCerveaux.swift`)
- Voix (commande locale, aucune IA appelée) : « utilise ChatGPT / Gemini / Claude / le modèle local / l'IA
  d'Apple / Mistral / Grok… », « choix automatique », « quelle IA utilises-tu ? ». Le Pilote ferme la conversation
  en cours et dit le résultat. Choix enregistré dans `cerveaux.json` (`"choisi"`), le reste du fichier intact (0600).
- Menu de l'app (appelable depuis mac/main.swift) : `MoteurOrso.listeCerveaux()` →
  `[(id, nom, disponible, raison)]` et `MoteurOrso.choisirCerveau(id)` (nil = automatique).
- Le cerveau choisi passe en premier ; s'il n'est pas utilisable au moment du choix, Orso le dit une fois et
  prend le suivant. Pendant un tour, `CerveauAvecRepli` passe au suivant si le cerveau échoue **avant d'avoir
  agi ou parlé** (pas connecté, absent, réseau…), le dit une fois et garde le remplaçant pour la conversation.
  Pas de repli sur erreur de confidentialité ou de budget, ni après un appel d'outil ; un remplaçant distant
  doit être `autoriser` par la politique (jamais « accord requis » en silence).
- Détection : agents CLI, Ollama, LM Studio, Apple, iPhone ; les clés d'API présentes au trousseau sans
  activation apparaissent dans le menu (« clé présente, API payante non activée »), jamais utilisées.
