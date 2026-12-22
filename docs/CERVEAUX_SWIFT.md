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
