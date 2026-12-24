# Remontée anonyme des problèmes (« Aider à améliorer Orso »)

But : que l'audit quotidien voie les problèmes rencontrés par toutes les installations d'Orso (l'utilisateur et
ses amis), sans rien apprendre de ce qu'ils disent, font ou voient.

## Consentement

- **Décochée par défaut.** Rien ne part tant que la personne ne l'a pas cochée.
- Deux endroits, une seule case : la fenêtre d'installation (`mac/bienvenue.swift`) et le menu de la barre
  (`mac/main.swift`), libellé « Aider à améliorer Orso (remontée anonyme des problèmes, aucun texte ni capture) ».
- Cocher crée `~/.pilote-mac/remontee_ok` ; décocher le supprime **et** efface `~/.pilote-mac/remontee.json`
  (l'identifiant anonyme est oublié). Sans ce fichier, le moteur n'envoie rien (testé).
- Seuls les problèmes notés **après** le consentement partent ; l'historique d'avant reste sur le Mac.

## Ce qui part (exactement)

Toutes les heures, et à la fermeture d'Orso (attente bornée à 1,5 s), un POST JSON vers
`https://orso-retours.vercel.app/api/irritants` :

```json
{
  "id_anonyme": "3f2b8c1e-9a4d-4c2b-8e1f-0a1b2c3d4e5f",
  "version": "0.91",
  "puce": "apple",
  "macos": 15,
  "evenements": [
    { "type": "latence", "n": 3, "duree_ms": 2400, "cause": "action" },
    { "type": "outil_echec", "n": 1, "cause": "terminal" },
    { "type": "echo", "n": 2 }
  ]
}
```

| Champ | Contenu |
|---|---|
| `id_anonyme` | UUID tiré au hasard sur le Mac, **renouvelé chaque mois** (UTC). Ne dérive d'aucune donnée de la personne ou du Mac. Sert seulement à compter les installations d'une journée. |
| `version` | Version d'Orso (`0.91`), sinon `inconnue`. |
| `puce` | `intel` ou `apple`. |
| `macos` | Numéro **majeur** de macOS seulement (`15`). |
| `evenements` | Au plus 200 lignes, une par couple (type, cause) : `type` (liste blanche), `n` (nombre de fois depuis le dernier envoi), `duree_ms` (médiane, seulement pour `latence`, `latence_coup`, `latence_tours`), `cause` (code court de la liste blanche, seulement s'il y en a un). |

Liste blanche commune au moteur et au service : `retours/liste_blanche.json` (un test vérifie que le moteur
utilise exactement la même, et qu'elle contient tous les outils d'Orso). Causes possibles :

- `ignoree` : `autre_voix`, `echo`, `nom_mal_compris`, `voix_pas_apprise`, `fragment`, `pas_adressee` ;
- `outil_echec` : nom de l'outil (`voir`, `agir`, `terminal`…), `ordre_local`, `ouverture_anticipee` ; `bloque` : nom de l'outil ;
- `abandon` : `apres_essai`, `definitif` ; `repetition` : `demande`, `canal_essai` ;
- `latence` : `action`, `mot` ; `latence_coup` : `coup`, `resume` ;
- `voix_repli` : `empreinte_perimee`, `micro_sans_traitement` ; `voix_inscription` : `phrases_differentes`, `abandonnee`, `annulee` ;
- `mode_rapide` : la sorte d'erreur (`reseau`, `budget`, `indisponible`…).

Une cause qui n'est pas dans la liste n'est pas envoyée (l'événement part sans cause). Un type qui n'est pas
dans la liste ne part pas du tout. Les événements des essais automatiques (« (essai) ») ne partent pas.

## Ce qui ne part JAMAIS

- Le champ `detail` d'irritants.jsonl, ni aucun morceau : ni phrase dite ou entendue, ni demande, ni réponse,
  ni nom d'appli, de fichier, de site, de contact, ni chemin, ni message d'erreur (testé avec des détails
  remplis de noms, adresse, téléphone, mot de passe, chemin : aucune de ces chaînes n'est dans le lot).
- L'heure exacte des problèmes (seulement des comptes ; le service n'ajoute que la date du jour).
- Aucune capture d'écran, audio, empreinte vocale, presse-papiers, souvenir, réglage, clé ou jeton.
- Aucun identifiant du Mac, du compte ou de l'utilisateur ; pas de cookie (session éphémère, sans cookie ni
  cache, `User-Agent: Orso`).

## Côté service (`retours/`, projet Vercel « orso-retours »)

- `POST /api/irritants` refuse (400/413/415) tout ce qui sort du format : champ en trop, type ou cause hors
  liste, texte libre, plus de 200 événements, plus de 16 Ko, doublon.
- Le code ne lit **ni l'adresse IP ni les en-têtes** (sauf `Content-Type` pour refuser ce qui n'est pas du JSON)
  et n'écrit aucun journal. Le lot validé est reconstruit champ par champ, puis rangé dans un Vercel Blob
  **privé** : `irritants/AAAA-MM-JJ/<uuid aléatoire>.json` (`{jour, id_anonyme, version, puce, macos, evenements}`).
- Limite honnête : comme tout hébergeur, Vercel voit l'adresse IP de la connexion et peut la garder dans ses
  journaux techniques de plateforme (courte durée sur le compte gratuit) ; Orso ne la reçoit ni ne la stocke.
- `GET /api/irritants?jour=AAAA-MM-JJ` avec `Authorization: Bearer <RETOURS_JETON>` → agrégat de la journée :
  nombre de lots et d'installations, comptes par type, par type:cause, par version, par puce, par macOS,
  latences médianes. Sans le jeton : 401. Le jeton n'est que dans les variables du projet Vercel (et chez le
  mainteneur), jamais dans le dépôt.

## Moteur (`moteur/Sources/OrsoMoteur/Agent/Remontee.swift`)

- État : `~/.pilote-mac/remontee.json` (0600) `{dernier_envoi, id_anonyme, mois_id}`.
- Un échec réseau ne fait pas avancer `dernier_envoi` : les comptes repartiront au prochain envoi (dans la
  limite des 7 jours du journal). Si la réponse arrive après la fermeture, un lot peut être compté deux fois.
- Branché dans `Lancement/MoteurOrso.swift` (boucle horaire, envoi borné à l'arrêt).
- Tests : `moteur/Tests/OrsoMoteurTests/RemonteeTests.swift` ; service : `cd retours && npm install && node --test`.
