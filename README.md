# ORSO — technical README (for developers and AI agents)

ORSO lets you control a Mac by voice, from the Mac itself or from an iPhone. This page describes how the project is built. The user guide is in [`LISEZ-MOI.md`](LISEZ-MOI.md).

**Before you change anything:** read [`AGENTS.md`](AGENTS.md) (rules shared by every AI agent) and [`docs/ETAT_PROJET_ET_PASSATION_LLM.md`](docs/ETAT_PROJET_ET_PASSATION_LLM.md) (shared memory: verified facts, decisions, the task board and the work log). Several AIs (Claude, ChatGPT…) take turns on this repository. They do not see each other's conversations, so everything that has to carry over goes in those two files, in the same commit as the code.

## Status at a glance (20/12/2026)

| Part | Status |
|---|---|
| Mac app (`.dmg`, menu bar, permissions, signed with the project's own certificate) | Works; permissions survive updates |
| Voice listening on the Mac (local, echo cancellation) | Repaired in 0.39; accuracy and latency not yet measured with the user's real voice |
| On-screen bubble (native, draggable, animated) | 0.41, built and tested in CI, not yet installed on the user's Mac |
| AI brain | Official Claude Code CLI + local MCP server. The multi-brain router (`app/multi_cerveaux.py`) exists but is **not yet connected** |
| Remote access from the iPhone (Tailscale, QR code) | Code present, not validated end to end |
| Siri shortcut | Code present, not tested on a device |
| iPhone screen mirroring, native iOS companion | Design only (`docs/`) |

## Architecture

```
Orso.app (Swift, menu bar)                      Python engine (bundled, 127.0.0.1:8765)
├─ mac/main.swift      launch, menu, keeps       ├─ app/pilote_mac.py   server, voice → intent → actions,
│                      the screen awake            │                      Mac tools (Accessibility, screen,
├─ mac/ecoute.swift    Apple mic with echo        │                      Spotlight), MCP, test channel
│                      cancellation → 16 kHz ─────┼→ /micro_app (WebSocket, raw audio)
├─ mac/bulle.swift     on-screen bubble ←─────────┼─ UDP 127.0.0.1:8766 (JSON {"etat"...} {"bulle"...})
├─ mac/bienvenue.swift setup window (permissions) ├─ app/oreille.py      Silero VAD, Parakeet TDT v3 transcription,
└─ reseau/ (Go)        built-in Tailscale (tsnet) │                      CAM++ voice fingerprint, wake word
                       → HTTPS for the iPhone     ├─ app/cerveau.py     brain: Claude Code CLI + tools
                                                  ├─ app/multi_cerveaux.py  multi-provider router (prototype)
                                                  ├─ app/capacites.py   hardware detection (Intel / Apple silicon)
                                                  ├─ app/assistant.py   setup state, models
                                                  └─ app/page.html, mac.html  iPhone and Mac pages
```

- **Privacy:** audio never leaves the Mac. The voice models ship inside the app, and the build checks their SHA-256 hashes. Only the brain (Claude) receives the text and the screen captures needed to act.
- **Safety:** sending, paying or deleting requires confirmation. ORSO never types passwords. Emergency stop: move the mouse to the top-left corner of the screen, or say « Orso, éteins-toi ».

## Building

GitHub Actions only (`.github/workflows/construire.yml`), on `macos-15-intel` (x86_64, macOS 13+) and `macos-15` (arm64, macOS 14+).

```bash
gh workflow run construire.yml --ref <branch> -f leger=true    # test build without the voice models (~105 MB)
gh workflow run construire.yml --ref <branch> -f leger=false   # full build to distribute (~600 MB, models included)
```

`scripts/construire.sh` bundles the Python runtime, the dependencies, the Swift app and the Go helper, then signs and produces the `.dmg`. Before anything is published, `scripts/recette.sh` launches the app on the runner and checks:
- the engine and the bubble respond;
- speech recognition works;
- normal quit and a crash leave no orphan processes.

The unit tests (`tests/`, the multi-brain router and capability detection) run first, with `python -m unittest discover -s tests`.

## Automatic updates

Orso updates itself (`mac/miseajour.swift`). It checks GitHub every 30 minutes, at launch and from its menu, and installs a new version only if it is signed with Orso's own certificate, and only while Orso is idle.
- Test versions: `gh workflow run construire.yml --ref <branch> -f publier=true` publishes a `essai-0.N` pre-release. It reaches a Mac only if `~/.pilote-mac/canal_maj` contains `essai`.
- To trigger an immediate check, create `~/.pilote-mac/maj_maintenant`.
- Current state: `~/.pilote-mac/maj.json`.

## Testing on the user's Mac

- **Test channel:** the file `~/.pilote-mac/canal` contains the path of a folder of instructions (`~/Desktop/claude/pilote/consignes`). The engine reads it at startup and it expires after 48 h. Each `.txt` file in that folder is executed as if spoken, and the result goes to `consignes/resultats/`. The command `!etat` gives the full state.
- **Logs:**
  - `~/.pilote-mac/journal.log` records every command understood and how long the first reaction took;
  - `~/.pilote-mac/ecoute.json` records the listening mode, the microphone level and any problem.
- **Pitfall:** a test played through the Mac's speakers is erased by echo cancellation. Create `~/.pilote-mac/essai_sans_echo` for that kind of test, or have the user speak.
- **Pitfall:** a locked Mac blocks every action. ORSO keeps the screen on, and the user does not want the password lock turned off.

## Branches

- `main`: last published version. Never modified directly.
- `fix/ecoute-0.13` (Claude): voice and bubble fixes. It already includes `feature/multi-brain-core`.
- `feature/multi-brain-core` (ChatGPT): rules, shared memory, multi-brain router, capability detection.
- `feat/multi-brain-prototype`, `feature/realtime-engine`: earlier drafts (documentation).

## Next steps

The task board is in `docs/ETAT_PROJET_ET_PASSATION_LLM.md` (section 8). In short:
1. Measure transcription errors and latency on real use.
2. Connect the multi-brain router to the agent loop, with a fast tier (simple command → action without a large model).
3. Then real-time voice (live transcription, interruption), the iPhone companion and screen mirroring.
