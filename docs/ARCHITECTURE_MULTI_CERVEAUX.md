# ORSO — Architecture cible multi-cerveaux

> Document de conception initial — 19 décembre 2026. Cette branche est expérimentale ; aucune modification de `main`.

## 1. Décision d'architecture

ORSO doit devenir un agent indépendant des fournisseurs. Le contrôleur macOS, l'interface, la mémoire et les règles de sécurité ne doivent dépendre d'aucun modèle. Les modèles sont des capacités connectées au noyau, et non le noyau lui-même.

Le premier chantier est donc le découplage du moteur actuel, pas l'ajout immédiat d'un deuxième appel API ni une réécriture du pilotage Mac.

## 2. État constaté dans le dépôt

- `app/cerveau.py` porte la classe `Cerveau`, les consignes, les outils MCP, la mémoire et le lancement de Claude Code. Le chemin principal est donc fortement couplé à Claude Code.
- `app/assistant.py` importe `trouver_claude` depuis `cerveau.py` et expose l'état d'installation/authentification Claude. Le couplage dépasse donc le seul moteur de conversation.
- `app/pilote_mac.py` importe directement `Cerveau`, `Memoire` et les outils associés. Il faudra préserver les contrats utilisés par le contrôleur pendant la migration.
- `app/oreille.py` contient une reconnaissance vocale locale. Elle doit rester une entrée indépendante du fournisseur.
- `app/video.py` porte le flux vidéo. Il faut l'évaluer séparément avant de décider du transport temps réel.
- Le dépôt contient un workflow de construction/recette, mais aucun package de connecteurs ou orchestrateur multi-fournisseurs n'apparaît dans l'arborescence actuelle.

## 3. Architecture cible

```text
Entrées (Mac / iPhone / voix / écran)
                 |
          Session ORSO
                 |
       Contexte et mémoire partagés
                 |
          Orchestrateur
       /        |        \
   Claude    OpenAI     Local
       \        |        /
       Adaptateurs de capacités
                 |
       Outils ORSO contrôlés
                 |
       Politique de sécurité
                 |
       Contrôleur macOS existant
```

Principes non négociables :

1. Le contrôleur Mac et ses protections restent propriétaires d'ORSO ; aucun modèle ne reçoit un accès direct non filtré au système.
2. La session, la tâche, les observations, les actions déjà réalisées et les validations en attente sont stockées côté ORSO.
3. Un changement de modèle transmet un état de tâche explicite ; il ne prétend pas transférer le raisonnement interne privé du modèle précédent.
4. Les connecteurs annoncent leurs capacités réelles : texte, vision, audio, outils, streaming, limites de contexte et modalités d'authentification.
5. Une tâche n'est pas rejouée automatiquement après une erreur si elle a pu produire un effet externe. L'orchestrateur vérifie l'état avant reprise.
6. L'interruption utilisateur et la politique de sécurité ont priorité sur toute réponse de modèle.

## 4. Contrat minimal d'un fournisseur

Chaque adaptateur doit exposer une interface interne homogène :

- `id` et `models()` : fournisseur et modèles effectivement disponibles ;
- `capabilities(model)` : modalités et outils pris en charge ;
- `health()` : disponibilité, authentification et motif d'indisponibilité ;
- `generate(request, context)` : réponse texte/outils avec identifiant de requête ;
- `cancel(request_id)` : annulation si le protocole le permet ;
- `usage(response)` : consommation et coût lorsqu'ils sont fournis par le fournisseur.

L'interface commune ne doit pas masquer les différences importantes. Une capacité non prise en charge doit être déclarée, jamais simulée.

## 5. Routage, abonnements et coûts

Séparer strictement trois modes d'accès :

- **Abonnement / authentification utilisateur** : uniquement lorsqu'un fournisseur autorise officiellement l'application et l'usage précis. Une connexion OAuth n'implique pas à elle seule un droit d'utiliser le quota dans ORSO.
- **API** : facturation distincte, avec plafonds configurables, estimation avant appel si possible et journalisation des coûts.
- **Local** : pas de facturation par requête, mais consommation matérielle et limites de performances.

Le routeur sélectionne d'abord selon les capacités requises et la politique utilisateur, puis selon disponibilité, quota, latence et coût. Le basculement automatique n'est permis que si le motif est connu et que la reprise est sûre. Pas de rotation opportuniste entre abonnements, scraping de sessions, extraction de cookies ou réutilisation de jetons privés.

Un quota d'abonnement n'est considéré comme mesurable que si le fournisseur expose officiellement son état. Sinon, ORSO doit afficher « inconnu » et traiter les erreurs explicites de limite, sans inventer un compteur.

## 6. Collaboration entre modèles

La collaboration est une fonction de niveau supérieur, pas un comportement systématique :

- délégation ciblée à un modèle dont les capacités sont adaptées ;
- seconde opinion indépendante sur demande ou pour une catégorie de tâche configurée ;
- vérification structurée d'un résultat ;
- synthèse finale par ORSO.

Chaque appel secondaire doit avoir un motif, une limite de coût/temps et un périmètre de données explicite. Éviter les débats entre modèles qui augmentent la latence et la facture sans améliorer le résultat.

## 7. Migration proposée

### Étape A — caractérisation et tests de non-régression
Cartographier précisément les appels de `Cerveau` depuis `pilote_mac.py`, les formats de messages/outils, les interruptions, les accords et les erreurs. Ajouter des tests de contrat autour du comportement actuel avant de déplacer les responsabilités.

### Étape B — abstractions indépendantes
Créer les modules de session, contexte, contrat fournisseur, registre et routeur. Introduire un adaptateur Claude Code qui encapsule le comportement actuel sans le changer. Le contrôleur continue à utiliser une façade compatible.

### Étape C — premier second cerveau
Ajouter un fournisseur API standard et un fournisseur local seulement après validation du contrat et des tests. L'authentification par abonnement est un adaptateur distinct, activé uniquement si l'intégration est autorisée et maintenable.

### Étape D — reprise et basculement
Tester limites, erreurs réseau, annulation, changement de modèle, réponse partielle et reprise après redémarrage. Vérifier qu'une action externe n'est jamais dupliquée.

### Étape E — temps réel
Évaluer séparément audio, vidéo, transcription partielle, interruption barge-in et synchronisation des outils. Le streaming n'est pas une propriété universelle de tous les modèles ; l'orchestrateur doit gérer des capacités hétérogènes.

## 8. Critères d'acceptation

- Le comportement actuel avec Claude est inchangé après introduction de la façade.
- Un fournisseur indisponible ne bloque pas la session.
- Un basculement conserve l'objectif, les observations et les résultats vérifiés.
- Aucun outil sensible ne peut être exécuté sans la validation prévue par la politique ORSO.
- Une annulation arrête les opérations en cours dans la mesure permise par le fournisseur et empêche le lancement de nouvelles actions.
- Les appels API sont soumis à des plafonds de coût configurés ; aucun appel payant de secours silencieux.
- Les capacités non prises en charge et les quotas inconnus sont affichés honnêtement.
- Les tests couvrent les erreurs d'authentification, limites, réseau, annulation et non-duplication d'effets.

## 9. Hors périmètre de cette première étape

- Modifier `main` ou remplacer le moteur en production.
- Promettre l'utilisation des quotas ChatGPT Pro, Claude Pro ou Grok Pro depuis ORSO sans autorisation explicite du fournisseur.
- Construire un système de streaming universel avant d'avoir stabilisé la session et le contrat fournisseur.
- Donner aux modèles un accès direct aux identifiants, au trousseau ou aux protections du contrôleur.

## 10. Prochaine livraison technique

La prochaine modification de code doit introduire la façade et l'adaptateur Claude sans changement fonctionnel, accompagnés de tests de contrat. Ce sera le point de contrôle avant d'ajouter un autre fournisseur.
