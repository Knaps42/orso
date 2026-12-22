import Foundation

// Contrats entre les morceaux du moteur Swift. Chaque morceau a son dossier :
//   Mac/      pilotage du Mac (accessibilité, clavier, souris, captures, applis, curseur d'Orso)
//   Serveur/  serveur local HTTP + WebSocket (page iPhone, Siri, MCP pour les agents)
//   Agent/    cerveau d'Orso : intentions, tâches, cerveaux (IA), mémoire, confidentialité, accords
// Ces types ne dépendent pas d'AppKit : ils compilent sur Linux pour les tests.

/// Un élément de la fenêtre active lu par l'accessibilité, avec sa référence [n] pour agir dessus.
public struct ElementVue: Codable, Equatable, Sendable {
    public var ref: Int
    public var role: String
    public var nom: String
    public var valeur: String?
    public var cadre: Rectangle       // en points écran
    public var actif: Bool
    /// Le curseur de saisie est dans cet élément.
    public var focus: Bool = false
    /// Champ de mot de passe (ou nommé comme tel) : sa valeur n'est jamais lue, seul l'utilisateur le remplit.
    public var secret: Bool = false
    public init(ref: Int, role: String, nom: String, valeur: String? = nil, cadre: Rectangle, actif: Bool = true,
                focus: Bool = false, secret: Bool = false) {
        self.ref = ref; self.role = role; self.nom = nom; self.valeur = valeur; self.cadre = cadre; self.actif = actif
        self.focus = focus; self.secret = secret
    }
    enum CodingKeys: String, CodingKey { case ref, role, nom, valeur, cadre, actif, focus, secret }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        ref = try c.decode(Int.self, forKey: .ref); role = try c.decode(String.self, forKey: .role)
        nom = try c.decode(String.self, forKey: .nom); valeur = try c.decodeIfPresent(String.self, forKey: .valeur)
        cadre = try c.decode(Rectangle.self, forKey: .cadre); actif = try c.decodeIfPresent(Bool.self, forKey: .actif) ?? true
        focus = try c.decodeIfPresent(Bool.self, forKey: .focus) ?? false
        secret = try c.decodeIfPresent(Bool.self, forKey: .secret) ?? false
    }
}

public struct Rectangle: Codable, Equatable, Sendable {
    public var x, y, l, h: Double
    public init(x: Double, y: Double, l: Double, h: Double) { self.x = x; self.y = y; self.l = l; self.h = h }
    public var centre: Point { Point(x: x + l / 2, y: y + h / 2) }
}

public struct Point: Codable, Equatable, Sendable {
    public var x, y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
}

/// Lecture texte de la fenêtre active (équivalent de `regarder` / `lire_vue` en Python).
public struct VueFenetre: Sendable {
    public var appli: String
    public var bundle: String
    public var titre: String
    public var elements: [ElementVue]
    /// Fenêtre qui n'expose presque rien en texte (vidéo, jeu, dessin) : une capture serait utile.
    public var pauvre: Bool
    /// Fenêtre masquée car privée (gestionnaire de mots de passe, banque…).
    public var privee: Bool
    public init(appli: String, bundle: String, titre: String, elements: [ElementVue], pauvre: Bool, privee: Bool) {
        self.appli = appli; self.bundle = bundle; self.titre = titre; self.elements = elements; self.pauvre = pauvre; self.privee = privee
    }
}

/// Image JPEG de l'écran (ou d'une zone), avec l'échelle image → écran pour convertir les coordonnées.
public struct Capture: Sendable {
    public var jpeg: Data
    public var largeur: Int, hauteur: Int
    public var echelle: Double          // points écran par pixel d'image
    public var origine: Point           // coin haut-gauche de la zone capturée, en points écran
    public init(jpeg: Data, largeur: Int, hauteur: Int, echelle: Double, origine: Point) {
        self.jpeg = jpeg; self.largeur = largeur; self.hauteur = hauteur; self.echelle = echelle; self.origine = origine
    }
}

/// Une action de bas niveau (mêmes noms que l'outil « computer » des agents).
/// Les points sont en POINTS ÉCRAN (origine en haut à gauche de l'écran principal), comme `ElementVue.cadre` ;
/// un point lu sur une capture se convertit avec `Capture.versEcran(_:)`.
public enum ActionMac: Sendable, Equatable {
    case clic(Point, bouton: String = "left", fois: Int = 1, touches: String? = nil)
    case glisser(de: Point, vers: Point, souris: Bool = false)   // souris : vraie souris, dernier recours explicite
    case defiler(Point?, dx: Int, dy: Int)
    case ecrire(String)
    case touches(String)                // « cmd+t », « return »…
    case survoler(Point)
    case attendre(Double)
}

/// Une étape sur un élément lu (outil `agir_sur`).
public struct EtapeElement: Codable, Equatable, Sendable {
    public var ref: Int
    public var action: String           // clic, double_clic, ecrire, choisir, menu, defiler…
    public var texte: String?
    public init(ref: Int, action: String, texte: String? = nil) { self.ref = ref; self.action = action; self.texte = texte }
}

/// Le pilotage du Mac. Implémenté par Mac/ (macOS) et par un faux dans les tests (Linux).
/// Règle : Orso agit si possible SANS bouger la souris de l'utilisateur (actions d'accessibilité,
/// événements envoyés à l'appli visée) et montre son propre curseur.
public protocol Mains: AnyObject, Sendable {
    func lireFenetre() async throws -> VueFenetre
    func capturer(zone: Rectangle?) async throws -> Capture
    func agir(_ action: ActionMac) async throws -> String
    func agirSur(_ etape: EtapeElement, vue: VueFenetre) async throws -> String
    /// Ouvre une appli, un site, un fichier ou un dossier par le chemin le plus direct (Spotlight, URL…).
    func ouvrir(_ cible: String) async throws -> String
    func chercher(_ quoi: String) async throws -> [String]
    /// Referme ce qu'Orso a ouvert pour la tâche, sauf `garder`.
    func ranger(garder: [String]) async throws -> String
    /// L'utilisateur touche la souris ou le clavier : Orso lui cède la main.
    var utilisateurActif: Bool { get }
    func arretUrgence()
    /// Ce que cette action toucherait de sensible (bouton « Supprimer » sous le clic, Entrée dans une boîte
    /// de dialogue…), ou nil. L'Agent demande alors l'accord de l'utilisateur avant `agir`.
    func danger(_ action: ActionMac) async -> String?
}

extension Mains {
    public func danger(_ action: ActionMac) async -> String? { nil }
}

/// Ce que le moteur dit ou montre (bulle de l'app, iPhone, voix).
public enum Annonce: Sendable, Equatable {
    case toi(String)            // ce qu'Orso a compris de ta phrase
    case pense(String)          // en cours
    case action(String)         // ce qu'il fait
    case reponse(String)        // résultat
    case systeme(String)        // information, blocage, erreur
    case accord(id: String, texte: String)
    case etat(String)           // repos, ecoute, reflechit, agit, accord
}

public protocol Voyant: AnyObject, Sendable {
    func annoncer(_ a: Annonce)
    func dire(_ texte: String)          // voix d'Orso (synthèse), seulement si demandé
    /// Se taire tout de suite (« stop », arrêt d'urgence).
    func taire()
    /// L'utilisateur reprend la parole (`entendu`) : se taire, sauf si c'est l'écho d'Orso lui-même.
    func interrompre(par entendu: String)
    /// Orso est en train de parler (voix Piper ou du Mac).
    var parle: Bool { get }
}

public extension Voyant {
    var parle: Bool { false }
    func taire() {}
    func interrompre(par entendu: String) { taire() }
}

// MARK: - Cerveaux (IA) et outils

/// Un bloc de résultat d'outil ou de message : texte ou image JPEG.
public enum Bloc: Sendable, Equatable {
    case texte(String)
    case image(jpeg: Data)
}

/// Définition d'un outil donné aux IA (schéma JSON en texte pour rester indépendant des fournisseurs).
public struct DefinitionOutil: Sendable, Equatable {
    public var nom: String
    public var description: String
    public var schemaJSON: String       // { "type": "object", "properties": …, "required": … }
    public init(nom: String, description: String, schemaJSON: String) { self.nom = nom; self.description = description; self.schemaJSON = schemaJSON }
}

/// Les outils d'Orso (implémentés par Agent/, appelés par les cerveaux : directement pour les API,
/// via le serveur MCP local pour les agents officiels comme Claude Code, Codex ou Gemini CLI).
/// Toutes les protections (accords, confidentialité, zones privées) sont appliquées DANS `appeler`.
public protocol Outils: AnyObject, Sendable {
    var definitions: [DefinitionOutil] { get }
    func appeler(_ nom: String, argumentsJSON: String) async throws -> [Bloc]
}

/// Un cerveau : une IA capable de mener une tâche avec les outils.
/// Une conversation = une session gardée vivante entre les tâches (contexte conservé), fermée après
/// 10 min sans échange ou sur demande.
public protocol Cerveau: AnyObject, Sendable {
    var identifiant: String { get }     // « claude-code », « codex », « ollama:qwen2.5 », « apple »…
    var nomAffiche: String { get }
    /// Destinataire réel des données (pour la politique de confidentialité) : nil si tout reste sur le Mac.
    var fournisseurDistant: String? { get }
    var prend_images: Bool { get }
    func disponible() async -> Bool
    /// Envoie un message de l'utilisateur dans la conversation en cours et attend la fin du travail.
    /// `surTexte` reçoit les messages intermédiaires de l'IA.
    func tour(_ message: [Bloc], outils: Outils, surTexte: @escaping @Sendable (String) -> Void) async throws -> String
    /// Ajoute une précision pendant qu'une tâche tourne (« joue plus vite », « non, l'autre »).
    func preciser(_ texte: String) async
    func interrompre() async
    /// Ferme la conversation (et le processus éventuel).
    func fermer() async
}
