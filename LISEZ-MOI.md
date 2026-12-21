# Orso

Orso pilote ton Mac à la voix, depuis le Mac ou depuis ton iPhone. Il voit tes applications, clique et tape pour toi, et te demande ton feu vert avant d'envoyer, de payer ou de supprimer quoi que ce soit.

## Installer

1. Télécharge le fichier qui correspond à ton Mac (menu  → À propos de ce Mac) :
   - puce Apple (M1, M2, M3…) : `Orso-…-Apple-Silicon.dmg` (macOS 14 ou plus récent)
   - processeur Intel : `Orso-…-Intel.dmg` (macOS 13 ou plus récent)
2. Ouvre le .dmg et glisse **Orso** dans **Applications**.
3. Ouvre Orso. macOS va refuser une première fois, car l'app est gratuite et n'est pas signée par Apple : va dans **Réglages Système → Confidentialité et sécurité**, tout en bas, clique **Ouvrir quand même**, puis confirme.
4. Une petite fenêtre Orso s'ouvre et te guide pour le reste, par de simples fenêtres de macOS :
   - autoriser Orso à voir l'écran et à cliquer (Réglages Système, une seule fois) ;
   - connecter Orso à **ton propre** compte Claude (abonnement Pro ou Max), dans la page officielle d'Anthropic ;
   - pour l'iPhone : installer l'app gratuite Tailscale sur l'iPhone, te connecter avec le même compte que sur le Mac, puis scanner le code affiché.

Orso vit dans la barre des menus (l'icône ronde en haut à droite) et s'ouvre tout seul à chaque démarrage. Sa bulle se déplace à la souris où tu veux sur l'écran ; double-clic pour la remettre en haut.

## Vie privée

- Ta voix est reconnue sur ton Mac et n'en sort jamais.
- Entre l'iPhone et le Mac, la liaison est chiffrée de bout en bout par Tailscale. Seuls tes propres appareils y ont accès.
- Ce qu'Orso lit à l'écran pour agir passe par ton compte Claude, chez Anthropic. Orso ne tape jamais de mot de passe ni de coordonnées bancaires.

## Arrêter

« Orso, éteins-toi », ou l'icône de la barre des menus → Quitter Orso. Arrêt d'urgence : la souris dans le coin supérieur gauche de l'écran.

Après une mise à jour d'Orso, macOS peut redemander les autorisations écran et accessibilité : c'est normal pour une app gratuite.
