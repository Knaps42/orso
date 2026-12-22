import Foundation

// L'écran en texte (port de `app/ecran.py`, sans AppKit : testé sur Linux).
//
// La fenêtre est lue par l'API Accessibilité de macOS (celle des lecteurs d'écran) et présentée à
// l'IA en lignes courtes, une par élément, avec une référence stable [n]. C'est plus rapide, plus
// précis et bien moins coûteux qu'une capture. Après une action, seule la différence est renvoyée.
// Les procédures apprises (`Recettes` en Python) relèvent de l'Agent et ne sont pas portées ici.

/// Constantes et fonctions de la lecture d'écran du pilotage (préfixées pour ne pas doubler Agent/Vue.swift).
public enum EcranMac {
    public static let ROLES: [String: String] = [
        "AXButton": "bouton", "AXLink": "lien", "AXTextField": "champ", "AXTextArea": "zone de texte",
        "AXSearchField": "recherche", "AXSecureTextField": "mot de passe", "AXComboBox": "liste",
        "AXPopUpButton": "menu déroulant", "AXCheckBox": "case", "AXRadioButton": "choix", "AXMenuItem": "menu",
        "AXMenuButton": "menu", "AXMenuBarItem": "menu", "AXTab": "onglet", "AXDisclosureTriangle": "flèche",
        "AXSlider": "curseur", "AXIncrementor": "compteur", "AXCell": "cellule", "AXRow": "ligne",
        "AXStaticText": "texte", "AXHeading": "titre", "AXImage": "image",
    ]
    /// Lus, mais on n'agit pas dessus (référence 0).
    public static let LECTURE: Set<String> = ["AXStaticText", "AXHeading", "AXImage"]
    public static let CHAMPS: Set<String> = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXSecureTextField"]
    public static let COCHES: Set<String> = ["AXCheckBox", "AXRadioButton"]
    /// Numéros de carte, de compte, IBAN : masqués avant tout envoi, même s'ils sont affichés.
    public static let NUMERO = Motif(#"\b(?:[A-Z]{2}\d{2}(?:[ ]?[A-Z0-9]{4}){3,7}|\d(?:[ -]?\d){11,22})\b"#)
    /// Un champ ainsi nommé est traité comme un mot de passe : sa valeur n'est jamais lue, et l'IA n'y écrit pas.
    public static let CHAMP_SECRET = Motif(#"(?i)mot de passe|password|passcode|\bcode\b|\bpin\b|\botp\b|cvv|cvc|cryptogramme|\bcarte\b|card|iban|"#
        + #"\bbic\b|expiration|secur|s[ée]curit[ée]"#)
    /// « choisir » (option d'une liste), « augmenter »/« diminuer » (AXIncrement/AXDecrement) et « valider »
    /// (AXConfirm) sont nouveaux : ils agissent par l'accessibilité, sans souris.
    public static let ACTIONS_ETAPES: Set<String> = ["clic", "double_clic", "ecrire", "remplacer", "menu", "touche", "attendre", "defiler",
                                              "choisir", "augmenter", "diminuer", "valider"]
    public static let SANS_REF: Set<String> = ["touche", "attendre", "defiler"]
    public static let MAX_CAR = 7000
    public static let NAVIGATEUR = Motif(#"(?i)safari|chrome|brave|firefox|edge|arc|opera|vivaldi|chromium"#)

    public static func masquer(_ t: String) -> String { NUMERO.remplacer(t, par: "•••") }
}

/// Un nœud lu par l'accessibilité, avant tri (rôle AX brut, position en points écran).
public struct NoeudBrut: @unchecked Sendable {
    public var ax: String
    public var nom: String
    public var valeur: String?
    public var x, y, l, h: Double
    /// Index du parent dans la liste des nœuds bruts.
    public var parent: Int?
    public var focus = false, secret = false, inactif = false
    /// L'élément d'accessibilité (AXUIElement sur Mac).
    public var el: AnyObject?
    public init(ax: String, nom: String, valeur: String? = nil, x: Double = 0, y: Double = 0, l: Double = 0, h: Double = 0,
                parent: Int? = nil, focus: Bool = false, secret: Bool = false, inactif: Bool = false, el: AnyObject? = nil) {
        self.ax = ax; self.nom = nom; self.valeur = valeur; self.x = x; self.y = y; self.l = l; self.h = h
        self.parent = parent; self.focus = focus; self.secret = secret; self.inactif = inactif; self.el = el
    }
}

/// Ce que renvoie la lecture d'une fenêtre.
public struct LectureFenetre: @unchecked Sendable {
    public var appli: String
    public var bundle: String
    public var fenetre: String
    public var bruts: [NoeudBrut]
    public var privee: Bool
    public init(appli: String, bundle: String = "", fenetre: String, bruts: [NoeudBrut], privee: Bool = false) {
        self.appli = appli; self.bundle = bundle; self.fenetre = fenetre; self.bruts = bruts; self.privee = privee
    }
}

/// Un nœud utile, avec sa signature (rôle + nom + rang parmi les homonymes), stable d'une lecture à l'autre.
public struct NoeudMac: @unchecked Sendable {
    public var brut: NoeudBrut
    public var i: Int
    public var occ = 0
    public var ref = 0
    public var cx: Double { brut.x + brut.l / 2 }
    public var cy: Double { brut.y + brut.h / 2 }
    public var nom: String { brut.nom }
    public var ax: String { brut.ax }
    public var sig: String { "\(brut.ax)\u{1}\(simple(brut.nom))\u{1}\(occ)" }

    public var element: ElementVue {
        ElementVue(ref: ref, role: brut.ax, nom: brut.nom, valeur: brut.valeur,
                   cadre: Rectangle(x: brut.x, y: brut.y, l: brut.l, h: brut.h), actif: !brut.inactif,
                   focus: brut.focus, secret: brut.secret)
    }
}

extension EcranMac {
    /// Nœuds bruts → nœuds utiles. Un texte sans nom pose son nom sur l'élément qui le contient.
    public static func preparer(_ entree: [NoeudBrut]) -> [NoeudMac] {
        var bruts = entree
        var garde: [NoeudMac] = []
        var places: [Int: Int] = [:]            // index brut → index dans garde
        for i in bruts.indices {
            var b = bruts[i]
            b.nom = masquer(b.nom.split(whereSeparator: \.isWhitespace).joined(separator: " "))
            if CHAMPS.contains(b.ax) && CHAMP_SECRET.trouve(b.nom) { b.secret = true }
            b.valeur = b.secret ? nil : b.valeur.map(masquer)
            if ["AXStaticText", "AXHeading"].contains(b.ax), b.nom.isEmpty, let v = b.valeur {
                b.nom = v.split(whereSeparator: \.isWhitespace).joined(separator: " "); b.valeur = nil
            }
            if b.ax == "AXStaticText", let p = b.parent, p >= 0, p < bruts.count, bruts[p].nom.isEmpty,
               ROLES[bruts[p].ax] != nil, !LECTURE.contains(bruts[p].ax) {
                bruts[p].nom = b.nom
                if let g = places[p], garde[g].brut.nom.isEmpty { garde[g].brut.nom = b.nom }
                continue
            }
            if ROLES[b.ax] == nil || (LECTURE.contains(b.ax) && b.nom.isEmpty) { continue }
            bruts[i] = b
            places[i] = garde.count
            garde.append(NoeudMac(brut: b, i: i))
        }
        var vus: [String: Int] = [:]
        for k in garde.indices {
            let cle = "\(garde[k].ax)\u{1}\(simple(garde[k].nom))"
            garde[k].occ = vus[cle] ?? 0
            vus[cle] = garde[k].occ + 1
        }
        return garde
    }
}

// MARK: - Lignes de texte

extension EcranMac {
    /// Une ligne par élément : « [12] bouton « Envoyer » (grisé) ».
    public static func ligne(_ e: ElementVue) -> String {
        if e.ref == 0 { return "· " + String(e.nom.prefix(200)) }
        var t = "[\(e.ref)] \(ROLES[e.role] ?? "élément") « \(e.nom.prefix(100)) »"
        if COCHES.contains(e.role) {
            t += ["1", "True", "true"].contains(e.valeur ?? "") ? " (coché)" : " (non coché)"
        } else if e.secret {
            t += " (rempli par l'utilisateur seulement)"
        } else if CHAMPS.union(["AXSlider", "AXPopUpButton", "AXIncrementor"]).contains(e.role), let v = e.valeur, !v.isEmpty {
            t += " = « \(v.prefix(120)) »"
        }
        if e.focus { t += " ← curseur ici" }
        if !e.actif { t += " (grisé)" }
        return t
    }

    /// Signatures (rôle + nom + rang) des éléments, dans l'ordre.
    static func signatures(_ elements: [ElementVue]) -> [String] {
        var vus: [String: Int] = [:]
        return elements.map { e in
            let cle = "\(e.role)\u{1}\(simple(e.nom))"
            let occ = vus[cle] ?? 0
            vus[cle] = occ + 1
            return "\(cle)\u{1}\(occ)"
        }
    }
}

extension VueFenetre {
    /// (signature, ligne), sans répéter une même ligne qui se suit.
    public func lignes() -> [(String, String)] {
        var sortie: [(String, String)] = [], avant: String?
        for (e, s) in zip(elements, EcranMac.signatures(elements)) {
            let l = EcranMac.ligne(e)
            if l != avant { sortie.append((s, l)) }
            avant = l
        }
        return sortie
    }

    public var cle: String { "\(simple(appli))\u{1}\(simple(titre))" }

    /// La fenêtre en texte pour l'IA, limitée à `maxi` caractères ; `filtre` garde les lignes qui le contiennent.
    public func texte(filtre: String? = nil, maxi: Int = EcranMac.MAX_CAR) -> String {
        if privee { return "Appli : \(appli) — fenêtre privée : seul l'utilisateur peut la lire et y agir." }
        let tete = "Appli : \(appli.isEmpty ? "?" : appli)" + (titre.isEmpty ? "" : " — fenêtre « \(titre) »")
        var ls = lignes().map { $0.1 }
        if let f = filtre.map(simple), !f.isEmpty {
            ls = ls.filter { simple($0).contains(f) }
            if ls.isEmpty { ls = ["(rien ne correspond à ce filtre)"] }
        }
        var corps: [String] = [], taille = tete.count
        for (i, l) in ls.enumerated() {
            if taille + l.count + 1 > maxi { corps.append("(… \(ls.count - i) lignes de plus : relis avec un filtre)"); break }
            corps.append(l)
            taille += l.count + 1
        }
        if ls.isEmpty { corps.append("(cette fenêtre n'expose rien en texte : utilise `voir`)") }
        return ([tete] + corps).joined(separator: "\n")
    }
}

extension EcranMac {
    /// Fenêtre « dessinée » (jeu, vidéo, toile), ou navigateur qui ne montre que sa barre d'outils :
    /// le texte ne suffit pas, il faut l'image.
    public static func estPauvre(appli: String, elements: [ElementVue]) -> Bool {
        if elements.filter({ $0.ref != 0 && !$0.nom.isEmpty }).count < 4 { return true }
        if NAVIGATEUR.trouve(appli) {
            return elements.filter { ["AXStaticText", "AXHeading", "AXLink"].contains($0.role) }.count < 5
        }
        return false
    }

    /// Ce qui a changé, en peu de mots. Une nouvelle fenêtre est montrée en entier.
    public static func difference(_ avant: VueFenetre?, _ apres: VueFenetre) -> String {
        guard let avant, avant.cle == apres.cle, !avant.privee, !apres.privee else { return "Nouvelle vue.\n" + apres.texte() }
        let la = avant.lignes(), lb = apres.lignes()
        let a = Dictionary(la, uniquingKeysWith: { x, _ in x }), b = Dictionary(lb, uniquingKeysWith: { x, _ in x })
        var dejaB = Set<String>(), dejaA = Set<String>()
        let apparus = lb.filter { a[$0.0] == nil && dejaB.insert($0.0).inserted }.map { $0.1 }
        let disparus = la.filter { b[$0.0] == nil && dejaA.insert($0.0).inserted }.map { $0.1 }
        var dejaC = Set<String>()
        let changes = lb.filter { k, l in a[k] != nil && a[k] != l && dejaC.insert(k).inserted }.map { $0.1 }
        if apparus.isEmpty && disparus.isEmpty && changes.isEmpty {
            return "Rien n'a changé dans la fenêtre : l'action n'a peut-être pas eu d'effet. Vérifie avant de continuer."
        }
        if apparus.count + disparus.count > 60 { return "Beaucoup de changements :\n" + apres.texte() }
        var parts = ["Appli : \(apres.appli) — fenêtre « \(apres.titre) »"]
        for (titre, liste, n) in [("Modifié", changes, 30), ("Apparu", apparus, 40), ("Disparu", disparus, 15)] where !liste.isEmpty {
            parts.append("\(titre) :\n" + liste.prefix(n).joined(separator: "\n") + (liste.count > n ? "\n(… et \(liste.count - n) autres)" : ""))
        }
        return parts.joined(separator: "\n")
    }
}

// MARK: - PhotoMac et références stables

/// Ce que montre la fenêtre à un instant donné.
public struct PhotoMac: @unchecked Sendable {
    public var appli: String
    public var bundle: String
    public var fenetre: String
    public var noeuds: [NoeudMac]
    public var privee: Bool
    public var vue: VueFenetre {
        let els = privee ? [] : noeuds.map(\.element)
        return VueFenetre(appli: appli, bundle: bundle, titre: fenetre, elements: els,
                          pauvre: privee ? false : EcranMac.estPauvre(appli: appli, elements: els), privee: privee)
    }
    public var actifs: [NoeudMac] { noeuds.filter { $0.ref != 0 } }
}

/// Références stables pendant une tâche : [12] désigne le même bouton tant qu'il existe.
public final class VueEcran: @unchecked Sendable {
    let lire: () throws -> LectureFenetre
    var refs: [String: Int] = [:]
    var sigs: [Int: String] = [:]
    var suivant = 1
    public private(set) var derniere: PhotoMac?
    var vus: [Int: (Double, Double)] = [:]
    /// Pause (remplaçable dans les essais).
    public var dormir: (Double) -> Void = { Thread.sleep(forTimeInterval: $0) }
    public var horloge: () -> Double = { ProcessInfo.processInfo.systemUptime }

    public init(lire: @escaping () throws -> LectureFenetre) { self.lire = lire }

    public func oublier() { refs = [:]; sigs = [:]; suivant = 1; derniere = nil; vus = [:] }

    public func photographier() throws -> PhotoMac {
        let l = try lire()
        if l.privee {
            return PhotoMac(appli: EcranMac.masquer(l.appli), bundle: l.bundle, fenetre: "", noeuds: [], privee: true)
        }
        var noeuds = EcranMac.preparer(l.bruts)
        for k in noeuds.indices where !EcranMac.LECTURE.contains(noeuds[k].ax) {
            let sig = simple(l.appli) + "\u{1}" + noeuds[k].sig
            if refs[sig] == nil { refs[sig] = suivant; sigs[suivant] = sig; suivant += 1 }
            noeuds[k].ref = refs[sig]!
        }
        return PhotoMac(appli: EcranMac.masquer(l.appli), bundle: l.bundle, fenetre: EcranMac.masquer(l.fenetre), noeuds: noeuds, privee: false)
    }

    /// Ce que l'IA a vu : la référence vaut pour cet élément, à cet endroit.
    @discardableResult
    public func montrer(_ p: PhotoMac) -> PhotoMac {
        derniere = p
        for n in p.actifs { vus[n.ref] = (n.cx, n.cy) }
        return p
    }

    public func regarder() throws -> PhotoMac { montrer(try photographier()) }

    /// Le nœud vivant désigné par [ref], relu à l'instant. Jamais un autre à sa place.
    public func retrouver(_ ref: Int) throws -> (NoeudMac, PhotoMac) {
        guard sigs[ref] != nil else { throw ErreurMac.refus("référence [\(ref)] inconnue : relis l'écran avec `regarder`") }
        let p = try photographier()
        if p.privee { throw ErreurMac.prive }
        guard let n = p.noeuds.first(where: { $0.ref == ref }) else {
            throw ErreurMac.refus("l'élément [\(ref)] n'est plus à l'écran : relis avec `regarder`")
        }
        if let vu = vus[ref], abs(vu.0 - n.cx) > 40 || abs(vu.1 - n.cy) > 40 {
            throw ErreurMac.refus("l'élément [\(ref)] a bougé depuis ta lecture : relis avec `regarder` avant d'agir")
        }
        return (n, p)
    }

    /// Attend que la fenêtre cesse de changer (une page qui charge), puis renvoie ce qu'elle montre.
    public func stabiliser(verifier: () throws -> Void = {}, maxi: Double = 3) throws -> PhotoMac {
        let fin = horloge() + maxi
        var avant: String?
        dormir(0.15)
        while true {
            try verifier()
            let p = try photographier()
            let emp = p.vue.cle + "\u{2}" + p.vue.lignes().map { $0.1 }.joined(separator: "\n")
            if emp == avant || horloge() > fin { return p }
            avant = emp
            dormir(0.25)
        }
    }
}

// MARK: - Étapes

extension EcranMac {
    /// Description d'une étape pour l'utilisateur.
    public static func libelle(_ e: EtapeElement, nom: String? = nil) -> String {
        let n = nom.map { " « \($0.prefix(60)) »" } ?? " [\(e.ref)]"
        let t = e.texte ?? ""
        switch e.action {
        case "clic": return "cliquer sur\(n)"
        case "double_clic": return "double-cliquer sur\(n)"
        case "menu": return "ouvrir le menu de\(n)"
        case "ecrire": return "écrire « \(t.prefix(80)) » dans\(n)"
        case "remplacer": return "remplacer\(n) par « \(t.prefix(80)) »"
        case "touche": return "touche \(t)"
        case "attendre": return "attendre \(t.isEmpty ? "1" : t) s"
        case "defiler": return "défiler \(t.isEmpty ? "vers le bas" : t)"
        case "choisir": return "choisir « \(t.prefix(80)) » dans\(n)"
        case "augmenter": return "augmenter\(n)"
        case "diminuer": return "diminuer\(n)"
        case "valider": return "valider\(n)"
        default: return e.action
        }
    }

    public static func verifierEtapes(_ etapes: [EtapeElement]) throws {
        guard (1...15).contains(etapes.count) else { throw ErreurMac.refus("donne de 1 à 15 étapes") }
        for (i, e) in etapes.enumerated() {
            guard ACTIONS_ETAPES.contains(e.action) else {
                throw ErreurMac.refus("étape \(i + 1) : action inconnue (au choix : \(ACTIONS_ETAPES.sorted().joined(separator: ", ")))")
            }
            if !SANS_REF.contains(e.action) && e.ref <= 0 { throw ErreurMac.refus("étape \(i + 1) : il faut la référence [n] de l'élément") }
            if ["ecrire", "remplacer", "touche", "choisir"].contains(e.action) && (e.texte ?? "").isEmpty {
                throw ErreurMac.refus("étape \(i + 1) : il faut un texte")
            }
        }
    }
}

