# Pilotage du Mac en Swift (étape 3 de la migration)

Dossier : `moteur/Sources/OrsoMoteur/Mac/`. Port de `app/pilote_mac.py` (classe `Machine` et fonctions
d'accessibilité) et de `app/ecran.py` (lecture texte), plus la voix de synthèse (`app/voyant.py`, `say`).

## Fichiers
| Fichier | AppKit ? | Contenu |
|---|---|---|
| `MacLogique.swift` | non (testé sur Linux) | `ErreurMac`, `SENSIBLE`/`sensible`, `ratioSequences` (= difflib), `ressemblance`, `numeroter`, `choisirParNom`, `analyserLsappinfo`, `APPLIS`/`SITES`, `appliProche`, `classerCible`, `cheminAutorise`, Spotlight, mots privés (+ migration du fichier), `zonesPrivees`, `combinaison` (touches), `dangerAction`, `decrire`, conversions `Capture.versEcran/versImage`, `borner`, `tailleReduite`, `pointsChanges`, choix des voix |
| `EcranTexte.swift` | non (testé sur Linux) | port d'`ecran.py` : `preparer`, `ligne`, `VueFenetre.texte(filtre:)`, `estPauvre`, `difference`, `VueEcran` (références [n] stables, `retrouver`, `stabiliser`), `libelle`, `verifierEtapes` |
| `Accessibilite.swift` | oui | lecture AX (`arbreMac`, `elementsMac`, `nomSousMac`, `dialogueMac`, `fenetresMac`, `appliActive`, `pressableSous`, `sousLePoint`), autorisations |
| `Evenements.swift` | oui | CGEvent : clics/glisser/défiler envoyés au **pid** (curseur immobile) ou global ; clavier selon la disposition réelle (UCKeyTranslate), texte Unicode, touches multimédia, calme de l'utilisateur |
| `CaptureEcran.swift` | oui | ScreenCaptureKit (macOS 14+, fenêtres d'Orso exclues) ou CGWindowListCreateImage chargé par `dlsym` (macOS 13), masquage des fenêtres privées avant sortie, JPEG, vignettes, numéros et bandeau Siri |
| `Applis.swift` | oui | `open` (`-g` en arrière-plan), `lsappinfo`, `mdfind`, quitter proprement, attendre la fenêtre |
| `Curseur.swift` | oui | curseur d'Orso : `NSPanel` non activant, transparent, ignore la souris, anneau irisé tournant, onde au clic, un par tâche (`Curseurs.partage`) |
| `VoixMac.swift` | oui | `AVSpeechSynthesizer`, voix françaises triées (Premium, Améliorée, Thomas/Audrey/Amélie), « change de voix », choix gardé dans `~/.pilote-mac/voix.txt` |
| `FluxLogique.swift` | non (testé sur Linux) | zones privées en pixels, `noircir` (BGRA), AVCC → Annex B, débit H.264 d'après le crf, rythme de capture, `Reechantillonneur` (passe-bas 7,2 kHz + 16 kHz, sans couture), `DetecteurSilence` |
| `SystemeMacReel.swift` | oui | `SystemeMacReel: SystemeMac` (autorisations, appli devant, applis installées + noms affichés, volume, multimédia, quitter, nom sous un point, dialogue, écran montré `EcranMontre`, éteindre Orso) |
| `FluxEcran.swift` | oui | `ImageMac: ImageEcran` (CVPixelBuffer BGRA déjà masqué), `SourceEcranMac` (SCStream, repli captures répétées ; zones privées noircies avant publication), `FilmeurMac: Filmeur` (morceau + redimensionnement, H.264 VideoToolbox basse latence Annex B, sinon JPEG ImageIO) |
| `MicroMac.swift` | oui | micro en direct : AVAudioEngine + traitement vocal, 1er canal, 16 kHz Float → `surSon`, repli sans traitement après 3 s de zéro absolu, `ecoute.json` |
| `MainsMac.swift` | oui | `MainsMac: Mains` (une instance par tâche) + `obeir` (Siri), `executer` (outil « computer »), `lister`/`cliquerNom`/`confirmerClic`, `volume`, `quitter` |

## Noms partagés avec Agent/ (après fusion)
`SENSIBLE`, `NEGATION`, `ressemblanceBouton`, `ressemblanceTexte`, `APPLIS`, `SITES`, `appliProche`, `Motif.decouper` sont
ceux d'`Agent/` (même sens). La lecture d'écran du pilotage est dans `EcranMac` (constantes et fonctions statiques),
`NoeudMac`, `PhotoMac`, `NoeudBrut`, `LectureFenetre`, `VueEcran` ; Agent/ garde ses `Noeud`/`Photo` à partir de `VueFenetre`.

## Règles nouvelles
1. **Pas la souris de l'utilisateur.** Ordre : accessibilité (AXPress, AXShowMenu, AXFocused, AXSelectedText/AXValue,
   AXConfirm, AXIncrement/AXDecrement, AXOpen) → événements `CGEvent.postToPid` à l'appli visée (champ « fenêtre sous le
   pointeur » renseigné, mouvement avant le clic) → curseur global en dernier recours (appli listée dans
   `~/.pilote-mac/souris-globale.txt` ou fenêtre sans accessibilité, jeu/toile), seulement après 2 s de calme de
   l'utilisateur, curseur remis à sa place ; un glisser s'arrête si l'utilisateur bouge.
2. **Limites connues des événements au pid** : jeux/SDL/Unity les ignorent ; une fenêtre non clé peut prendre le premier
   clic pour s'activer ; le clavier d'une appli en arrière-plan est souvent ignoré (on écrit alors par AXSelectedText/AXValue ;
   Entrée/Tab restent des touches) ; à vérifier appli par appli sur le Mac.
3. **Pas de fenêtre ramenée devant sans nécessité** : si la fenêtre de devant est en plein écran (`AXFullScreen`), `ouvrir`
   lance en arrière-plan (`open -g`) et Orso travaille dans l'appli par l'accessibilité (`cible`). `arrierePlan` force le choix.
4. **Terminal n'est plus privé** (retiré de `MOTS_PRIVES`, et retiré une fois du `prive.txt` existant ; s'il est remis
   ensuite par l'utilisateur, il est respecté).
5. Nouvelles étapes `agir_sur` : `choisir` (option d'une liste), `augmenter`, `diminuer`, `valider`.

## Contrats complétés (Contrats.swift)
- `ElementVue.focus`, `ElementVue.secret` (décodage tolérant des anciens JSON).
- `ActionMac` : points en **points écran** (origine en haut à gauche) ; convertir un point de capture par `Capture.versEcran`.
- `Mains.danger(_:)` avec implémentation par défaut (`nil`) : les faux des autres modules restent conformes.
- Dans `VueFenetre.elements`, `ref == 0` = texte lu (on n'agit pas dessus).

## Non porté ici
Procédures apprises (`Recettes` d'`ecran.py`), routines, `comprendre`/`decouper` (voie rapide en phrases), garde-fous
anti-fuite (`suspect`, `sortie_controlee`), accords : relèvent de l'Agent. `MainsMac.obeir` prend déjà (sorte, valeur).

## À vérifier à la première compilation sur Mac
Voir le compte rendu du 22/12/2026 dans `ETAT_PROJET_ET_PASSATION_LLM.md`.
