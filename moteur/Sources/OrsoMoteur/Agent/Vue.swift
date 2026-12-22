import Foundation

// La fenêtre active en texte pour les cerveaux : port de `Photo`, `Vue.difference`, `libelle` et
// `verifier_etapes` (app/ecran.py). La lecture elle-même (accessibilité) et les références stables [n]
// sont faites par Mac/ (`Mains.lireFenetre`) ; ici : mise en forme, masquage, différences, sécurité.

let ROLES_AX: [String: String] = [
    "AXButton": "bouton", "AXLink": "lien", "AXTextField": "champ", "AXTextArea": "zone de texte",
    "AXSearchField": "recherche", "AXSecureTextField": "mot de passe", "AXComboBox": "liste",
    "AXPopUpButton": "menu déroulant", "AXCheckBox": "case", "AXRadioButton": "choix", "AXMenuItem": "menu",
    "AXMenuButton": "menu", "AXMenuBarItem": "menu", "AXTab": "onglet", "AXDisclosureTriangle": "flèche",
    "AXSlider": "curseur", "AXIncrementor": "compteur", "AXCell": "cellule", "AXRow": "ligne",
    "AXStaticText": "texte", "AXHeading": "titre", "AXImage": "image"]
let LECTURE: Set<String> = ["AXStaticText", "AXHeading", "AXImage", "texte", "titre", "image"]
let CHAMPS: Set<String> = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXSecureTextField",
                           "champ", "zone de texte", "recherche", "mot de passe", "liste"]
let COCHES: Set<String> = ["AXCheckBox", "AXRadioButton", "case", "choix"]
let AVEC_VALEUR: Set<String> = CHAMPS.union(["AXSlider", "AXPopUpButton", "AXIncrementor", "curseur", "menu déroulant", "compteur"])
/// Numéros de carte, de compte, IBAN : masqués avant tout envoi, même s'ils sont affichés.
let NUMERO = Motif(#"\b(?:[A-Z]{2}\d{2}(?:[ ]?[A-Z0-9]{4}){3,7}|\d(?:[ -]?\d){11,22})\b"#)
/// Un champ ainsi nommé est un mot de passe : sa valeur n'est jamais lue, et Orso n'y écrit jamais.
let CHAMP_MOT_DE_PASSE = Motif(#"(?i)mot de passe|password|passcode|passphrase|\bpin\b|cvv|cvc|cryptogramme|\bcarte\b|card|iban|\bbic\b|expiration"#)
/// Un champ ainsi nommé attend un code à usage unique : Orso ne le remplit qu'avec un code dicté par l'utilisateur.
let CHAMP_CODE = Motif(#"(?i)\bcode\b|\botp\b|one.time|v[ée]rification|verification|\bsms\b|2fa|authenticat|secur|s[ée]curit[ée]"#)
let NAVIGATEUR = Motif(#"(?i)safari|chrome|brave|firefox|edge|arc|opera|vivaldi|chromium"#)
public let MAX_CAR = 7000

func masquer(_ t: String) -> String { NUMERO.remplacer(t, par: "•••") }

public enum GenreChamp: Equatable, Sendable { case normal, motDePasse, code }

/// Un élément lu, prêt à être montré au cerveau.
public struct Noeud: Equatable, Sendable {
    public var element: ElementVue
    public var nom: String
    public var valeur: String?
    public var role: String             // rôle brut (AX… ou déjà en français)
    public var genre: GenreChamp
    public var occ: Int                 // rang parmi les homonymes (même rôle, même nom) : stable d'une lecture à l'autre
    public var lecture: Bool { LECTURE.contains(role) }
    public var ref: Int { element.ref }
    public var sig: String { "\(role)\u{0}\(simple(nom))\u{0}\(occ)" }
    public var centre: Point { element.cadre.centre }
}

/// Ce que montre la fenêtre active à un instant donné (équivalent de `Photo`).
public struct Photo: Sendable {
    public var appli: String
    public var fenetre: String
    public var noeuds: [Noeud]
    public var privee: Bool
    var pauvreMac: Bool
    public var cle: String { simple(appli) + "\u{0}" + simple(fenetre) }

    public init(_ v: VueFenetre) {
        appli = masquer(v.appli); fenetre = masquer(v.titre); privee = v.privee; pauvreMac = v.pauvre
        var vus: [String: Int] = [:]
        noeuds = v.elements.map { e in
            let nom = masquer(e.nom.split(whereSeparator: { $0.isWhitespace }).joined(separator: " "))
            var genre = GenreChamp.normal
            if e.role == "AXSecureTextField" || e.role == "mot de passe" { genre = .motDePasse }
            else if CHAMPS.contains(e.role) && CHAMP_MOT_DE_PASSE.trouve(nom) { genre = .motDePasse }
            else if CHAMPS.contains(e.role) && CHAMP_CODE.trouve(nom) { genre = .code }
            let k = e.role + "\u{0}" + simple(nom)
            let occ = vus[k, default: 0]
            vus[k] = occ + 1
            return Noeud(element: e, nom: nom, valeur: genre == .normal ? e.valeur.map(masquer) : nil, role: e.role, genre: genre, occ: occ)
        }
    }

    public var actifs: [Noeud] { noeuds.filter { !$0.lecture } }

    func ligne(_ n: Noeud) -> String {
        if n.lecture { return "· " + String(n.nom.prefix(200)) }
        var t = "[\(n.ref)] \(ROLES_AX[n.role] ?? (n.role.hasPrefix("AX") ? "élément" : n.role)) « \(n.nom.prefix(100)) »"
        if COCHES.contains(n.role) {
            t += ["1", "true", "True"].contains(n.valeur ?? "") ? " (coché)" : " (non coché)"
        } else if n.genre == .motDePasse {
            t += " (rempli par l'utilisateur seulement)"
        } else if n.genre == .code {
            t += " (code : seulement s'il est dicté par l'utilisateur)"
        } else if AVEC_VALEUR.contains(n.role), let v = n.valeur, !v.isEmpty {
            t += " = « \(v.prefix(120)) »"
        }
        if !n.element.actif { t += " (grisé)" }
        return t
    }

    func lignes() -> [(Noeud, String)] {
        var sortie: [(Noeud, String)] = []
        var avant: String?
        for n in noeuds where !(n.lecture && n.nom.isEmpty) {
            let l = ligne(n)
            if l != avant { sortie.append((n, l)) }        // un même texte répété ne sert à rien
            avant = l
        }
        return sortie
    }

    public func texte(filtre: String? = nil, maxi: Int = MAX_CAR) -> String {
        let tete = "Appli : \(appli.isEmpty ? "?" : appli)" + (fenetre.isEmpty ? "" : " — fenêtre « \(fenetre) »")
        var ls = lignes().map(\.1)
        if let f = filtre.map(simple), !f.isEmpty {
            ls = ls.filter { simple($0).contains(f) }
            if ls.isEmpty { ls = ["(rien ne correspond à ce filtre)"] }
        }
        var corps: [String] = [], taille = tete.count
        for (i, l) in ls.enumerated() {
            if taille + l.count + 1 > maxi {
                corps.append("(… \(ls.count - i) lignes de plus : relis avec un filtre)")
                break
            }
            corps.append(l)
            taille += l.count + 1
        }
        if ls.isEmpty { corps.append("(cette fenêtre n'expose rien en texte : utilise `voir`)") }
        return ([tete] + corps).joined(separator: "\n")
    }

    /// Fenêtre « dessinée » (jeu, vidéo), ou navigateur qui ne montre que sa barre d'outils : il faut l'image.
    public var pauvre: Bool {
        if pauvreMac { return true }
        if actifs.filter({ !$0.nom.isEmpty }).count < 4 { return true }
        if NAVIGATEUR.trouve(appli) {
            return noeuds.filter { ["AXStaticText", "AXHeading", "AXLink", "texte", "titre", "lien"].contains($0.role) }.count < 5
        }
        return false
    }

    /// Ce qui a changé, en peu de mots. Une nouvelle fenêtre est montrée en entier.
    public static func difference(_ avant: Photo?, _ apres: Photo) -> String {
        guard let avant, avant.cle == apres.cle else { return "Nouvelle vue.\n" + apres.texte() }
        var a: [String: String] = [:], ordreA: [String] = []
        for (n, l) in avant.lignes() where a[n.sig] == nil { a[n.sig] = l; ordreA.append(n.sig) }
        var b: [String: String] = [:], ordreB: [String] = []
        for (n, l) in apres.lignes() where b[n.sig] == nil { b[n.sig] = l; ordreB.append(n.sig) }
        let apparus = ordreB.filter { a[$0] == nil }.map { b[$0]! }
        let disparus = ordreA.filter { b[$0] == nil }.map { a[$0]! }
        let changes = ordreB.filter { a[$0] != nil && a[$0] != b[$0] }.map { b[$0]! }
        if apparus.isEmpty && disparus.isEmpty && changes.isEmpty {
            return "Rien n'a changé dans la fenêtre : l'action n'a peut-être pas eu d'effet. Vérifie avant de continuer."
        }
        if apparus.count + disparus.count > 60 { return "Beaucoup de changements :\n" + apres.texte() }
        var parts = ["Appli : \(apres.appli) — fenêtre « \(apres.fenetre) »"]
        for (titre, liste, n) in [("Modifié", changes, 30), ("Apparu", apparus, 40), ("Disparu", disparus, 15)] where !liste.isEmpty {
            parts.append("\(titre) :\n" + liste.prefix(n).joined(separator: "\n") + (liste.count > n ? "\n(… et \(liste.count - n) autres)" : ""))
        }
        return parts.joined(separator: "\n")
    }
}

// MARK: - étapes de l'outil agir_sur

let ACTIONS_ETAPE: Set<String> = ["clic", "double_clic", "ecrire", "remplacer", "menu", "touche", "attendre", "defiler"]
let SANS_REF: Set<String> = ["touche", "attendre", "defiler"]

public struct Etape: Equatable, Sendable {
    public var ref: Int?
    public var action: String
    public var texte: String
    public init(ref: Int? = nil, action: String, texte: String = "") { self.ref = ref; self.action = action; self.texte = texte }
}

/// Description d'une étape pour l'utilisateur.
public func libelle(_ action: String, texte: String = "", ref: Int? = nil, nom: String? = nil, cible: String? = nil) -> String {
    let n = nom.map { " « \($0.prefix(60)) »" } ?? (ref.map { " [\($0)]" } ?? "")
    let t = String(texte.prefix(80))
    switch action {
    case "clic": return "cliquer sur\(n)"
    case "double_clic": return "double-cliquer sur\(n)"
    case "menu": return "ouvrir le menu de\(n)"
    case "ecrire": return "écrire « \(t) » dans\(n)"
    case "remplacer": return "remplacer\(n) par « \(t) »"
    case "touche": return "touche \(texte)"
    case "attendre": return "attendre \(texte.isEmpty ? "1" : texte) s"
    case "ouvrir": return "ouvrir « \(cible ?? "") »"
    case "defiler": return "défiler \(texte.isEmpty ? "vers le bas" : texte)"
    default: return action
    }
}

public func verifierEtapes(_ etapes: [Etape]) throws {
    guard (1...15).contains(etapes.count) else { throw ErreurOutil("donne de 1 à 15 étapes") }
    for (i, e) in etapes.enumerated() {
        guard ACTIONS_ETAPE.contains(e.action) else {
            throw ErreurOutil("étape \(i + 1) : action inconnue (au choix : \(ACTIONS_ETAPE.sorted().joined(separator: ", ")))")
        }
        if !SANS_REF.contains(e.action) && e.ref == nil { throw ErreurOutil("étape \(i + 1) : il faut la référence [n] de l'élément") }
        if ["ecrire", "remplacer", "touche"].contains(e.action) && e.texte.isEmpty { throw ErreurOutil("étape \(i + 1) : il faut un texte") }
    }
}

/// Erreur d'outil : son texte est renvoyé tel quel au cerveau.
public struct ErreurOutil: Error, CustomStringConvertible, Equatable {
    public var description: String
    public init(_ d: String) { description = d }
}

// MARK: - boutons sensibles

/// Actions qui engagent (envoyer, payer, supprimer…) : mots entiers, pas « Continuer », « Pays » ou « Virtuel ».
public let SENSIBLE = Motif(#"\b(supprim\w*|effac\w*|envo[iy]\w*|pay(?:er|ez|e|ment|ments)|achet\w*|acheter|achat|paiement|commander|passer (?:la )?commande|"#
    + #"publi(?:er|ez|cation)|virement\w*|erase|delete\w*|send|buy|purchase|order|pay|submit|soumettre|"#
    + #"desinstall\w*|uninstall|installer|reinitialis\w*|reset|vider|empty|trash|corbeille|signer|deconnect\w*|log ?out|quitter|quit|"#
    + #"autoriser|allow|remplacer|replace|ecraser|retirer|remove|partager|share|resili\w*|formater|format|"#
    + #"transf[eé]rer|transfer|discard|don't save|ne pas enregistrer)\b"#)
let NEGATION = Motif(#"\b(ne|pas|non|sans|not|no|don't|dont|never|jamais)\b"#)

/// 1 = identique. Jamais un contraire : « activer » ne doit pas viser « Désactiver ».
public func ressemblanceBouton(_ cible: String, _ nom: String) -> Double {
    if nom == cible { return 1 }
    if NEGATION.trouve(nom) != NEGATION.trouve(cible) { return 0 }
    if cible.count > 2 && Motif(#"\b"# + NSRegularExpression.escapedPattern(for: cible) + #"\b"#).trouve(nom) { return 0.95 }
    let note = ressemblanceTexte(cible, nom)
    return note >= 0.9 && nom.prefix(2) == cible.prefix(2) ? note : 0
}
