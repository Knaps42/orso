# Audit quotidien d'Orso

Une entrée par jour : anomalies vues (sans contenu de conversation), corrections, ce qui reste.

## 2026-12-27

**Bloqué (3ᵉ nuit de suite)** : même cause que les 25 et 26/12. `~/.pilote-mac` est attaché à la tâche mais pas relié à l'exécution, et la demande d'accès ne peut pas s'afficher (fenêtre de l'app Claude indisponible sur le Mac). Rien n'a été lu sur le Mac.

**Corrigé** : rien. Aucune construction lancée ni publiée. Aucun ticket GitHub nouveau.

**Reste**
- Audits du 24/12 → 27/12 à reprendre dès que `~/.pilote-mac` est lisible.
- Vérifier que `voix_inscrite` passe à `true` (correctif du 24/12).
- Laisser la fenêtre de l'app Claude ouverte la nuit sur le Mac, ou relier le dossier une fois à une session de la tâche.

## 2026-12-26

**Bloqué (2ᵉ nuit de suite)** : `~/.pilote-mac` est bien attaché à la tâche planifiée, mais n'était pas relié à cette exécution, et la demande d'accès n'a pas pu s'afficher (fenêtre de l'app Claude indisponible sur le Mac). irritants.jsonl, orso.log et la version installée n'ont pas été lus. L'agrégat de la remontée anonyme demande un jeton secret : non consulté, volontairement.

**Corrigé** : rien (aucune correction sans anomalie observée). Aucune construction lancée ni publiée. Aucun ticket GitHub nouveau.

**Reste**
- Audits du 24/12 → 26/12 à reprendre dès que `~/.pilote-mac` est lisible (les irritants restent dans irritants.jsonl, 7 jours de journal).
- Vérifier que `voix_inscrite` passe à `true` (correctif du 24/12).
- Laisser l'app Claude ouverte la nuit sur le Mac (sinon l'accès au dossier ne peut pas être accordé).

## 2026-12-25

**Bloqué** : `~/.pilote-mac` n'était pas relié à cette exécution et la demande d'accès n'a pas pu s'afficher (app Claude fermée sur le Mac). irritants.jsonl, orso.log et la version installée n'ont pas été lus.

**Corrigé** : rien (aucune correction sans anomalie observée). Aucune construction lancée ni publiée.

**Reste**
- Tout l'audit du 24/12 → 25/12, à reprendre au prochain passage.
- Vérifier que `voix_inscrite` passe à `true` (correctif du 24/12).
- Relier `~/.pilote-mac` à la tâche planifiée ou laisser l'app Claude ouverte la nuit.

## 2026-12-24

**Vu** : rien de neuf. Les fichiers du Mac (`irritants.jsonl`, `orso.log`, version installée) n'ont pas pu être lus : aucun dossier relié à la tâche et l'app Claude n'était pas ouverte sur le Mac pour accorder l'accès. Audit fait sur le point resté ouvert hier (`voix_inscrite: false`).

**Cause trouvée (moteur/Sources/OrsoMoteur/Oreille.swift)** : depuis la fin de parole à 0,85 s, une phrase « Orso, ouvre le dossier de… » est souvent coupée en deux par une pause. La suite était recollée pour l'ordre, mais pour apprendre la voix seul le **dernier morceau** comptait : sans le nom (refusé avant l'inscription) et souvent plus court que 1,2 s. Une phrase en suspens traitée seule à l'expiration n'était jamais notée non plus. Les phrases nommées utiles n'arrivaient donc presque jamais aux 4 nécessaires.

**Corrigé** : l'audio, la durée, le nom et ⌘⌘ de la partie en suspens sont gardés (`attenteVoix`) et comptent pour toute la phrase recollée ; une phrase expirée (`expirerAttente`) est notée comme une phrase entière. Tests : `Audit24Tests` (2 tests, échouent sans le correctif). Suite Linux : 436 tests, 0 échec.

**Reste**
- Vérifier au prochain audit que `voix_inscrite` passe à `true` après quelques phrases « Orso, … ».
- Relier `~/.pilote-mac` à la tâche planifiée (ou laisser l'app Claude ouverte) pour que l'audit lise les irritants ; irritants.jsonl n'a pas été renommé.

## 2026-12-23 (version installée 0.83, canal essai)

**Vu (22/12 → 23/12 03 h UTC)**
- 573 `ignoree` (« pas adressée à Orso ») dans irritants.jsonl : de l'audio de vidéos ou de film, ignoré à raison. Aucun ordre de l'utilisateur après 16 h 34. Aucune ligne « (autre voix) ».
- Annonce « J'utilise Claude Code (Anthropic) : les cerveaux préférés ne sont pas utilisables pour cette tâche » répétée **2 952 fois** entre 18 h 51 et 19 h 29 (≈ 1 par seconde), puis une fois à chaque réouverture du canal.
- **Cause racine** : `traiterCanal` renommait `x.txt` en `x.lu` avec `try?`. Comme `diag1.lu` existait déjà (essai du 20/12), le renommage échouait en silence et `diag1.txt` (`!etat`) était retraité **à chaque passe, depuis le 22/12 15 h 26** : la boucle tournait encore au moment de l'audit (`resultats/diag1.json` récrit à 03 h 07). Avec une vraie consigne, l'action aurait été rejouée en boucle. En plus, `!etat` demandait le cerveau avec une tâche non vide, donc sans le mode muet, ce qui déclenchait l'annonce de repli à voix haute.
- Fin de matinée et après-midi (versions 0.7x) : un glisser-déposer échoué dans un navigateur, des remarques sur la voix muette et sur les pop-up. Déjà traité hier (commits 95c6aa2, 2b8c8e3, f3ea745). À surveiller.

**Corrigé (moteur/Sources/OrsoMoteur/Agent/PiloteVoix.swift)**
1. `marquerLu` : `x.lu`, puis `x-2.lu`, `x-3.lu`… si le nom est pris. Si le `.txt` ne peut pas être retiré, la consigne n'est **pas** traitée et un irritant `repetition` est noté. Une consigne n'est jamais rejouée. Test : `testCanalConsigneDejaLueNEstPasRejouee`.
2. `!etat` demande le cerveau en silence (tâche vide) : plus d'annonce de repli pendant un audit. Test : `testEtatDuCanalDemandeLeCerveauEnSilence`.
Les deux tests échouent sans le correctif. Suite Linux : 248 tests, 0 échec.

**Reste**
- `voix_inscrite: false` selon `!etat` : l'empreinte de la voix de l'utilisateur n'est pas apprise. Il ne peut donc pas parler sans dire « Orso », et la télé n'est pas filtrée comme « autre voix ». Il faut trouver pourquoi `apprendre` ne se déclenche pas (phrases « Orso … » d'au moins 1,5 s ?) : prochain audit.
- `diag1.txt` reste dans `~/Desktop/claude/pilote/consignes` (dossier en lecture seule pour l'audit). Avec la nouvelle version, il sera traité une fois, devenu `diag1-2.lu`, puis laissé tranquille.
- irritants.jsonl n'a pas été renommé : l'audit n'avait qu'un accès en lecture seule.
