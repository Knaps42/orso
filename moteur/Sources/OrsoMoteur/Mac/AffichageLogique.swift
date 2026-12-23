import Foundation

// Logique de l'AFFICHAGE d'Orso (bulle, orbe, curseur, captures d'audit) SANS AppKit : elle compile et se
// teste sur Linux (AuditVisuelTests). Le dessin lui-même est dans mac/bulle.swift (bulle et orbe, SwiftUI),
// Mac/Curseur.swift (curseur d'Orso) et Mac/CaptureAudit.swift (captures), qui s'appuient sur ces calculs.
//
// Remarques de l'utilisateur (version 0.91) à l'origine de ce fichier :
// - « le curseur change à gauche, à droite, à gauche, à droite » : étiquette toujours du même côté
//   (`PlacementEtiquette`), qui ne bascule qu'au bord de l'écran, avec hystérésis ;
// - « tes bulles sont coupées, mal cadrées » : la taille de la fenêtre est CALCULÉE avec les mêmes mesures
//   que le dessin (`GabaritBulle`), au lieu d'être lue après coup (fittingSize en retard d'un tour : texte coupé) ;
// - « ne plus écrire ce que moi je te disais » : plus de carte qui recopie ta phrase (`PileBulle`).

// MARK: - étiquette du curseur d'Orso

public enum CoteEtiquette: String, Sendable, Equatable {
    case droite, gauche
}

/// Côté de l'étiquette du curseur d'Orso (le nom de la tâche, à côté de l'anneau). À DROITE par défaut ;
/// elle passe à gauche seulement si, à droite, elle sortirait de l'écran, et ne revient à droite qu'une fois
/// le curseur revenu dans la moitié gauche de l'écran : jamais d'aller-retour quand il clique près du bord.
public struct PlacementEtiquette: Sendable, Equatable {
    /// Distance entre le centre de l'anneau et le bord intérieur de l'étiquette (rayon 15 + 6 d'espace).
    public static let ecart: Double = 21
    /// Distance minimale entre l'étiquette et le bord de l'écran.
    public static let marge: Double = 8

    public private(set) var cote: CoteEtiquette = .droite
    public init(cote: CoteEtiquette = .droite) { self.cote = cote }

    /// Côté pour un curseur en `x` (points écran) dont l'étiquette fait `largeur`, sur un écran de `minX` à `maxX`.
    @discardableResult
    public mutating func placer(x: Double, largeur: Double, minX: Double, maxX: Double) -> CoteEtiquette {
        let tientADroite = x + Self.ecart + largeur <= maxX - Self.marge
        let tientAGauche = x - Self.ecart - largeur >= minX + Self.marge
        switch cote {
        case .droite:
            if !tientADroite && tientAGauche { cote = .gauche }
        case .gauche:
            // retour à droite seulement loin du bord droit (moitié gauche de l'écran), ou si à gauche elle sortirait
            if tientADroite && (x <= (minX + maxX) / 2 || !tientAGauche) { cote = .droite }
        }
        return cote
    }

    /// Bord gauche de l'étiquette, par rapport au centre de l'anneau.
    public static func decalage(_ cote: CoteEtiquette, largeur: Double) -> Double {
        cote == .droite ? ecart : -ecart - largeur
    }
}

// MARK: - cartes de la bulle

/// Sorte d'une carte de la bulle. Il n'y a plus de carte « toi » : ta phrase n'est jamais recopiée à l'écran
/// (l'orbe montre seulement qu'Orso t'écoute, puis qu'il travaille).
public enum SorteCarte: String, Sendable, Equatable {
    case action, reponse, systeme
}

public struct CarteBulle: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let sorte: SorteCarte
    public let texte: String
    public let depuis: Date
    public init(sorte: SorteCarte, texte: String, depuis: Date = Date()) {
        id = UUID(); self.sorte = sorte; self.texte = texte; self.depuis = depuis
    }
}

/// Ce que montre la bulle : l'état du moment (orbe, carte d'état) et les cartes (action, réponse, info),
/// d'après les messages du moteur (mêmes messages que l'ancien voyant.py, voir mac/moteur_swift.swift) :
///   {"etat": "repos|ecoute|reflechit|agit|accord", "texte": "…", "sorte": "toi|pense"}   {"bulle": "…", "qui": "claude|systeme"}
public struct PileBulle: Sendable, Equatable {
    public static let MAX_CARTES = 3
    public static let ETATS: Set<String> = ["repos", "ecoute", "reflechit", "agit", "accord"]

    public private(set) var etat = "repos"
    /// Texte de la carte d'état (vide : pas de carte d'état).
    public private(set) var vivant = ""
    /// L'orbe est affichée (il écoute, réfléchit, agit ou attend ton accord).
    public private(set) var orbe = false
    public private(set) var cartes: [CarteBulle] = []
    /// Un clic a gardé les réponses à l'écran.
    public var gardee = false
    /// Dernier texte affiché (pas deux fois la même carte d'affilée).
    private var derniere = ""

    public init() {}

    public var visible: Bool { orbe || !vivant.isEmpty || !cartes.isEmpty }
    public var aDesReponses: Bool { cartes.contains { $0.sorte == .reponse || $0.sorte == .systeme } }

    /// Applique un message du moteur. Renvoie les cartes ajoutées (la bulle les fait expirer).
    @discardableResult
    public mutating func recevoir(_ m: [String: Any], maintenant: Date = Date()) -> [CarteBulle] {
        var ajoutees: [CarteBulle] = []
        if let brut = m["etat"] as? String {
            let nouvel = PileBulle.ETATS.contains(brut) ? brut : "repos"
            let texte = BulleAffichee.propre((m["texte"] as? String) ?? "")
            let sorte = (m["sorte"] as? String) ?? ""
            etat = nouvel
            switch nouvel {
            case "repos":
                vivant = ""
                orbe = false
            case "ecoute":
                vivant = ""                 // il t'écoute : l'orbe seule, sans un mot
                orbe = true
            case "reflechit":
                orbe = true                 // l'orbe (violette) montre qu'il travaille
                // ta phrase marque une nouvelle demande (les anciennes réponses s'en vont) mais n'est JAMAIS affichée
                if sorte == "toi" { nouvelleDemande() }
                vivant = sorte == "pense" && !texte.isEmpty ? texte : ""
            case "agit":
                orbe = true
                vivant = ""
                if !texte.isEmpty, let c = ajouter(.action, texte, maintenant) { ajoutees.append(c) }
            case "accord":
                orbe = true
                vivant = texte.isEmpty ? "J'attends ton feu vert" : texte
            default:
                break
            }
        }
        if let brut = m["bulle"] as? String {
            let t = BulleAffichee.propre(brut)
            let qui = (m["qui"] as? String) ?? "claude"
            if qui == "toi" {
                nouvelleDemande()           // ta phrase : jamais recopiée dans une carte
            } else if !t.isEmpty, let c = ajouter(qui == "systeme" ? .systeme : .reponse, t, maintenant) {
                ajoutees.append(c)
            }
        }
        return ajoutees
    }

    /// Nouvelle demande : les réponses précédentes s'en vont (l'action en cours reste, elle sera remplacée).
    mutating func nouvelleDemande() {
        cartes.removeAll { $0.sorte == .reponse || $0.sorte == .systeme }
        gardee = false
        derniere = ""
    }

    mutating func ajouter(_ sorte: SorteCarte, _ texte: String, _ maintenant: Date) -> CarteBulle? {
        guard texte != derniere else { return nil }
        derniere = texte
        if sorte == .action { cartes.removeAll { $0.sorte == .action } }      // action remplacée sur place
        let c = CarteBulle(sorte: sorte, texte: texte, depuis: maintenant)
        cartes.append(c)
        if cartes.count > PileBulle.MAX_CARTES { cartes.removeFirst(cartes.count - PileBulle.MAX_CARTES) }
        return c
    }

    public mutating func retirer(_ id: UUID) {
        guard let c = cartes.first(where: { $0.id == id }) else { return }
        cartes.removeAll { $0.id == id }
        if derniere == c.texte { derniere = "" }
    }

    /// « Cache la bulle », second clic, plein écran : plus aucune carte (l'orbe suit l'état).
    public mutating func viderCartes() {
        cartes.removeAll()
        gardee = false
        derniere = ""
    }

    /// Durée d'affichage avant l'effacement automatique.
    public static func duree(_ c: CarteBulle) -> Double {
        c.sorte == .action ? 6 : BulleAffichee.duree(caracteres: c.texte.count)
    }

    /// Ce que le moteur apprend de la bulle (`Voyant.bulleAffichee`).
    public var resume: BulleAffichee {
        BulleAffichee(textes: cartes.map(\.texte), depuis: cartes.map(\.depuis).min(), gardee: gardee)
    }
}

// MARK: - gabarit de la bulle (tailles exactes)

/// Toutes les mesures de la bulle, partagées par le dessin (SwiftUI) et le calcul de la taille de la fenêtre :
/// la fenêtre a TOUJOURS la taille du dessin, marges des ombres comprises (rien n'est rogné).
public enum GabaritBulle {
    /// Marge transparente autour de la pile : l'ombre des cartes (rayon 7, décalée de 3) n'y touche jamais le bord.
    public static let marge: Double = 20
    public static let ombre: Double = 7
    public static let ombreY: Double = 3
    /// Marges intérieures d'une carte (constantes, quelle que soit la longueur du texte).
    public static let interieurH: Double = 14
    public static let interieurV: Double = 11
    public static let icone: Double = 20
    public static let espaceIcone: Double = 10
    /// Place de l'épingle (carte gardée par un clic), espace compris.
    public static let epingle: Double = 18
    /// Place à droite du texte qui défile, pour la barre de défilement (jamais sur le texte, même les barres
    /// toujours visibles de 15 points).
    public static let barre: Double = 16
    public static let espacement: Double = 8
    public static let rayon: Double = 18
    /// Orbe seule : diamètre de l'anneau et cadre carré qui contient tout son halo (jamais rogné).
    public static let orbe: Double = 28
    public static let cadreOrbe: Double = 56
    /// Hauteur d'une ligne ajoutée à la mesure du texte (la police de SwiftUI peut dépasser d'un point).
    public static let jeu: Double = 4

    /// Largeur du texte selon sa longueur : étroite pour une phrase, plus large pour une longue réponse.
    public static func largeurTexte(caracteres n: Int) -> Double { n < 160 ? 380 : n < 600 ? 440 : 520 }

    /// Hauteur maximale du texte d'une carte seule : 70 % de la hauteur visible de l'écran, moins le cadre
    /// de la carte et les marges.
    public static func hauteurTexteMax(ecran h: Double) -> Double {
        max(160, (h * 0.70).rounded(.down) - 2 * interieurV - 2 * marge)
    }

    /// Mesure d'un texte : sa hauteur à la largeur commune, et sa largeur s'il tient sur une ligne.
    public struct Mesure: Sendable, Equatable {
        public var hauteur: Double
        public var largeurLigne: Double
        public init(hauteur: Double, largeurLigne: Double) { self.hauteur = hauteur; self.largeurLigne = largeurLigne }
    }

    public struct Bloc: Sendable, Equatable {
        /// Hauteur visible du texte (≤ plafond ; au-delà il défile).
        public var hauteurTexte: Double
        public var defile: Bool
        /// Hauteur de la carte (marges intérieures comprises).
        public var hauteur: Double
    }

    public struct Disposition: Sendable, Equatable {
        /// Largeur de la colonne de texte, la même pour toutes les cartes.
        public var largeurTexte: Double
        /// Largeur de toutes les cartes (une pile bien alignée).
        public var largeurCarte: Double
        public var blocs: [Bloc]
        public var orbe: Bool
        /// Taille de la fenêtre, marges comprises.
        public var largeur: Double
        public var hauteur: Double
        public static let vide = Disposition(largeurTexte: 0, largeurCarte: 0, blocs: [], orbe: false, largeur: 0, hauteur: 0)
    }

    /// Dispose la pile : `mesures` (une par carte, de haut en bas, mesurées à `largeurTexte`), l'orbe au-dessus si
    /// `orbe`, `hauteurMax` = `hauteurTexteMax` de l'écran, `epingle` : une carte est gardée par un clic.
    public static func disposer(_ mesures: [Mesure], largeurTexte: Double, orbe: Bool, hauteurMax: Double,
                                epingle: Bool = false) -> Disposition {
        guard orbe || !mesures.isEmpty else { return .vide }
        let plafond = BulleAffichee.hauteurParCarte(total: hauteurMax, cartes: mesures.count, marge: 2 * interieurV,
                                                    espace: espacement, reserve: orbe ? cadreOrbe + espacement : 0)
        var blocs: [Bloc] = []
        for m in mesures {
            let defile = m.hauteur > plafond
            let h = defile ? plafond : m.hauteur
            blocs.append(Bloc(hauteurTexte: h, defile: defile, hauteur: (max(icone, h) + 2 * interieurV).rounded(.up)))
        }
        // colonne de texte : la ligne la plus longue si tout tient sur une ligne, sinon la largeur commune
        let colonne = min(largeurTexte, mesures.map(\.largeurLigne).max() ?? 0).rounded(.up)
        let defileUne = blocs.contains { $0.defile }
        let carte = mesures.isEmpty ? 0
            : 2 * interieurH + icone + espaceIcone + colonne + (defileUne ? barre : 0) + (epingle ? GabaritBulle.epingle : 0)
        let elements = blocs.count + (orbe ? 1 : 0)
        let hauteur = 2 * marge + (orbe ? cadreOrbe : 0) + blocs.map(\.hauteur).reduce(0, +)
            + Double(max(0, elements - 1)) * espacement
        let largeur = 2 * marge + max(carte, orbe ? cadreOrbe : 0)
        return Disposition(largeurTexte: colonne, largeurCarte: carte, blocs: blocs, orbe: orbe,
                           largeur: largeur.rounded(.up), hauteur: hauteur.rounded(.up))
    }

    /// Diamètre extérieur du halo de l'orbe pour un niveau de voix de 0 à 1 : toujours dans `cadreOrbe`.
    public static func halo(niveau: Double) -> Double {
        let n = min(1, max(0, niveau))
        return orbe * (1.25 + 0.6 * n)            // 35 à 52 points, dans un cadre de 56
    }
}

// MARK: - place de la bulle

/// Coin par lequel la bulle tient à l'écran : en haut à DROITE (comme les notifications) quand elle est dans la
/// moitié droite de l'écran, en haut à gauche sinon. Une carte plus large ou plus étroite garde ainsi son bord
/// extérieur immobile : la bulle ne saute plus de gauche à droite d'une réponse à l'autre.
public struct AncrageBulle: Sendable, Equatable {
    public var aDroite: Bool
    /// Point d'ancrage (repère de l'écran, y vers le haut comme AppKit) : coin haut-droit ou haut-gauche de la fenêtre.
    public var x: Double
    public var haut: Double
    public init(aDroite: Bool, x: Double, haut: Double) { self.aDroite = aDroite; self.x = x; self.haut = haut }

    /// Ancrage par défaut : en haut à droite de la zone visible de l'écran (`maxX`, `maxY` = bas de la barre des
    /// menus), la marge transparente débordant au plus (pile visible à 10 et 12 points des bords).
    public static func parDefaut(maxX: Double, maxY: Double) -> AncrageBulle {
        AncrageBulle(aDroite: true, x: maxX + debordX, haut: maxY + debordY)
    }

    /// Ancrage d'une fenêtre posée à la main (après un glisser).
    public static func depuis(cadre x: Double, _ y: Double, _ l: Double, _ h: Double, ecranMinX: Double, ecranMaxX: Double) -> AncrageBulle {
        let aDroite = x + l / 2 > (ecranMinX + ecranMaxX) / 2
        return AncrageBulle(aDroite: aDroite, x: aDroite ? x + l : x, haut: y + h)
    }

    /// La marge transparente de la fenêtre (ombres) peut déborder de la zone visible de l'écran de ces quelques
    /// points : la pile visible reste à `marge - debord` points du bord (comme une notification).
    public static let debordX: Double = 10
    public static let debordY: Double = 8

    /// Cadre de la fenêtre de taille `l`×`h` (origine en bas à gauche) : la pile visible reste dans la zone
    /// visible de l'écran (seule la marge transparente peut en déborder, de `debordX` / `debordY` au plus).
    public func cadre(_ l: Double, _ h: Double, ecran: (x: Double, y: Double, l: Double, h: Double),
                      debordX dx: Double = AncrageBulle.debordX, debordY dy: Double = AncrageBulle.debordY) -> (x: Double, y: Double, l: Double, h: Double) {
        let zone = (x: ecran.x - dx, y: ecran.y - dy, l: ecran.l + 2 * dx, h: ecran.h + 2 * dy)
        let lf = min(l, zone.l), hf = min(h, zone.h)
        var x0 = aDroite ? x - lf : x
        var y0 = haut - hf
        x0 = min(max(x0, zone.x), zone.x + zone.l - lf)
        y0 = min(max(y0, zone.y), zone.y + zone.h - hf)
        return (x0, y0, lf, hf)
    }

    public var tableau: [Double] { [x, haut, aDroite ? 1 : 0] }
    public static func depuis(tableau t: [Double]) -> AncrageBulle? {
        guard t.count == 3, t.allSatisfy({ $0.isFinite }) else { return nil }
        return AncrageBulle(aDroite: t[2] > 0.5, x: t[0], haut: t[1])
    }
}

// MARK: - captures pour l'audit visuel

/// Une fenêtre d'Orso dans une capture d'audit (points écran, origine en haut à gauche).
public struct CadreAudit: Sendable, Equatable {
    public var nom: String
    public var x, y, l, h: Double
    public var niveau: Int
    public var opacite: Double
    /// Comment son image a été obtenue : « serveur » (composée par macOS, la vérité), « vue » (redessinée par
    /// SwiftUI), « calques » (Core Animation), ou « aucune ».
    public var methode: String
    public init(nom: String, x: Double, y: Double, l: Double, h: Double, niveau: Int = 0, opacite: Double = 1, methode: String = "serveur") {
        self.nom = nom; self.x = x; self.y = y; self.l = l; self.h = h; self.niveau = niveau; self.opacite = opacite; self.methode = methode
    }
    public var json: [String: Any] {
        ["nom": nom, "x": x, "y": y, "l": l, "h": h, "niveau": niveau, "opacite": (opacite * 100).rounded() / 100, "methode": methode]
    }
    var court: String { "\(nom) \(Int(l))×\(Int(h)) en (\(Int(x)),\(Int(y)))" + (methode == "serveur" ? "" : " [\(methode)]") }
}

/// Capture d'audit : l'image PNG et les cadres des fenêtres d'Orso. `png` vide : rien d'Orso n'était affiché.
public struct CaptureAudit: Sendable, Equatable {
    public var png: Data
    public var largeur: Int
    public var hauteur: Int
    /// Pixels par point.
    public var echelle: Double
    public var cadres: [CadreAudit]
    /// Zone couverte par l'image (points écran, origine en haut à gauche).
    public var zone: Rectangle
    public init(png: Data, largeur: Int, hauteur: Int, echelle: Double, cadres: [CadreAudit], zone: Rectangle) {
        self.png = png; self.largeur = largeur; self.hauteur = hauteur; self.echelle = echelle; self.cadres = cadres; self.zone = zone
    }
    /// Une ligne pour le journal des irritants (bornée).
    public var resume: String {
        cadres.isEmpty ? "aucune fenêtre d'Orso affichée" : cadres.map(\.court).joined(separator: " ; ")
    }
    public var json: [String: Any] {
        ["taille_px": [largeur, hauteur], "echelle": echelle, "cadres": cadres.map(\.json),
         "zone": ["x": zone.x, "y": zone.y, "l": zone.l, "h": zone.h]]
    }
}

/// Captures d'audit gardées pour l'audit de la nuit : ~/.pilote-mac/audit/ (0700), PNG en 0600, 20 fichiers
/// au plus (les plus anciens partent), 7 jours au plus, effacées par « oublie tout ». Seulement les fenêtres
/// d'Orso (bulle, orbe, curseurs), jamais le reste de l'écran.
public enum AuditVisuel {
    public static let MAX_FICHIERS = 20
    public static let DUREE: TimeInterval = 7 * 24 * 3600

    public static func dossier(_ racine: URL) -> URL { racine.appendingPathComponent("audit") }

    static func nom(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return "capture-" + f.string(from: d)
    }

    /// Écrit l'image (0600) et ne garde que les `maximum` plus récentes de moins de 7 jours. Renvoie le fichier.
    @discardableResult
    public static func enregistrer(_ png: Data, dans dossier: URL, maintenant: Date, maximum: Int = MAX_FICHIERS) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: dossier, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dossier.path)
        let base = nom(maintenant)
        var f = dossier.appendingPathComponent(base + ".png")
        var i = 2
        while fm.fileExists(atPath: f.path) && i < 100 {
            f = dossier.appendingPathComponent("\(base)-\(i).png")
            i += 1
        }
        try ecrireFichierPrive(png, f)
        purger(dossier, maintenant: maintenant, maximum: maximum)
        return f
    }

    /// Captures présentes, de la plus ancienne à la plus récente (le nom porte la date).
    public static func captures(_ dossier: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: dossier, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("capture-") && $0.pathExtension == "png" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    public static func purger(_ dossier: URL, maintenant: Date, maximum: Int = MAX_FICHIERS) {
        let fm = FileManager.default
        var liste = captures(dossier)
        let limite = nom(maintenant.addingTimeInterval(-DUREE))
        for f in liste where f.lastPathComponent < limite { try? fm.removeItem(at: f) }
        liste = captures(dossier)
        if liste.count > maximum {
            for f in liste.prefix(liste.count - maximum) { try? fm.removeItem(at: f) }
        }
    }

    /// « Oublie tout » : les captures partent avec le reste.
    public static func toutEffacer(_ racine: URL) {
        try? FileManager.default.removeItem(at: dossier(racine))
    }
}
