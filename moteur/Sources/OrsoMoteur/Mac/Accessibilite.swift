#if os(macOS)
import AppKit
import ApplicationServices

// Lecture et actions par l'API Accessibilité de macOS (celle des lecteurs d'écran).
// Port de `app/pilote_mac.py` : ax_lire, appli_active, dialogue_mac, nom_sous_mac, fenetres_mac,
// nom_actif_mac, elements_mac, arbre_mac, ouvrir_contenu_web, presser_mac_ou_rien, sous_le_point_mac,
// autorisations_mac. Toutes les positions sont en points écran, origine en haut à gauche de l'écran
// principal (repère de l'accessibilité et de CGEvent, PAS celui de Cocoa).

/// Petites fonctions autour de AXUIElement. Les noms d'attributs sont écrits en clair (« AXTitle ») :
/// c'est leur valeur réelle, et cela évite les différences d'import des constantes kAX… entre SDK.
enum AX {
    static func lire(_ el: AXUIElement, _ attribut: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, attribut as CFString, &v) == .success ? v : nil
    }

    static func element(_ v: CFTypeRef?) -> AXUIElement? {
        guard let v, CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    static func elements(_ v: CFTypeRef?) -> [AXUIElement] {
        guard let v, CFGetTypeID(v) == CFArrayGetTypeID(), let t = v as? [AnyObject] else { return [] }
        return t.compactMap { element($0) }
    }

    static func texte(_ v: CFTypeRef?) -> String? {
        guard let v, CFGetTypeID(v) == CFStringGetTypeID() else { return nil }
        return v as? String
    }

    /// Booléen ou nombre (AXEnabled, AXFocused, AXValue d'une case).
    static func nombre(_ v: CFTypeRef?) -> NSNumber? {
        guard let v, CFGetTypeID(v) == CFBooleanGetTypeID() || CFGetTypeID(v) == CFNumberGetTypeID() else { return nil }
        return v as? NSNumber
    }

    static func point(_ v: CFTypeRef?) -> CGPoint? {
        guard let v, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero
        return AXValueGetValue(v as! AXValue, .cgPoint, &p) ? p : nil
    }

    static func taille(_ v: CFTypeRef?) -> CGSize? {
        guard let v, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var s = CGSize.zero
        return AXValueGetValue(v as! AXValue, .cgSize, &s) ? s : nil
    }

    static func cadre(_ el: AXUIElement) -> CGRect? {
        guard let p = point(lire(el, "AXPosition")), let s = taille(lire(el, "AXSize")) else { return nil }
        return CGRect(origin: p, size: s)
    }

    /// Plusieurs attributs d'un coup (bien plus rapide). Un attribut absent donne nil.
    static func plusieurs(_ el: AXUIElement, _ attributs: [String]) -> [CFTypeRef?]? {
        var valeurs: CFArray?
        let err = AXUIElementCopyMultipleAttributeValues(el, attributs as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &valeurs)
        guard err == .success, let t = valeurs as? [AnyObject], t.count == attributs.count else { return nil }
        return t.map { v -> CFTypeRef? in
            if v is NSNull { return nil }
            if CFGetTypeID(v) == AXValueGetTypeID() && AXValueGetType(v as! AXValue) == .axError { return nil }
            return v
        }
    }

    static func ecrire(_ el: AXUIElement, _ attribut: String, _ valeur: CFTypeRef) -> AXError {
        AXUIElementSetAttributeValue(el, attribut as CFString, valeur)
    }

    static func modifiable(_ el: AXUIElement, _ attribut: String) -> Bool {
        var ok = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(el, attribut as CFString, &ok) == .success && ok.boolValue
    }

    static func actions(_ el: AXUIElement) -> [String] {
        var noms: CFArray?
        guard AXUIElementCopyActionNames(el, &noms) == .success, let t = noms as? [String] else { return [] }
        return t
    }

    static func pid(_ el: AXUIElement) -> pid_t? {
        var p: pid_t = 0
        return AXUIElementGetPid(el, &p) == .success ? p : nil
    }

    /// Élément situé à ce point. `dans` : une appli précise (même cachée par une autre fenêtre),
    /// sinon ce que l'on voit à l'écran.
    static func aPosition(_ p: CGPoint, dans app: AXUIElement? = nil) -> AXUIElement? {
        var el: AXUIElement?
        let err = AXUIElementCopyElementAtPosition(app ?? AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &el)
        return err == .success ? el : nil
    }

    static func nettoyer(_ s: String?) -> String {
        guard let s else { return "" }
        return s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}

/// Action ou attribut absents : la souris (envoyée à l'appli) peut prendre le relais.
let NON_PRIS_EN_CHARGE: Set<Int32> = [-25206, -25205, -25212]

/// L'appli sur laquelle Orso travaille.
struct AppliVisee {
    var pid: pid_t
    var el: AXUIElement
    var nom: String
    var bundle: String
}

/// Applis déjà préparées (accessibilité manuelle, contenu web ouvert) : une seule fois chacune.
private let verrouPrepares = NSLock()
private var prepares = Set<pid_t>()
private var webOuvert = Set<pid_t>()

/// Chrome, Brave, Edge, les applis Electron et Firefox n'exposent le contenu de leurs pages qu'à un
/// lecteur d'écran : on le leur demande, une fois par appli (comme le fait VoiceOver).
func preparerAppli(_ app: AXUIElement, pid: pid_t, nom: String) {
    AXUIElementSetMessagingTimeout(app, 1.0)
    verrouPrepares.lock()
    let neuf = prepares.insert(pid).inserted
    verrouPrepares.unlock()
    guard neuf else { return }
    _ = AX.ecrire(app, "AXManualAccessibility", kCFBooleanTrue)
    if Motif("Chrom|Brave|Edge|Opera|Vivaldi|Arc").trouve(nom) { _ = AX.ecrire(app, "AXEnhancedUserInterface", kCFBooleanTrue) }
}

func ouvrirContenuWeb(_ app: AXUIElement, pid: pid_t) {
    verrouPrepares.lock()
    let neuf = webOuvert.insert(pid).inserted
    verrouPrepares.unlock()
    guard neuf else { return }
    for a in ["AXManualAccessibility", "AXEnhancedUserInterface"] { _ = AX.ecrire(app, a, kCFBooleanTrue) }
    Thread.sleep(forTimeInterval: 0.3)
}

/// Fenêtres visibles, de l'avant vers l'arrière (couches < 1000), sans celles d'Orso lui-même.
func fenetresMac() -> [FenetreVisible] {
    let moi = getpid()
    guard let liste = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
        return []
    }
    return liste.compactMap { w in
        let couche = w[kCGWindowLayer as String] as? Int ?? 0
        let alpha = w[kCGWindowAlpha as String] as? Double ?? 1
        let pid = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0
        guard couche < 1000, alpha > 0, pid != moi,
              let b = w[kCGWindowBounds as String] as? NSDictionary,
              let r = CGRect(dictionaryRepresentation: b as CFDictionary) else { return nil }
        let nom = "\(w[kCGWindowOwnerName as String] as? String ?? "") \(w[kCGWindowName as String] as? String ?? "")"
        return FenetreVisible(nom: nom, cadre: Rectangle(x: r.minX, y: r.minY, l: r.width, h: r.height), couche: couche,
                              pid: pid, numero: (w[kCGWindowNumber as String] as? NSNumber)?.uint32Value ?? 0)
    }
}

/// La fenêtre la plus en avant (couche 0) qui contient ce point : c'est elle qui recevrait un clic.
func fenetreSous(_ p: CGPoint) -> FenetreVisible? {
    fenetresMac().first { f in
        f.couche == 0 && p.x >= f.cadre.x && p.x < f.cadre.x + f.cadre.l && p.y >= f.cadre.y && p.y < f.cadre.y + f.cadre.h
    }
}

/// La fenêtre la plus en avant d'une appli qui contient ce point (pour lui adresser un clic même cachée).
func fenetreDe(_ pid: pid_t, sous p: CGPoint) -> FenetreVisible? {
    let toutes = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
    for w in toutes {
        guard (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid, (w[kCGWindowLayer as String] as? Int ?? 0) < 1000,
              let b = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b as CFDictionary),
              r.contains(p) else { continue }
        return FenetreVisible(nom: w[kCGWindowOwnerName as String] as? String ?? "", cadre: Rectangle(x: r.minX, y: r.minY, l: r.width, h: r.height),
                              couche: w[kCGWindowLayer as String] as? Int ?? 0, pid: pid,
                              numero: (w[kCGWindowNumber as String] as? NSNumber)?.uint32Value ?? 0)
    }
    return nil
}

/// (élément Accessibilité, pid) de l'appli au premier plan : celle qui reçoit le clavier.
func appliActive() -> AppliVisee? {
    var pid: pid_t?
    if let app = AX.element(AX.lire(AXUIElementCreateSystemWide(), "AXFocusedApplication")) { pid = AX.pid(app) }
    if pid == nil { pid = NSWorkspace.shared.frontmostApplication?.processIdentifier }
    if pid == nil { pid = fenetresMac().first { $0.couche == 0 }?.pid }
    guard let p = pid else { return nil }
    return appliDe(p)
}

/// L'appli de ce pid, préparée pour l'accessibilité.
func appliDe(_ pid: pid_t) -> AppliVisee? {
    guard let r = NSRunningApplication(processIdentifier: pid), !r.isTerminated else { return nil }
    let el = AXUIElementCreateApplication(pid)
    let nom = r.localizedName ?? ""
    preparerAppli(el, pid: pid, nom: nom)
    return AppliVisee(pid: pid, el: el, nom: nom, bundle: r.bundleIdentifier ?? "")
}

/// Fenêtre principale d'une appli : celle qui a le focus, sinon la principale, sinon la première.
func fenetrePrincipale(_ app: AXUIElement) -> AXUIElement? {
    AX.element(AX.lire(app, "AXFocusedWindow")) ?? AX.element(AX.lire(app, "AXMainWindow")) ?? AX.elements(AX.lire(app, "AXWindows")).first
}

/// Vrai si une boîte de dialogue attend : Entrée y déclencherait le bouton par défaut.
func dialogueMac(_ app: AXUIElement) -> Bool {
    guard let f = AX.element(AX.lire(app, "AXFocusedWindow")) else { return false }
    let sous = AX.texte(AX.lire(f, "AXSubrole"))
    return AX.texte(AX.lire(f, "AXRole")) == "AXSheet" || sous == "AXDialog" || sous == "AXSystemDialog"
        || AX.elements(AX.lire(f, "AXChildren")).contains { AX.texte(AX.lire($0, "AXRole")) == "AXSheet" }
}

/// Nom du bouton situé à ce point de l'écran (le point peut tomber sur son icône ou son texte).
func nomSousMac(_ p: CGPoint, dans app: AXUIElement? = nil) -> String {
    var el = AX.aPosition(p, dans: app)
    var noms: [String] = []
    for _ in 0..<4 {
        guard let e = el else { break }
        for a in ["AXTitle", "AXDescription"] {
            if let v = AX.texte(AX.lire(e, a))?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty { noms.append(String(v.prefix(80))) }
        }
        let role = AX.texte(AX.lire(e, "AXRole"))
        if role == "AXStaticText", let v = AX.texte(AX.lire(e, "AXValue")) {
            noms.append(String(v.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80)))
        }
        if let r = role, ["AXButton", "AXLink", "AXMenuItem", "AXMenuButton", "AXWindow", "AXWebArea"].contains(r) { break }
        el = AX.element(AX.lire(e, "AXParent"))
    }
    return noms.joined(separator: " ")
}

/// Appli et fenêtre qui reçoivent vraiment le clavier (plus à jour que l'ordre des fenêtres).
func nomActifMac() -> String {
    guard let a = appliActive() else { return "" }
    let f = AX.element(AX.lire(a.el, "AXFocusedWindow"))
    return "\(AX.texte(AX.lire(a.el, "AXTitle")) ?? "") \(f.flatMap { AX.texte(AX.lire($0, "AXTitle")) } ?? "")"
}

/// La fenêtre plein écran de l'utilisateur est-elle devant ? (Orso ne la remplace alors pas.)
func pleinEcranDevant() -> Bool {
    guard let a = appliActive(), let f = AX.element(AX.lire(a.el, "AXFocusedWindow")) else { return false }
    return AX.nombre(AX.lire(f, "AXFullScreen"))?.boolValue == true
}

/// Rôles des éléments cliquables (« montre les boutons »).
let ROLES_CLIQUABLES: [String: String] = [
    "AXButton": "bouton", "AXLink": "lien", "AXTextField": "champ", "AXTextArea": "champ",
    "AXSearchField": "champ", "AXComboBox": "liste", "AXPopUpButton": "liste", "AXCheckBox": "case",
    "AXRadioButton": "choix", "AXMenuItem": "menu", "AXMenuBarItem": "menu", "AXMenuButton": "menu",
    "AXTab": "onglet", "AXDisclosureTriangle": "bouton", "AXSlider": "curseur", "AXCell": "case de liste",
    "AXRow": "ligne",
]

/// Éléments cliquables de la fenêtre d'une appli, en largeur d'abord (sans IA). La valeur d'un champ
/// (donc d'un mot de passe) n'est jamais lue comme nom.
func elementsMac(_ app: AXUIElement) -> [ElementBrut] {
    let attributs = ["AXRole", "AXTitle", "AXDescription", "AXPosition", "AXSize", "AXChildren", "AXValue",
                     "AXPlaceholderValue", "AXEnabled"]
    var file: [(AXUIElement, Int?)] = []
    if let f = fenetrePrincipale(app) { file.append((f, nil)) }
    if let m = AX.element(AX.lire(app, "AXMenuBar")) { file.append((m, nil)) }
    var trouves: [ElementBrut] = [], tete = 0, vus = 0
    let fin = Date().addingTimeInterval(2.5)
    while tete < file.count && vus < 4000 && trouves.count < 250 && Date() < fin {
        let (el, parentIndex) = file[tete]; tete += 1
        vus += 1
        guard let v = AX.plusieurs(el, attributs), let role = AX.texte(v[0]) else { continue }
        var parent = parentIndex
        if role == "AXStaticText", let p = parent, trouves[p].nom.isEmpty {
            let n = String(AX.nettoyer(AX.texte(v[6])).prefix(80))
            trouves[p].nom = n.isEmpty ? String(AX.nettoyer(AX.texte(v[1])).prefix(80)) : n
        }
        if let r = ROLES_CLIQUABLES[role], let p = AX.point(v[3]), let t = AX.taille(v[4]), t.width > 3, t.height > 3,
           AX.nombre(v[8])?.boolValue != false {
            let titre = AX.nettoyer(AX.texte(v[1])), desc = AX.nettoyer(AX.texte(v[2])), invite = AX.nettoyer(AX.texte(v[7]))
            let nom = !titre.isEmpty ? titre : !desc.isEmpty ? desc : invite
            trouves.append(ElementBrut(nom: String(nom.prefix(80)), role: r, x: p.x, y: p.y, l: t.width, h: t.height, el: el))
            parent = trouves.count - 1
        }
        if role != "AXMenuBarItem" { file.append(contentsOf: AX.elements(v[5]).map { ($0, parent) }) }
    }
    return trouves
}

/// Fenêtre d'une appli lue par l'accessibilité, dans l'ordre de lecture : (titre de l'appli, de la fenêtre, nœuds).
/// Seul ce qui est visible dans la fenêtre est lu. La valeur d'un champ de mot de passe n'est jamais lue.
func arbreMac(_ a: AppliVisee, limite: Int = 2500, delai: Double = 2.0) -> (String, String, [NoeudBrut]) {
    ouvrirContenuWeb(a.el, pid: a.pid)
    let fenetre = fenetrePrincipale(a.el)
    let attributs = ["AXRole", "AXSubrole", "AXTitle", "AXDescription", "AXValue", "AXPlaceholderValue", "AXPosition",
                     "AXSize", "AXChildren", "AXEnabled", "AXFocused"]
    var pile: [(AXUIElement, Int?)] = []
    if let m = AX.element(AX.lire(a.el, "AXMenuBar")) { pile.append((m, nil)) }      // lue en dernier
    if let f = fenetre { pile.append((f, nil)) }
    let cadre = fenetre.flatMap { AX.cadre($0) }
    var bruts: [NoeudBrut] = []
    let fin = Date().addingTimeInterval(delai)
    while bruts.count < limite, Date() < fin, let haut = pile.popLast() {
        let (el, parent) = haut
        guard let v = AX.plusieurs(el, attributs), let role = AX.texte(v[0]) else { continue }
        let sous = AX.texte(v[1])
        let p = AX.point(v[6]), t = AX.taille(v[7])
        let secret = role == "AXSecureTextField" || sous == "AXSecureTextField"
        var valeur: String?
        if let s = AX.texte(v[4]) { valeur = String(AX.nettoyer(s).prefix(300)) }
        else if let n = AX.nombre(v[4]) { valeur = String(n.intValue) }
        let visible = p != nil && t != nil && t!.width > 2 && t!.height > 2
        let menus: Set<String> = ["AXMenuBarItem", "AXMenuItem", "AXMenuBar", "AXMenu"]
        if visible, let c = cadre, !menus.contains(role), let p, let t,
           p.x + t.width < c.minX || p.x > c.maxX || p.y + t.height < c.minY || p.y > c.maxY {
            continue        // hors de la fenêtre (page défilée, liste longue) : ni lu, ni envoyé
        }
        let i: Int?
        if visible || role == "AXMenuBarItem" || role == "AXMenuItem" {
            let titre = AX.nettoyer(AX.texte(v[2])), desc = AX.nettoyer(AX.texte(v[3])), invite = AX.nettoyer(AX.texte(v[5]))
            bruts.append(NoeudBrut(ax: secret ? "AXSecureTextField" : role, nom: !titre.isEmpty ? titre : !desc.isEmpty ? desc : invite,
                                   valeur: secret ? nil : valeur, x: Double(p?.x ?? 0), y: Double(p?.y ?? 0), l: Double(t?.width ?? 0), h: Double(t?.height ?? 0),
                                   parent: parent, focus: AX.nombre(v[10])?.boolValue == true, secret: secret,
                                   inactif: AX.nombre(v[9])?.boolValue == false, el: el))
            i = bruts.count - 1
        } else {
            i = parent
        }
        if role != "AXMenuBarItem" { pile.append(contentsOf: AX.elements(v[8]).reversed().map { ($0, i) }) }
    }
    let titreApp = AX.nettoyer(AX.texte(AX.lire(a.el, "AXTitle")))
    let titreFen = fenetre.map { AX.nettoyer(AX.texte(AX.lire($0, "AXTitle"))) } ?? ""
    return (titreApp.isEmpty ? a.nom : titreApp, titreFen, bruts)
}

/// Vrai : fait. Faux : l'appli ne propose pas cette action (repli permis). Toute autre erreur lève :
/// l'appli a peut-être agi quand même, on ne recommence pas à l'aveugle.
func presserOuRien(_ el: AXUIElement?, _ action: String) throws -> Bool {
    guard let el else { return false }
    let err = AXUIElementPerformAction(el, action as CFString)
    if err == .success { return true }
    if NON_PRIS_EN_CHARGE.contains(err.rawValue) { return false }
    throw ErreurMac.refus("l'appli n'a pas confirmé l'action (elle a pu la faire quand même) : relis l'écran avant de recommencer")
}

/// Donne le focus à un élément, et vérifie qu'il est bien pris.
func focaliser(_ el: AXUIElement?) -> Bool {
    guard let el, AX.ecrire(el, "AXFocused", kCFBooleanTrue) == .success else { return false }
    Thread.sleep(forTimeInterval: 0.08)
    return AX.nombre(AX.lire(el, "AXFocused"))?.boolValue == true
}

/// Vrai si le point tombe bien sur cet élément (ou sur ce qu'il contient). `dans` : l'appli de
/// l'élément, pour viser même une fenêtre cachée par une autre (événements envoyés à l'appli).
func sousLePoint(_ el: AXUIElement, _ p: CGPoint, dans app: AXUIElement? = nil) -> Bool {
    var h = AX.aPosition(p, dans: app)
    for _ in 0..<8 {
        guard let x = h else { return false }
        if CFEqual(x, el) { return true }
        h = AX.element(AX.lire(x, "AXParent"))
    }
    return false
}

/// Rôles sur lesquels un clic gauche simple équivaut à AXPress (sans souris).
let ROLES_PRESSABLES: Set<String> = ["AXButton", "AXLink", "AXCheckBox", "AXRadioButton", "AXMenuItem", "AXMenuBarItem",
                                     "AXPopUpButton", "AXMenuButton", "AXTab", "AXDisclosureTriangle", "AXImage", "AXCell"]

/// L'élément pressable au point (le point peut tomber sur son texte ou son icône), ou nil.
func pressableSous(_ p: CGPoint, dans app: AXUIElement?) -> AXUIElement? {
    var el = AX.aPosition(p, dans: app)
    for _ in 0..<4 {
        guard let e = el else { return nil }
        if let role = AX.texte(AX.lire(e, "AXRole")) {
            if ROLES_PRESSABLES.contains(role) && AX.actions(e).contains("AXPress") { return e }
            if ["AXWindow", "AXWebArea", "AXScrollArea", "AXApplication"].contains(role) { return nil }
        }
        el = AX.element(AX.lire(e, "AXParent"))
    }
    return nil
}

/// (accessibilité, enregistrement de l'écran) pour Orso. Demande si besoin.
@discardableResult
public func autorisationsMac(demander: Bool = true) -> (Bool, Bool) {
    let ax = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": demander] as CFDictionary)
    let ecran = CGPreflightScreenCaptureAccess()
    if !ecran && demander { _ = CGRequestScreenCaptureAccess() }
    return (ax, ecran)
}

/// Phrase à dire si macOS bloque encore ce dont l'outil a besoin, sinon nil. Jamais « aucune fenêtre » par erreur.
/// Limite : macOS ne met souvent à jour l'autorisation d'enregistrer l'écran qu'au redémarrage de l'app.
public func autorisationManquante(_ outil: String) -> String? {
    if ["demander_accord", "se_souvenir", "chercher", "terminal", "ecrire_fichier", "ignorer", "mode_rapide"].contains(outil) { return nil }
    if !AXIsProcessTrusted() {
        return "macOS ne m'autorise pas encore à lire et contrôler les fenêtres. Clique sur l'icône Orso en haut à droite, "
            + "« Réglages et iPhone… », puis « Autoriser » à « Cliquer et taper pour toi »."
    }
    if ["voir", "zoomer", "agir", "attendre_changement"].contains(outil) && !CGPreflightScreenCaptureAccess() {
        return "macOS ne m'autorise pas encore à voir l'écran : je ne vois que le fond d'écran. Icône Orso, "
            + "« Réglages et iPhone… », puis « Autoriser » à « Voir l'écran »."
    }
    return nil
}

/// L'écran est-il verrouillé ?
public func ecranVerrouille() -> Bool {
    guard let d = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
    return (d["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue == true
}
#endif
