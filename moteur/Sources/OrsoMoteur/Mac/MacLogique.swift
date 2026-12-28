import Foundation

// Logique du pilotage du Mac SANS AppKit : elle compile et se teste sur Linux (MacLogiqueTests).
// Partagé avec Agent/ (définis là-bas) : SENSIBLE, NEGATION, ressemblanceBouton, ressemblanceTexte,
// APPLIS, SITES, appliProche, Motif.decouper.
// Port fidèle de `app/pilote_mac.py` (ressemblance, numérotation, danger, lsappinfo, zones privées,
// applis proches, touches, description des actions). Le code qui touche macOS est dans les autres
// fichiers de ce dossier, entre `#if os(macOS)` … `#endif`.

// MARK: - Erreurs

/// Ce que le pilotage refuse ou ne peut pas faire. Le texte est destiné à l'IA et à l'utilisateur
/// (jamais de contenu privé dedans).
public enum ErreurMac: Error, Equatable, LocalizedError, Sendable {
    /// L'utilisateur a demandé l'arrêt (Stop, coin d'urgence).
    case interrompu
    /// Fenêtre privée (mots de passe, banque…) : seul l'utilisateur peut y agir.
    case prive
    /// Ordre direct sur un bouton sensible (Supprimer, Envoyer…) : accord explicite nécessaire.
    case aConfirmer(String)
    /// macOS n'a pas donné l'autorisation (accessibilité, enregistrement de l'écran).
    case autorisation(String)
    /// Toute autre impossibilité, expliquée.
    case refus(String)

    public var errorDescription: String? {
        switch self {
        case .interrompu: return "arrêté par l'utilisateur"
        case .prive: return "fenêtre privée : seul l'utilisateur peut y agir. Demande-lui, ou ouvre une autre appli"
        case .aConfirmer(let nom): return "« \(nom) » demande ton accord"
        case .autorisation(let t), .refus(let t): return t
        }
    }
}

// MARK: - Mots sensibles

/// Vrai si ce nom de bouton engage (envoyer, payer, supprimer…). `SENSIBLE` vient d'Agent/Vue.swift.
public func sensible(_ nom: String) -> Bool { SENSIBLE.trouve(simple(nom)) }

// MARK: - Éléments numérotés (« montre les boutons », Siri)

/// Élément cliquable lu par l'accessibilité (rôle déjà traduit : bouton, lien, champ…), en points écran.
public struct ElementBrut: @unchecked Sendable {
    public var nom: String
    public var role: String
    public var x, y, l, h: Double
    /// L'élément d'accessibilité (AXUIElement sur Mac), pour agir sans la souris.
    public var el: AnyObject?
    public init(nom: String, role: String, x: Double, y: Double, l: Double, h: Double, el: AnyObject? = nil) {
        self.nom = nom; self.role = role; self.x = x; self.y = y; self.l = l; self.h = h; self.el = el
    }
}

public struct ElementNumerote: @unchecked Sendable {
    public var n: Int
    public var brut: ElementBrut
    public var cx: Double, cy: Double
    public var nom: String { brut.nom }
    public var role: String { brut.role }
}

/// Numérote les éléments visibles sur l'écran `ecran` (points), de haut en bas puis de gauche à droite,
/// sans doublons au même endroit ni éléments sans nom.
public func numeroter(_ bruts: [ElementBrut], ecran: Rectangle) -> [ElementNumerote] {
    var vus = Set<String>(), garde: [ElementNumerote] = []
    for b in bruts {
        let cx = b.x + b.l / 2, cy = b.y + b.h / 2
        let dedans = ecran.x <= cx && cx < ecran.x + ecran.l && ecran.y <= cy && cy < ecran.y + ecran.h
        let cle = "\(Int((cx / 4).rounded(.toNearestOrEven))),\(Int((cy / 4).rounded(.toNearestOrEven)))"
        if !b.nom.isEmpty && dedans && !vus.contains(cle) {
            vus.insert(cle)
            garde.append(ElementNumerote(n: 0, brut: b, cx: cx, cy: cy))
        }
    }
    // tri stable, comme sorted() en Python
    let tries = garde.enumerated().sorted { a, b in
        let la = (a.element.cy / 12).rounded(.toNearestOrEven), lb = (b.element.cy / 12).rounded(.toNearestOrEven)
        if la != lb { return la < lb }
        if a.element.cx != b.element.cx { return a.element.cx < b.element.cx }
        return a.offset < b.offset
    }.map { $0.element }
    return tries.enumerated().map { i, e in var e = e; e.n = i + 1; return e }
}

/// Le même élément (même nom, à moins de 12 points), sinon nil : l'écran a changé.
public func retrouverElement(_ avant: ElementNumerote, dans liste: [ElementNumerote]) -> ElementNumerote? {
    liste.first { $0.nom == avant.nom && abs($0.cx - avant.cx) < 12 && abs($0.cy - avant.cy) < 12 }
}

/// Résultat de la recherche d'un bouton par son nom.
public enum Choix: @unchecked Sendable {
    case un(ElementNumerote)
    case plusieurs([Int])
    case aucun
}

/// Meilleur élément pour « clique sur Lecture » : le plus ressemblant, ou l'ambiguïté.
public func choisirParNom(_ cible: String, dans liste: [ElementNumerote]) -> Choix {
    let c = simple(cible)
    let notes = liste.compactMap { e -> (Double, ElementNumerote)? in
        let n = ressemblanceBouton(c, simple(e.nom))
        return n > 0 ? (n, e) : nil
    }
    guard let mieux = notes.map({ $0.0 }).max() else { return .aucun }
    let gagnants = notes.filter { $0.0 == mieux }.map { $0.1 }
    return gagnants.count > 1 ? .plusieurs(gagnants.prefix(6).map { $0.n }) : .un(gagnants[0])
}

// MARK: - Applis

/// lsappinfo list → {identifiant: nom} des applis au premier plan possible (type="Foreground").
public func analyserLsappinfo(_ texte: String) -> [String: String] {
    var apps: [String: String] = [:]
    let blocs = Motif(#"(?m)^\s*\d+\) (?=")"#).decouper(texte).dropFirst()
    for bloc in blocs {
        guard let nom = Motif(#"^"(.+?)" ASN"#).groupes(bloc).dropFirst().first ?? nil,
              let bid = Motif(#"bundleID="([^"]+)""#).groupes(bloc).dropFirst().first ?? nil,
              bloc.contains(#"type="Foreground""#) else { continue }
        apps[bid] = nom
    }
    return apps
}

/// Ce que désigne la cible d'« ouvrir ».
public enum CibleOuverture: Equatable, Sendable {
    case fichier(String)        // chemin absolu
    case url(String)
    case appli(String)
}

/// « ~/Documents/note.txt », « le monde point fr », « Netflix », « Calculette » → quoi ouvrir.
/// `appliExiste` : vrai si une appli de ce nom (ou proche) est installée (sur Linux : toujours faux).
public func classerCible(_ cible: String, maison: String, appliExiste: (String) -> Bool = { _ in false }) -> CibleOuverture? {
    let brut = cible.trimmingCharacters(in: .whitespacesAndNewlines)
    if brut.hasPrefix("/") || brut.hasPrefix("~/") {
        return .fichier(brut.hasPrefix("~/") ? maison + String(brut.dropFirst(1)) : brut)
    }
    var nom = simple(brut).replacingOccurrences(of: " point ", with: ".")
    for prefixe in ["le site ", "l'application ", "l'appli ", "l'"] where nom.hasPrefix(prefixe) {
        nom = String(nom.dropFirst(prefixe.count)); break
    }
    if Motif(#"[a-z0-9 -]+\.[a-z]{2,4}"#).entier(nom) { nom = nom.replacingOccurrences(of: " ", with: "") }
    if Motif(#"(?:https?://)?(?:[a-z0-9-]+\.)+[a-z]{2,}(?:/[\w./-]*)?"#).entier(nom) {
        // l'adresse d'origine garde sa casse et sa requête
        if Motif(#"^https?://"#).debut(brut) { return .url(brut) }
        return .url("https://" + Motif(#"^https?://"#).remplacer(nom, par: ""))
    }
    if Motif(#"^https?://\S+$"#).entier(brut) { return .url(brut) }
    if let site = SITES[nom], !appliExiste(nom) { return .url(site) }
    guard Motif(#"[a-z0-9][a-z0-9 .'+-]*"#).entier(nom) else { return nil }
    return .appli(APPLIS[nom] ?? brut)
}

/// Seulement un document ou un dossier existant du dossier personnel, jamais caché ni exécutable.
public func cheminAutorise(_ chemin: String, maison: String, existe: (String) -> Bool) -> String? {
    let net = (chemin as NSString).standardizingPath
    let m = (maison as NSString).standardizingPath
    guard existe(net), net.hasPrefix(m + "/") else { return nil }
    let parties = net.dropFirst(m.count + 1).split(separator: "/")
    if parties.contains(where: { $0.hasPrefix(".") }) { return nil }
    let ext = (net as NSString).pathExtension.lowercased()
    if ["command", "sh", "app", "pkg", "terminal", "webloc", "mobileconfig"].contains(ext) { return nil }
    return net
}

/// Requête Spotlight (mdfind) : nom affiché ou contenu, sans guillemets ni jokers venus de l'extérieur.
public func requeteSpotlight(_ quoi: String, sorte: String = "nom") -> String? {
    let q = String(Motif(#"["\\*]"#).remplacer(quoi, par: " ").trimmingCharacters(in: .whitespaces).prefix(80))
    guard !q.isEmpty else { return nil }
    return sorte == "contenu" ? "kMDItemTextContent == \"\(q)\"cd" : "kMDItemDisplayName == \"*\(q)*\"cd"
}

/// Résultats Spotlight utiles : ni caché, ni Library, ni node_modules ; les moins profonds d'abord ; ~ pour la maison.
public func trierSpotlight(_ sortie: String, maison: String) -> [String] {
    var bons = sortie.split(separator: "\n").map(String.init).filter { c in
        let apres = c.hasPrefix(maison) ? String(c.dropFirst(maison.count)) : c
        return !apres.contains("/.") && !c.contains("/Library/") && !c.contains("/node_modules/")
    }
    bons.sort { a, b in
        let pa = a.filter { $0 == "/" }.count, pb = b.filter { $0 == "/" }.count
        return pa != pb ? pa < pb : a.count < b.count
    }
    return bons.prefix(12).map { $0.hasPrefix(maison) ? "~" + $0.dropFirst(maison.count) : $0 }
}

// MARK: - Fenêtres privées

/// Mots qui rendent une fenêtre privée (nom de l'appli ou titre). Terminal, iTerm2 et Warp n'en font
/// plus partie (décision du 21/12/2026) : Orso peut lire et agir dans Terminal.
public let MOTS_PRIVES = ["1password", "bitwarden", "dashlane", "lastpass", "keepass", "keepassxc", "mots de passe", "passwords",
                          "trousseau", "keychain", "banque", "bank", "banking", "paypal", "wallet", "portefeuille", "ledger", "impots",
                          "ameli", "doctolib", "navigation privee", "private browsing", "incognito", "inprivate",
                          "installer pilote mac", "editeur de script", "script editor", "centre de notifications",
                          "notification center", "notificationcenter"]
/// Anciens mots par défaut retirés : ôtés une seule fois du fichier de l'utilisateur.
public let MOTS_PLUS_PRIVES = ["terminal", "iterm2", "iterm", "warp"]

/// Liste modifiable par l'utilisateur dans `dossier/prive.txt` (un mot par ligne), créée si absente.
/// Une fois, retire Terminal, iTerm2 et Warp qu'y avait mis l'ancienne version.
public func motsPrives(dossier: URL) -> [String] {
    let f = dossier.appendingPathComponent("prive.txt"), marque = dossier.appendingPathComponent(".prive-terminal-libre")
    let fm = FileManager.default
    if !fm.fileExists(atPath: f.path) {
        try? fm.createDirectory(at: dossier, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? (MOTS_PRIVES.joined(separator: "\n") + "\n").write(to: f, atomically: true, encoding: .utf8)
        fm.createFile(atPath: marque.path, contents: Data())
    }
    var lignes = ((try? String(contentsOf: f, encoding: .utf8)) ?? MOTS_PRIVES.joined(separator: "\n"))
        .split(whereSeparator: \.isNewline).map(String.init)
    if !fm.fileExists(atPath: marque.path) {
        let avant = lignes.count
        lignes.removeAll { MOTS_PLUS_PRIVES.contains(simple($0)) }
        if lignes.count != avant { try? (lignes.joined(separator: "\n") + "\n").write(to: f, atomically: true, encoding: .utf8) }
        fm.createFile(atPath: marque.path, contents: Data())
    }
    return lignes.map(simple).filter { !$0.isEmpty }
}

/// Motif « un de ces mots, en entier » ; ne correspond à rien si la liste est vide.
public func motifPrive(_ mots: [String]) -> Motif {
    let alternatives = mots.isEmpty ? ["\u{0}"] : mots.map { NSRegularExpression.escapedPattern(for: $0) }
    return Motif(#"\b(?:"# + alternatives.joined(separator: "|") + #")\b"#)
}

public func estPrive(_ texte: String, mots: [String]) -> Bool { motifPrive(mots).trouve(simple(texte)) }

/// Une fenêtre visible : « appli titre », cadre en points, couche (0 = fenêtres normales).
public struct FenetreVisible: Sendable, Equatable {
    public var nom: String
    public var cadre: Rectangle
    public var couche: Int
    public var pid: Int32
    public var numero: UInt32
    public init(nom: String, cadre: Rectangle, couche: Int, pid: Int32 = 0, numero: UInt32 = 0) {
        self.nom = nom; self.cadre = cadre; self.couche = couche; self.pid = pid; self.numero = numero
    }
}

/// (zones à masquer, la fenêtre de devant est-elle privée ?). `fenetres` de l'avant vers l'arrière.
/// Une couche technique transparente qui couvre l'écran n'est pas noircie entière.
public func zonesPrivees(_ fenetres: [FenetreVisible], nomActif: String, mots: [String], ecran: Rectangle) -> ([Rectangle], Bool) {
    let motif = motifPrive(mots)
    let prives = fenetres.map { motif.trouve(simple($0.nom)) }
    var devant = false
    for (f, p) in zip(fenetres, prives) where f.couche == 0 && f.cadre.l > 80 && f.cadre.h > 80 {
        devant = p
        break
    }
    if !devant { devant = motif.trouve(simple(nomActif)) }
    let grand = 0.6 * ecran.l * ecran.h
    var zones: [Rectangle] = []
    for (f, p) in zip(fenetres, prives) where p && (f.couche == 0 || f.cadre.l * f.cadre.h < grand) {
        zones.append(f.cadre)
    }
    return (zones, devant)
}

// MARK: - Touches

/// Une combinaison « cmd+shift+t » analysée : modificateurs et touche finale.
public struct Combinaison: Equatable, Sendable {
    public enum Touche: Equatable, Sendable {
        case code(UInt16)               // touche spéciale (code virtuel macOS, indépendant de la disposition)
        case caractere(Character)       // à traduire selon la disposition du clavier (AZERTY…)
        case media(Int32)               // touche multimédia (NX_KEYTYPE_*)
    }
    public var cmd = false, ctrl = false, alt = false, shift = false
    public var touche: Touche?          // nil : modificateurs seuls (« shift »)
}

/// Codes virtuels macOS des touches qui ne dépendent pas de la disposition (Events.h, kVK_*).
public let CODES_TOUCHES: [String: UInt16] = [
    "return": 36, "enter": 36, "kp_enter": 76, "tab": 48, "escape": 53, "esc": 53, "space": 49, "espace": 49,
    "backspace": 51, "delete": 117, "up": 126, "down": 125, "left": 123, "right": 124, "home": 115, "end": 119,
    "page_up": 116, "pageup": 116, "page_down": 121, "pagedown": 121,
    "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101, "f10": 109,
    "f11": 103, "f12": 111,
]
/// Touches multimédia (ev_keymap.h) : envoyées à tout le système, comme le clavier du Mac.
public let TOUCHES_MEDIA: [String: Int32] = [
    "media_play_pause": 16, "media_next": 17, "media_previous": 18, "volume_up": 0, "volume_down": 1, "mute": 7, "media_volume_mute": 7,
    "media_volume_up": 0, "media_volume_down": 1,
]

public func combinaison(_ texte: String) throws -> Combinaison {
    var c = Combinaison()
    let parties = texte.count == 1 ? [texte] : texte.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
    for brut in parties {
        let p = brut.trimmingCharacters(in: .whitespaces)
        let cle = p.lowercased().replacingOccurrences(of: " ", with: "_")
        switch cle {
        case "ctrl", "control": c.ctrl = true; continue
        case "alt", "option": c.alt = true; continue
        case "shift": c.shift = true; continue
        case "cmd", "command", "super", "meta", "win": c.cmd = true; continue
        default: break
        }
        let t: Combinaison.Touche
        if let code = CODES_TOUCHES[cle] { t = .code(code) }
        else if let m = TOUCHES_MEDIA[cle] { t = .media(m) }
        else if cle == "plus" { t = .caractere("+") }
        else if cle == "minus" { t = .caractere("-") }
        else if p.count == 1, let ch = p.lowercased().first { t = .caractere(ch) }
        else { throw ErreurMac.refus("Touche inconnue : « \(p) »") }
        if c.touche != nil { throw ErreurMac.refus("Une seule touche par combinaison : « \(texte) »") }
        c.touche = t
    }
    return c
}

// MARK: - Danger d'une action décidée par l'IA

/// La touche finale validerait une boîte de dialogue (Entrée, espace, cmd+D « ne pas enregistrer », effacer).
public func toucheValide(_ texte: String) -> Bool {
    let derniere = texte.lowercased().split(separator: "+", omittingEmptySubsequences: false).last.map {
        $0.trimmingCharacters(in: .whitespaces) } ?? ""
    return ["return", "enter", "kp_enter", "space", "d", "backspace", "delete"].contains(derniere)
}

/// Ce qu'une action toucherait de sensible, ou nil. `nomSousPoint` : nom du bouton visé (clic) ;
/// `dialogue` : une boîte de dialogue attend (Entrée y déclencherait le bouton par défaut).
public func dangerAction(_ action: ActionMac, nomSousPoint: () -> String, dialogue: () -> Bool) -> String? {
    switch action {
    case .clic(_, let bouton, _, _) where bouton == "left":
        let cible = nomSousPoint()
        return sensible(cible) ? cible : nil
    case .touches(let t) where toucheValide(t) && dialogue():
        return "la réponse par défaut d'une boîte de dialogue"
    case .ecrire(let t) where t.rangeOfCharacter(from: CharacterSet(charactersIn: "\n\r\t")) != nil && dialogue():
        return "la réponse par défaut d'une boîte de dialogue"
    default:
        return nil
    }
}

/// Description courte d'une action pour l'utilisateur (l'endroit est montré par le curseur d'Orso).
public func decrire(_ action: ActionMac) -> String {
    switch action {
    case .clic(_, let bouton, let fois, let touches):
        let base = fois == 2 ? "double-clic" : fois >= 3 ? "triple-clic" : bouton == "right" ? "clic droit" : bouton == "middle" ? "clic milieu" : "clic"
        return base + (touches.map { " avec \($0)" } ?? "")
    case .glisser(_, _, let souris): return souris ? "glisser avec la vraie souris" : "glisser"
    case .defiler(_, let dx, let dy):
        let sens = dy > 0 ? "up" : dy < 0 ? "down" : dx < 0 ? "left" : "right"
        return "défiler \(sens) x\(max(abs(dx), abs(dy)))"
    case .ecrire(let t): return "écrire « \(t) »"
    case .touches(let t): return "touche \(t)"
    case .survoler: return "survol"
    case .attendre(let s): return "attendre \(s.formatted0) s"
    }
}

extension Double {
    /// 2.0 → « 2 », 1.5 → « 1.5 » (comme Python).
    var formatted0: String { self == rounded() ? String(Int(self)) : String(self) }
}

// MARK: - Coordonnées

extension Capture {
    /// Point de l'image (pixels) → point de l'écran (points, origine en haut à gauche).
    public func versEcran(_ p: Point) -> Point {
        Point(x: origine.x + p.x * echelle, y: origine.y + p.y * echelle)
    }
    /// Point de l'écran → point de l'image, ou nil s'il est hors de l'image.
    public func versImage(_ p: Point) -> Point? {
        let x = (p.x - origine.x) / echelle, y = (p.y - origine.y) / echelle
        return x >= 0 && y >= 0 && x <= Double(largeur) && y <= Double(hauteur) ? Point(x: x, y: y) : nil
    }
}

/// Garde un point 2 points à l'intérieur de l'écran : le coin supérieur gauche sert d'arrêt d'urgence.
public func borner(_ p: Point, ecran: Rectangle) -> Point {
    Point(x: ecran.x + min(max(p.x - ecran.x, 2), ecran.l - 2), y: ecran.y + min(max(p.y - ecran.y, 2), ecran.h - 2))
}

/// Taille d'une image réduite pour l'IA : grand côté ≤ `maxi` (jamais agrandie, sauf `agrandir`).
public func tailleReduite(_ l: Int, _ h: Int, maxi: Int = 1280, agrandir: Bool = false) -> (Int, Int) {
    let r = Double(maxi) / Double(max(l, h, 1))
    let f = agrandir ? r : min(1, r)
    return (max(1, Int((Double(l) * f).rounded())), max(1, Int((Double(h) * f).rounded())))
}

/// Nombre de points qui ont changé (écart > `seuil`) entre deux vignettes en niveaux de gris de même taille.
public func pointsChanges(_ a: [UInt8], _ b: [UInt8], seuil: Int = 12) -> Int {
    guard a.count == b.count else { return max(a.count, b.count) }
    var n = 0
    for i in 0..<a.count where abs(Int(a[i]) - Int(b[i])) > seuil { n += 1 }
    return n
}

// MARK: - Voix

/// Voix françaises, les plus naturelles d'abord (Premium, puis Améliorée, puis Thomas, Audrey, Amélie).
public struct VoixDispo: Equatable, Sendable {
    public var nom: String
    public var identifiant: String
    public var qualite: Int             // 1 normale, 2 améliorée, 3 premium
    public init(nom: String, identifiant: String, qualite: Int) { self.nom = nom; self.identifiant = identifiant; self.qualite = qualite }
}

public func trierVoix(_ v: [VoixDispo]) -> [VoixDispo] {
    v.enumerated().sorted { a, b in
        func cle(_ x: VoixDispo) -> (Int, Int) {
            let connue = ["Thomas", "Audrey", "Amélie"].contains { x.nom.hasPrefix($0) }
            return (-x.qualite, connue ? 0 : 1)
        }
        let ca = cle(a.element), cb = cle(b.element)
        return ca != cb ? ca < cb : a.offset < b.offset
    }.map { $0.element }
}

/// « Audrey », « Thomas », « féminine », « masculine », ou la suivante. Renvoie l'index choisi.
public func choisirVoix(_ mot: String, parmi voix: [VoixDispo], actuelle: Int?) -> Int? {
    guard !voix.isEmpty else { return nil }
    var s = simple(mot)
    if ["feminine", "de femme", "femme"].contains(s) { s = "audrey" }
    if ["masculine", "d'homme", "homme"].contains(s) { s = "thomas" }
    if !s.isEmpty, let i = voix.firstIndex(where: { simple($0.nom).contains(s) }) { return i }
    return ((actuelle ?? -1) + 1) % voix.count
}

// MARK: - Gestes sans la souris de l'utilisateur

/// Calme exigé avant de prendre la vraie souris (dernier recours) : l'utilisateur n'y a pas touché depuis tant de secondes.
public let CALME_SOURIS_GLOBALE = 1.0   // 3 s + 120 s d'attente : 11 min perdues sur Tinder (23/12)

/// Peut-on prendre la vraie souris pour ce geste ? nil = oui, sinon la raison du refus (dite à l'IA).
/// Jamais si ce n'est pas permis, jamais sur une appli qui n'est pas déjà devant (un clic réel l'activerait
/// et changerait la fenêtre que regarde l'utilisateur), jamais si autre chose couvre le point visé.
public func refusSourisGlobale(permise: Bool, appliDevant: Bool, pointVisible: Bool) -> String? {
    if !permise { return "ce geste demande la vraie souris, et elle n'est pas permise (réglage)" }
    if !appliDevant {
        return "ce geste n'est possible qu'avec la vraie souris, et l'appli n'est pas devant : je ne prends pas ton écran. "
            + "Passe par une autre voie (menu, raccourci, lien) ou demande à l'utilisateur de mettre l'appli devant"
    }
    if !pointVisible { return "une autre fenêtre couvre cet endroit : je ne clique pas à travers ta fenêtre" }
    return nil
}

/// Ce que l'arbre d'accessibilité dit d'un glisser envoyé à l'appli (sans la vraie souris).
public enum EffetGlisser: Equatable, Sendable {
    case vu          // l'empreinte autour des deux points a changé
    case invisible   // l'appli n'expose rien à l'accessibilité : impossible de savoir
    case incertain   // rien n'a changé dans le délai : peut-être pas pris, peut-être pas encore visible
}

/// Temps pendant lequel on relit l'arbre d'accessibilité après un glisser envoyé à l'appli.
public let ATTENTE_EFFET_GLISSER: Double = 1.5

/// Relit l'empreinte (`lire`) toutes les `pas` secondes jusqu'à `delai`, et s'arrête dès qu'elle change.
/// Ne rejoue jamais le geste : un glisser rejoué alors que le premier a pris déplacerait deux fois.
public func attendreEffetGlisser(avant: String, delai: Double = ATTENTE_EFFET_GLISSER, pas: Double = 0.15,
                                 lire: () -> String, dormir: (Double) throws -> Void) rethrows -> EffetGlisser {
    var ecoule = 0.0
    var apres = avant
    repeat {
        try dormir(pas)
        ecoule += pas
        apres = lire()
        if apres != avant { return .vu }
    } while ecoule < delai - 1e-9
    return avant.isEmpty && apres.isEmpty ? .invisible : .incertain
}

/// Compte rendu à l'IA d'un glisser envoyé à l'appli.
public func messageGlisser(_ e: EffetGlisser) -> String {
    switch e {
    case .vu: return "envoyé à l'appli (ta souris n'a pas bougé)"
    case .invisible: return "envoyé à l'appli (ta souris n'a pas bougé) ; effet invisible pour l'accessibilité : relis l'écran avant de recommencer"
    case .incertain:
        return "envoyé à l'appli (ta souris n'a pas bougé) ; effet incertain : relis l'écran avant de recommencer. "
            + "Si rien n'a bougé : sur un plateau de jeu ou une liste, clique le départ puis l'arrivée (deux left_click) ; "
            + "en dernier recours seulement, une fois, refais ce glisser avec souris: true (vraie souris)"
    }
}

/// Après une molette envoyée à l'appli (ta souris n'a pas bougé) : terminé, ou la vraie molette une fois.
public enum SuiteDefilement: Equatable, Sendable {
    case fini(String)
    case vraieSouris
}

/// (audit 28/12) Un défilement sans effet n'est plus annoncé comme fait : vraie molette si c'est possible
/// (appli devant, endroit visible, réglage permis), sinon un compte rendu honnête et une autre voie à l'IA.
public func suiteDefilement(_ e: EffetGlisser, vraieSourisPossible: Bool) -> SuiteDefilement {
    switch e {
    case .vu: return .fini("défilé (envoyé à l'appli, ta souris n'a pas bougé)")
    case .invisible: return .fini("molette envoyée à l'appli (ta souris n'a pas bougé) ; effet invisible pour l'accessibilité : relis l'écran")
    case .incertain:
        if vraieSourisPossible { return .vraieSouris }
        return .fini(DEFILEMENT_SANS_EFFET)
    }
}

public let DEFILEMENT_SANS_EFFET = "molette envoyée à l'appli SANS EFFET (la page n'a pas bougé). Ne refais pas le même geste : "
    + "mets la molette au-dessus de la zone qui défile (coordinate au milieu de la liste ou du formulaire), ou clique un endroit "
    + "neutre de cette zone puis la touche Page Down. N'utilise jamais ⌘+ / ⌘- (zoom) pour défiler"

/// Compte rendu de la vraie molette (dernier recours, souris remise où l'utilisateur l'avait laissée).
public func messageDefilementSouris(_ e: EffetGlisser) -> String {
    switch e {
    case .vu: return "défilé avec la vraie molette (la molette envoyée à l'appli était ignorée ; souris remise en place)"
    case .invisible: return "vraie molette utilisée (souris remise en place) ; effet invisible pour l'accessibilité : relis l'écran"
    case .incertain: return DEFILEMENT_SANS_EFFET + " (vraie molette essayée aussi)"
    }
}

/// Appli qui n'accepte que la vraie souris, et glisser demandé sans `souris: true` : rien n'est fait.
public let GLISSER_SOURIS_NECESSAIRE = "cette appli n'accepte ce glisser qu'avec la vraie souris : rien n'a été fait. "
    + "En dernier recours, refais-le avec souris: true (seulement si l'appli est devant et que l'utilisateur ne touche pas la souris)"

/// Le geste réel s'arrête si la souris n'est plus là où Orso l'a mise : l'utilisateur l'a reprise.
public func utilisateurAReprisLaSouris(position: Point, posee: Point?, tolerance: Double = 3) -> Bool {
    guard let p = posee else { return false }
    return abs(position.x - p.x) > tolerance || abs(position.y - p.y) > tolerance
}

/// Valeur d'un curseur (AXSlider) pour un point de son cadre : glisser son bouton jusque-là, sans souris.
public func valeurCurseur(minimum: Double, maximum: Double, cadre: Rectangle, point: Point) -> Double {
    let vertical = cadre.h > cadre.l
    let f = vertical ? 1 - (point.y - cadre.y) / max(cadre.h, 1) : (point.x - cadre.x) / max(cadre.l, 1)
    return minimum + (maximum - minimum) * min(max(f, 0), 1)
}

/// Nouvelle valeur (0…1) d'une barre de défilement après `lignes` crans (positif = vers le haut/la gauche),
/// d'environ 40 points chacun, pour un contenu de `contenu` points dont `visible` sont à l'écran.
public func valeurDefilement(_ valeur: Double, lignes: Int, contenu: Double, visible: Double) -> Double {
    let course = max(contenu - visible, 1)
    return min(max(valeur - Double(lignes) * 40 / course, 0), 1)
}
