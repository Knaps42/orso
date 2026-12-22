# Moteur Swift — Agent (moteur/Sources/OrsoMoteur/Agent/)

Branche `migr/agent`. Port de `app/pilote_mac.py` (classe Pilote, intentions, outils), `app/cerveau.py`
(Memoire, consignes, outils) , `app/ecran.py` (texte des fenêtres, procédures) et `app/confidentialite.py` (en entier).

## Fichiers
- `Intentions.swift` : simplifier, nettoyer, phraseCourte, reponseImmediate, comprendre (SITES, APPLIS, RACCOURCIS), decouper, appliProche (ratio difflib).
- `Confidentialite.swift` : Politique (D0-D3, 3 modes, ponctuel par tâche, délégation), caviarder, diagnosticActif, Journal caviardé 0600, migration des captures.
- `Memoire.swift` : Memoire (filtre de secrets), Routines, Recettes (mêmes formats JSON que Python).
- `Vue.swift` : Photo (texte de la fenêtre, masquage, champs mot de passe / code), difference, libelle, verifierEtapes, SENSIBLE.
- `Terminal.swift` : motifs d'accord (suppression, écrasement, installation, sudo, réglages, publication), secrets refusés, ExecuteurProcessus.
- `Consignes.swift` : consignes réécrites autour de l'objectif, définitions des 12 outils (dont `terminal`).
- `Pilote.swift`, `PiloteOutils.swift`, `PiloteVoix.swift` : acteur `Pilote: Outils`.

## Contrats à relier à l'intégration
- `SourceCerveaux.cerveauPour(tache:)` : le routeur de Cerveaux/.
- `SystemeMac` : appels Mac hors `Mains` (autorisations, appli au premier plan, applis installées, volume, multimédia, quitter, nom sous un point, dialogue, écran, éteindre).
- `Ecoute` : Oreille s'y conforme (extension).
- `ExecuteurCommandes` : exécution réelle du terminal.
- `Politique` (vraie) ↔ `PolitiqueDonnees` (Cerveaux/) : à relier.
- `Pilote.consignes(pour:)` : texte système à donner au cerveau de la conversation.
- Coordonnées : `Mains.agir` reçoit des points écran ; le Pilote convertit les pixels de la dernière image de `voir` (origine + px × échelle).

## Décisions
- Une session de cerveau pour toute la conversation ; fermée après 10 min sans échange, « ne m'écoute plus », « nouvelle conversation », passage en Local strict, ou erreur (la suivante repart avec la mémoire locale).
- Phrase pendant une tâche : `Cerveau.preciser` tout de suite ; la prochaine action d'outil est refusée une fois avec le texte de la précision (filet si le cerveau ne l'a pas injectée).
- Nouveau fichier de confidentialité (installation) : marqueur posé sans migrer ; migration des captures seulement pour un fichier existant contenant « anthropic ».
- Codes : tapés seulement s'ils figurent dans ce que l'utilisateur a dit (demande ou précision) ; un texte qui ressemble à un code (5-8 caractères dont 4 chiffres) non dicté est refusé partout. Mots de passe : jamais.
- Terminal : la sortie est soumise à la politique (D1, D2) avant de lancer ; commandes qui lisent des secrets refusées même pour un cerveau local.

## Non porté (côté app ou autres agents)
Serveur HTTP/WebSocket et MCP, filmer l'écran, micro_mac, voix de synthèse et choix de voix, assistant d'installation, `!assistant` et `!mesure` du canal d'essai, pilotage bas niveau (Mac/).

## Tests
`moteur/Tests/OrsoMoteurTests/AgentTests.swift` : 52 tests (intentions, confidentialité portée de tests/test_confidentialite.py,
mémoire, terminal, Pilote avec faux Mains/Voyant/Cerveau/SystemeMac/Ecoute/Executeur instrumentés).
