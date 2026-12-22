import Foundation

// Ce que le serveur demande au moteur d'Orso. Le serveur ne contient AUCUNE logique métier :
// il authentifie, décode, achemine et renvoie. Toutes les protections métier (accords,
// confidentialité, zones privées) restent dans le moteur (Agent/, Mac/).
//
// Règle de rapidité : les fonctions appelées pour un message du téléphone doivent rendre la main
// vite (lancer une tâche plutôt que l'attendre), car les messages d'un même téléphone sont traités
// dans l'ordre, comme avant (un « stop » doit passer derrière une consigne sans attendre sa fin).

/// Par où est arrivée une demande (pour savoir où répondre à la voix).
public enum CanalVoix: String, Sendable {
    case telephone = "tel"
    case siri
    case mac
}

/// Une image de l'écran prise par le moteur (pixels BGRA, CGImage, IOSurface…) : le serveur ne
/// regarde que sa taille, le `Filmeur` sait la lire.
public protocol ImageEcran: AnyObject, Sendable {
    var largeur: Int { get }
    var hauteur: Int { get }
}

/// Sorte d'image envoyée au téléphone (premier octet de l'en-tête).
public enum GenreImage: UInt8, Sendable {
    case jpeg = 0
    case suite = 1      // H.264, image dépendante
    case cle = 2        // H.264, image entière
}

/// Ce que le serveur demande au filmeur pour une image : quel morceau de l'écran, à quelle taille.
public struct CommandeImage: Sendable, Equatable {
    /// Morceau de l'image source, en pixels (largeur et hauteur paires, 32 au moins).
    public var x, y, largeur, hauteur: Int
    /// Taille d'envoi (paire, 32 au moins).
    public var sortieLargeur, sortieHauteur: Int
    public var h264: Bool
    /// Compression H.264 (crf) et qualité JPEG du niveau réseau en cours.
    public var crf: Int
    public var qualiteJPEG: Int
    /// Le téléphone a besoin d'une image entière : recréer l'encodeur.
    public var cle: Bool
}

/// Encode les images pour UN téléphone (H.264 sans retard ou JPEG). Une instance par téléphone,
/// car l'encodeur H.264 garde un état. Règles reprises de video.py :
/// - H.264 : encodeur recréé si la taille ou le crf change, ou si `cle` ; rend `.cle` si l'image est entière, sinon `.suite` ;
///   réglages d'origine : baseline, zéro latence, keyint très grand, en-têtes répétés, Annex B, débit max 12 Mb/s.
/// - JPEG : morceau redimensionné (bilinéaire) à la taille d'envoi, qualité `qualiteJPEG`.
/// Rend des octets vides pour « rien à envoyer ».
public protocol Filmeur: AnyObject, Sendable {
    func fabriquer(_ image: any ImageEcran, _ commande: CommandeImage) async throws -> (GenreImage, Data)
    /// Le téléphone change de format (H.264 ⇄ JPEG) : oublier l'encodeur.
    func oublierEncodeur() async
}

public protocol MoteurServeur: AnyObject, Sendable {
    // MARK: sécurité
    /// Jeton du téléphone, de Siri et de l'app Orso (32 caractères ou plus, sinon tout est refusé).
    var jeton: String { get }
    /// Secret Bearer donné à l'agent (Claude Code…) pour le serveur MCP ; nil = MCP fermé.
    var secretMCP: String? { get }
    /// Outils servis aux agents par MCP (protections appliquées dans `appeler`).
    var outilsMCP: (any Outils)? { get }
    /// Code qui marque les consignes de l'utilisateur ajoutées aux résultats d'outils : « [UTILISATEUR code] ».
    var codeConsignes: String { get }
    /// Consignes données pendant la tâche (« non, l'autre »), à remettre à l'agent ; la liste est vidée.
    func prendreConsignes() async -> [String]

    // MARK: cycle de vie
    /// Le serveur écoute : lancer les tâches de fond (filmer, gestes, assistant, canal d'essai, voyant).
    /// `telephones` sert à diffuser vers les téléphones et à savoir si l'un d'eux regarde l'écran.
    func demarrage(telephones: Telephones) async
    /// Le serveur s'arrête : arrêter la tâche, fermer le cerveau et l'assistant.
    func extinction() async

    // MARK: téléphone (WebSocket /ws)
    /// À l'ouverture : messages envoyés dans cet ordre (« histoire », « memoire », puis l'état).
    func histoire() async -> [ValeurJSON]
    func notesMemoire() async -> ValeurJSON
    /// Message d'état complet `{"t": "etat", …}`.
    func etat() async -> ValeurJSON
    /// Téléphone authentifié : préchauffer le cerveau, charger l'oreille…
    func telephoneConnecte(_ t: ClientTelephone) async
    /// Téléphone parti. `restants` = téléphones encore là. Ancien comportement : s'il était le micro,
    /// le micro est coupé ; s'il n'en reste aucun et que le mode « confirmer » est actif, tout s'arrête.
    func telephoneParti(_ t: ClientTelephone, restants: Int) async

    /// Consigne écrite ou dictée (t=consigne). Doit rendre la main vite.
    func instruction(_ texte: String, canal: CanalVoix) async throws
    /// t=stop, « stop » de Siri, Échap : vider les gestes en attente et arrêter.
    func arreter() async
    /// t=accord : réponse à une demande d'accord (`ok` vrai seulement si `true` strict).
    func repondreAccord(id: String, ok: Bool) async
    /// t=confirmer : mode « confirmer chaque action » ; publier l'état.
    func reglerConfirmer(_ oui: Bool) async
    /// t=micro : ce téléphone devient (ou cesse d'être) le micro ; `direct` = orbe touchée.
    func micro(_ t: ClientTelephone, oui: Bool, direct: Bool) async throws
    /// t=inscrire : apprendre la voix (messages « voix » envoyés à ce téléphone).
    func inscrireVoix(_ t: ClientTelephone) async
    func oublierVoix() async throws
    /// t=memoire : `quoi` = garder / effacer ; publier mémoire et état.
    func memoire(quoi: String?, id: ValeurJSON?) async throws
    /// t=clic/defiler/ecrire/touche/glisser/ecran_suivant : le message tel quel, à mettre dans la file
    /// des gestes (les « defiler » qui se suivent s'additionnent).
    func geste(_ message: ValeurJSON) async throws
    /// Son du micro du téléphone (16 kHz, mono, int16), seulement s'il est le micro choisi.
    func sonTelephone(_ t: ClientTelephone, _ octets: Data) async
    /// t=presse : presse-papiers du Mac, seulement sur appui du bouton et vers ce téléphone seul.
    func pressePapiers() async -> String

    // MARK: images vers les téléphones
    /// Dernière image de l'écran et son numéro de version. Appelé souvent : doit être immédiat.
    func imageCourante() -> (version: Int, image: (any ImageEcran)?)
    /// Un filmeur neuf pour un téléphone ; nil = pas d'image (le reste de la page fonctionne).
    func nouveauFilmeur() -> (any Filmeur)?

    // MARK: Siri (raccourci iPhone)
    /// POST /siri : exécute la phrase et rend la capture JPEG annotée (bandeau, numéros).
    func siriImage(_ phrase: String) async -> Data
    /// POST /siri?voix=1 : exécute la phrase, attend un peu et rend la réponse courte que Siri lit.
    func siriVoix(_ phrase: String) async -> String
    /// Adresse du réseau privé (https://nom.ts.net), nil s'il n'est pas prêt : sert au raccourci Siri.
    func adresseReseau() async -> String?

    // MARK: app Orso (sur ce Mac uniquement)
    /// POST /session : `quoi` = stop / fermer / basculer / ouvrir ; rend l'état de la conversation.
    func session(_ quoi: String) async -> Bool
    /// POST /entendu : texte déjà transcrit par la dictée d'Apple ; rend la réponse JSON (`ok`, `quoi`).
    func entendu(texte: String, partiel: Bool) async -> ValeurJSON
    /// /micro_app : l'app envoie le son du micro (Mac sans dictée locale). false = reconnaissance absente (503).
    func ouvrirMicroApp() async -> Bool
    func sonMicroApp(_ octets: Data) async
    func fermerMicroApp() async

    // MARK: assistant d'installation (/mac)
    /// Les routes /mac n'existent que si l'assistant est présent.
    var avecAssistant: Bool { get }
    /// État des étapes (QR et lien iPhone compris si le réseau est prêt).
    func etatAssistant(telephones: Int) async -> ValeurJSON
    /// Action de la liste fixe ; erreur si inconnue.
    func actionAssistant(_ quoi: String) async throws
}
