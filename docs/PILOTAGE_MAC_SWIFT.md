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
1. **Pas la souris de l'utilisateur (exigence validée, 22/12).** Pour chaque clic, glisser et défilement :
   accessibilité d'abord (AXPress, AXShowMenu, AXFocused, AXSelectedText/AXValue, AXConfirm, AXIncrement/AXDecrement,
   AXOpen, AXScrollToVisible, AXValue d'un curseur ou d'une barre de défilement, AXPosition d'une fenêtre par sa barre de
   titre) → événements `CGEvent.postToPid` à l'appli de la tâche (même cachée derrière la fenêtre de l'utilisateur ; pour
   un glisser, effet vérifié dans l'arbre d'accessibilité) → vraie souris en tout dernier recours (glisser-déposer web ou
   Finder qui ignore les événements envoyés, appli de `souris-globale.txt`, toile/jeu), et seulement si : l'appli est
   déjà devant et visible à ce point (un vrai clic n'active donc jamais une autre fenêtre), l'utilisateur n'a pas touché
   la souris depuis 3 s, une seule tâche à la fois ; le geste s'arrête dès qu'il la reprend, sinon la souris est remise
   exactement où il l'avait laissée. Jamais de déplacement de la fenêtre qu'il regarde. Le curseur d'Orso montre chaque
   geste ; `MainsMac.pourTache(_:)` donne des mains (et un curseur) par tâche parallèle. Logique testée :
   `refusSourisGlobale`, `utilisateurAReprisLaSouris`, `valeurCurseur`, `valeurDefilement` (MacGestesTests).
2. **Limites connues des événements au pid** : jeux/SDL/Unity les ignorent ; une fenêtre non clé peut prendre le premier
   clic pour s'activer ; le clavier d'une appli en arrière-plan est souvent ignoré (on écrit alors par AXSelectedText/AXValue ;
   Entrée/Tab restent des touches) ; à vérifier appli par appli sur le Mac.
3. **Pas de fenêtre ramenée devant sans nécessité** : si la fenêtre de devant est en plein écran (`AXFullScreen`), `ouvrir`
   lance en arrière-plan (`open -g`) et Orso travaille dans l'appli par l'accessibilité (`cible`). `arrierePlan` force le choix.
4. **Terminal n'est plus privé** (retiré de `MOTS_PRIVES`, et retiré une fois du `prive.txt` existant ; s'il est remis
   ensuite par l'utilisateur, il est respecté).
5. Nouvelles étapes `agir_sur` : `choisir` (option d'une liste), `augmenter`, `diminuer`, `valider`.

## Bascule (22/12) : le moteur Swift est le seul
- `mac/main.swift` ne lance plus ni Python ni `orso-reseau` (il arrête seulement leurs restes d'anciennes versions) ; plus de
  fichier `~/.pilote-mac/moteur_swift`. Si le moteur ne démarre pas : message dans la bulle, ligne dans `orso.log`,
  trois nouveaux essais espacés de 20 s, puis « Redémarrer Orso ». L'écoute de l'app (`/micro_app`) et l'écoute UDP de
  la bulle (8766) sont supprimées : le micro est capté par `MicroMac`, la bulle reçoit les messages directement.
- `scripts/construire.sh` : plus de Python embarqué, de `app/` ni de `orso-reseau` dans l'app ; modèles téléchargés et
  vérifiés (SHA-256) en bash, roue sherpa-onnx prise sur PyPI par curl (empreinte vérifiée) ; contrôle que l'app ne
  contient aucun fichier Python. `scripts/recette.sh` vérifie qu'aucun Python ni programme réseau séparé ne tourne.
- Menu « Cerveau » : `ChoixDeCerveau` (Mac/ChoixCerveau.swift), implémenté par l'ordre de préférence du routeur
  (`ChoixParRouteur`, gardé dans `cerveaux.json` clé `ordre`) ; coche sur l'IA utilisée, IA refusée par la
  confidentialité grisée.
- Flux iPhone : vérifié de bout en bout (FluxPageIPhoneTests) avec la vraie `app/page.html` : `/`, `/ws`, `vue`/`vu`/`cle`,
  en-tête de 13 octets, JPEG puis H.264 Annex B (image entière d'abord). Écarts corrigés : le pointeur de l'utilisateur
  (`souris`) et les points d'action d'Orso (`cible`) n'étaient plus envoyés au téléphone (`DiffuseurPointeur`).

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
