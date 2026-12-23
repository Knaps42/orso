# Moteur Swift — Agent (moteur/Sources/OrsoMoteur/Agent/)

Branche `migr/agent`. Port de `app/pilote_mac.py` (classe Pilote, intentions, outils), `app/cerveau.py`
(Memoire, consignes, outils) , `app/ecran.py` (texte des fenêtres, procédures) et `app/confidentialite.py` (en entier).

## Fichiers
- `Intentions.swift` : simplifier, nettoyer, phraseCourte, reponseImmediate, comprendre (SITES, APPLIS, RACCOURCIS), decouper, appliProche (ratio difflib).
- `Confidentialite.swift` : Politique (D0-D3, 3 modes, ponctuel par tâche, délégation), caviarder, diagnosticActif, Journal caviardé 0600, migration des captures.
- `Memoire.swift` : Memoire (filtre de secrets), Routines, Recettes (mêmes formats JSON que Python).
- `Vue.swift` : Photo (texte de la fenêtre, masquage, champs mot de passe / code), difference, libelle, verifierEtapes, SENSIBLE.
- `Terminal.swift` : motifs d'accord (suppression, écrasement, installation, sudo, réglages, publication), secrets refusés, ExecuteurProcessus.
- `Consignes.swift` : consignes réécrites autour de l'objectif, définitions des 14 outils (dont `terminal`, `ecrire_fichier`,
  `ignorer`, et `voir` avec `zone`). 23/12 : réponses courtes (2 phrases), jamais sa phrase reformulée, un ordre sans
  redemander (accord seulement pour envoyer, publier, payer, supprimer, installer, sudo, conditions, sécurité), jeux en
  clic-clic sur une zone et Fair Play (contre l'ordinateur du site), coder dans ~/Orso-projets.
- `Comportement.swift` (23/12) : `ConsigneUtilisateur.detecter` (phrase qui est une consigne sur Orso → enregistrée d'office
  avec ses mots, « C'est noté. », sans IA si rien d'autre à faire) ; `ReponseOrso` (réponse « pas pour moi » avalée, excuse
  sur la bulle remplacée par « C'est noté, corrigé dans la prochaine mise à jour. », détail demandé ou non).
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

## Passerelle serveur (`Agent/PasserelleServeur.swift`)
`PasserelleServeur` implémente `MoteurServeur` sur le `Pilote` : consignes (téléphone, Mac, Siri), arrêt (file de gestes vidée),
accords, « confirmer », histoire, mémoire, état JSON de même forme que `Pilote.etat()` Python (page.html inchangée), gestes,
micro du téléphone et de l'app (Int16 16 kHz → `Oreille` sur une file série, son le plus ancien sacrifié au-delà de 100 paquets),
dictée d'Apple (`entendu`, même décision `Attention`), `session`, presse-papiers, MCP (outils = le Pilote), Siri voix et image.
`VoyantTelephones` : Voyant composite (bulle de l'app + état/accords vers les téléphones) ; les lignes d'histoire partent en direct
par `Pilote.observer`, dans l'ordre, via une file unique. Dépendances Mac injectées : `SourceEcran` (image courante, Filmeur,
écrans/points/verrouillé), `ServicesServeur` (presse-papiers, capture Siri annotée, adresse Tailscale), `AssistantInstallation`.
Limites : les « defiler » successifs ne sont plus additionnés ; « inscrire » répond que la voix s'apprend seule ; `direct` (orbe) ignoré.
Tests : `PasserelleTests.swift` (5, de bout en bout sur vrai ServeurOrso POSIX).

## Assemblage (`moteur/Sources/OrsoMoteur/Lancement/`)
- `Assemblage.swift` (Linux) : `PolitiqueAgent: PolitiqueDonnees` (décision prise par l'acteur du Pilote, accord ponctuel de la tâche en
  cours compris ; Local strict tant que le Pilote n'est pas branché), `extension RouteurCerveaux: SourceCerveaux`, `SourceDifferee`,
  `ReglagesCerveaux` (~/.pilote-mac/cerveaux.json : ordre, agents, apple, ollama, lmstudio, api, plafond_usd), `AssemblageCerveaux.entrees`
  (défaut : agents CLI détectés + IA locales ; API seulement activées, avec tarif ET plafond pour une API payante), `ContexteCerveaux`
  (ConfigAgent : http://127.0.0.1:8765/mcp, secret MCP de la passerelle, serveur `mac`, consignes d'Orso), routeur `confirmationParAppelant: true`.
- `ModelesVoix.swift` (Linux) : SHA-256 maison, téléchargement vérifié des modèles (mêmes adresses et empreintes que app/oreille.py).
- `AssistantInstallation.swift` (Linux, sondes macOS injectées) : port d'app/assistant.py pour mac/bienvenue.swift (mêmes clés, mêmes actions).
- `MoteurOrso.swift` (macOS) : API de l'app — `init(dossier:modeles:ressources:bulle:jeton:version:)`, `demarrer() async throws`,
  `arreter() async`, `etatJSON`, `niveauMicro`, `session(_:)` ; adaptateurs `SourceEcranOrso`, `ServicesMacOrso`, `SondesMac`, `BulleEtVoix`.
- `Agent/Terminal.swift` : lancement depuis un fil au masque de signaux vide, `waitpid` sur Linux, SIGKILL 2 s après SIGTERM.
- `MainsReprenables` : le Pilote relance les mains (MainsMac.reprendre) après un arrêt.
Limite : les consignes données aux agents CLI sont figées au lancement du moteur (mode de confidentialité de ce moment).

## Mémoire de conversation et compréhension (22/12, d'après le journal réel)
- `Agent/Souvenirs.swift` : fil en cours (`fil.json`, 30 échanges, tâche, dernière appli/page/résultat ; sauvegardé à chaque échange,
  rechargé au démarrage, redonné à toute nouvelle session de cerveau s'il a moins de 30 min) ; résumé à la fermeture de la session
  (10 min sans échange, « nouvelle conversation ») par le cerveau si la politique le permet sans demander, sinon extractif local ;
  archive `conversations.json` ; recherche BM25 (Swift pur) : 3 passages pertinents à chaque tâche, « reviens à ce qu'on faisait »,
  « tu te souviens de… » (répondu localement sans IA). « oublie ça » efface la conversation en cours ; « efface ma mémoire » supprime
  fil, conversations, notes et tâches. Textes caviardés, fichiers 0600.
- Compréhension : `DemandeAvis` (analyse/avis → mode analyse : aucune écriture, aucun enregistrement, aucun glisser ; réponse trop
  courte redemandée une fois) ; contenu personnel (bio, profil, message… ou appli personnelle) écrit seulement après accord montrant le
  texte exact, « Enregistrer » et glisser-déposer dans une appli personnelle avec accord ; abandon après un essai → une relance vers
  d'autres voies ; « retiens » seulement après une action réussie ; `SUITE_COURTE` (« et après », « pourquoi ») = suite, sans nouvelle action.
- Bulle : état « ecoute » tant que la conversation est ouverte (vérifié toutes les 2 s, annoncé au changement), plus de texte « je t'écoute »,
  plus de messages intermédiaires de l'IA ; réponse finale entière. Voix phrase par phrase (`decouperPhrases`, `VoixMac.direPhrases`),
  seulement pour une question orale ou sur demande.

## Commencer avant la fin de la phrase, phrase coupée, irritants (22/12 soir)
- `Oreille` : pendant que tu parles, le début de la phrase en cours est retranscrit toutes les ~0,7 s (intervalle allongé à 1,5 × le
  temps de calcul si le Mac est lent ; jusqu'à 15 s de phrase) → `Evenement.partiel` (seulement si la phrase s'adresse visiblement à
  Orso ; jamais traité comme final). Phrase > 60 s : le morceau coupé par le détecteur est gardé et recollé à la suite (une seule phrase
  finale). Phrase en suspens : 4 s laissées pour la compléter (comptées depuis la dernière parole).
- `Agent/PilotePrecoce.swift` : intention précoce = ouvrir une appli installée ou un site, seulement quand le nom est suivi d'un mot de
  liaison (« et », « puis », « pour »…) ou d'une virgule ; lancée tout de suite, cerveau réveillé (choix + état) ; la phrase finale
  complète la même demande (« [Déjà fait pendant que l'utilisateur parlait] … ») sans rouvrir. Jamais rien d'autre sur du provisoire,
  ni pendant une tâche, un accord ou le canal d'essai. `CerveauPrechauffable` (facultatif) : aucun cerveau ne l'implémente encore, et le
  routeur rend un `CerveauGarde` (à faire suivre dans Cerveaux/ pour démarrer le processus de Claude Code à l'avance).
- Phrase coupée : « Continue, je t'écoute. » à la voix (une fois par phrase, pas dans la bulle), conversation ouverte, recollage.
- `Agent/Irritants.swift` : `irritants.jsonl` (0600, lignes > 7 jours retirées, détail caviardé et tronqué à 300 car.) : ignoree,
  phrase_coupee, outil_echec, bloque, refus, abandon, correction, repetition, latence (> 3 s), erreur_cerveau, plantage_moteur,
  voix_repli, signalement (« note ça comme un problème »), precoce_divergente. Champs ts, type, detail, version.
- Canal d'essai : n'écrit plus rien dans fil.json, conversations.json, la mémoire, les tâches récentes, les routines ni les procédures.
- Sons de test (non suivis, voix de synthèse piper `fr_FR-tom-medium`, 16 kHz mono sans métadonnées) : `Tests/sons/precoce.wav`
  (« Orso, ouvre Safari et ensuite cherche les horaires du cinéma de Lyon pour ce soir avec ma copine. »), `Tests/sons/longue.wav`
  (76 s sans pause, voir PrecoceTests).
