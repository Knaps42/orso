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
    public init(ref: Int, role: String, nom: String, valeur: String? = nil, cadre: Rectangle, actif: Bool = true) {
        self.ref = ref; self.role = role; self.nom = nom; self.valeur = valeur; self.cadre = cadre; self.actif = actif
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
public enum ActionMac: Sendable, Equatable {
    case clic(Point, bouton: String = "left", fois: Int = 1, touches: String? = nil)
    case glisser(de: Point, vers: Point)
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
}
