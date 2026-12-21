# Voix mains libres d'Orso

## Comportement visé

- Veille locale permanente sur un mot d'activation dédié : « Hey Orso ».
- La détection ne dépend pas du texte produit par le moteur de transcription.
- Une détection ouvre une conversation de trois minutes, prolongée à chaque échange.
- Une fois la voix de l'utilisateur enregistrée sur le Mac, les phrases de suivi n'ont pas besoin de répéter le nom.
- « Ne m'écoute plus » ou « arrête de m'écouter » ferme la session.
- La détection du mot d'activation et l'ASR local ne transmettent pas le flux audio à LiveKit. LiveKit n'est utilisé que pour générer les échantillons TTS pendant l'entraînement du modèle.

## Moteur de réveil

Le projet utilise LiveKit WakeWord, qui fournit un détecteur ONNX streaming, des clients Python/Swift et l'entraînement de phrases personnalisées en plusieurs langues. Le modèle est chargé depuis `modeles/hey_orso.onnx` et tourne localement avec ONNX Runtime. Le seuil calibré est lu dans `modeles/hey_orso.threshold`.

Si le modèle n'est pas présent, Orso conserve le repli existant : commandes vocales sans nom reconnues par les règles d'intention, ou nom détecté par le moteur ASR. Le détecteur indépendant n'est considéré actif que lorsque le modèle est chargé.

## Entraînement du modèle « Hey Orso »

Le workflow `.github/workflows/entrainer-reveil.yml` entraîne le modèle sur un runner macOS Apple Silicon, puis publie les fichiers dans la release `wakeword-hey-orso`. Il faut configurer ces secrets du dépôt GitHub (ne jamais coller les valeurs dans une conversation) :

- `LIVEKIT_URL`
- `LIVEKIT_API_KEY`
- `LIVEKIT_API_SECRET`

Le workflow génère des voix françaises et des négatifs proches (« eh dehors », « et alors », « hey Rosso », « Orsault »), entraîne le modèle, évalue les faux déclenchements et publie le seuil calibré. Le build macOS télécharge le modèle depuis cette release et vérifie son SHA-256.

## Validation requise sur le Mac réel

Les tests unitaires et le build ne suffisent pas à valider un mot d'activation. Après publication du modèle, mesurer sur le Mac Intel et Apple Silicon :
- rappel du mot « Hey Orso » avec plusieurs distances, volumes et voix ;
- faux déclenchements sur conversations, musique, télévision et mots proches ;
- délai de détection ;
- CPU et mémoire en veille ;
- reprise du micro après sortie de veille et après une session vocale.

Ne pas annoncer « toujours réactif » avant d'avoir ces mesures sur le microphone cible.

Compatibilité : ONNX Runtime 1.23.2 est utilisé sur Mac Intel (x86_64), car les versions récentes ne publient plus de wheel macOS Intel ; 1.27.0 est utilisé sur Apple Silicon/macOS 14+. Le détecteur reste le même modèle ONNX.
