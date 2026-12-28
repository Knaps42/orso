#if os(macOS)
import AppKit
import Carbon
import CoreGraphics

// Souris et clavier d'Orso, SANS prendre la souris de l'utilisateur.
//
// Ordre de préférence (voir MainsMac) :
//   1. actions d'accessibilité (AXPress, AXSetValue…) : rien ne bouge ;
//   2. événements envoyés à l'appli visée seulement (CGEvent.postToPid) : le curseur système ne bouge
//      pas, l'utilisateur garde sa souris et son clavier ;
//   3. en dernier recours, le curseur global (CGEvent.post(tap: .cghidEventTap)), seulement si
//      l'utilisateur ne touche à rien, et le curseur est remis où il était.
//
// Limites connues des événements envoyés au pid (à vérifier appli par appli) :
//   - les jeux et applis plein écran qui lisent le matériel directement (SDL, Unity, IOHID) les ignorent ;
//   - une fenêtre qui n'est pas « clé » peut prendre le premier clic pour s'activer (acceptsFirstMouse)
//     sans agir : il faut alors un second clic ;
//   - le clavier d'une appli en arrière-plan peut être ignoré (AppKit n'a pas de fenêtre clé) : on
//     écrit alors par l'accessibilité (AXSelectedText / AXValue) ; les raccourcis cmd+… passent
//     souvent quand même par le menu de l'appli ;
//   - certaines pages web exigent un survol avant le clic : un mouvement est envoyé avant chaque clic.
// Les événements utilisent une source privée : les touches que l'utilisateur tient (cmd, shift…)
// ne se mélangent pas à celles d'Orso.

/// Champ CGEvent « fenêtre sous le pointeur » (kCGMouseEventWindowUnderMousePointer = 91, …ThatCanHandleThisEvent = 92).
private let CHAMP_FENETRE = CGEventField(rawValue: 91)
private let CHAMP_FENETRE_ACTIVE = CGEventField(rawValue: 92)

final class Evenements: @unchecked Sendable {
    let source = CGEventSource(stateID: .privateState)
    /// Dernier événement posté sur le curseur global (pour ne pas le prendre pour l'utilisateur).
    private(set) var dernierGlobal: TimeInterval = 0
    /// Dernier point où Orso a mis le curseur global (pour voir si l'utilisateur reprend sa souris).
    private var _dernierPoint: CGPoint?
    var dernierPointGlobal: CGPoint? { verrou.lock(); defer { verrou.unlock() }; return _dernierPoint }
    func oublierPointGlobal() { verrou.lock(); _dernierPoint = nil; verrou.unlock() }
    private let verrou = NSLock()
    private var carte: [Character: (UInt16, CGEventFlags)] = [:]
    private var carteDe = ""

    enum Voie { case pid(pid_t, fenetre: UInt32?), global }

    // MARK: souris

    private func types(_ bouton: String) -> (CGEventType, CGEventType, CGEventType, CGMouseButton) {
        switch bouton {
        case "right": return (.rightMouseDown, .rightMouseUp, .rightMouseDragged, .right)
        case "middle": return (.otherMouseDown, .otherMouseUp, .otherMouseDragged, .center)
        default: return (.leftMouseDown, .leftMouseUp, .leftMouseDragged, .left)
        }
    }

    private func souris(_ type: CGEventType, _ p: CGPoint, _ bouton: CGMouseButton, flags: CGEventFlags, clics: Int64? = nil,
                        voie: Voie) {
        guard let ev = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: bouton) else { return }
        ev.flags = flags
        if let c = clics { ev.setIntegerValueField(.mouseEventClickState, value: c) }
        poster(ev, voie)
    }

    private func poster(_ ev: CGEvent, _ voie: Voie) {
        switch voie {
        case .pid(let pid, let fenetre):
            if let f = fenetre, f != 0 {
                if let c = CHAMP_FENETRE { ev.setIntegerValueField(c, value: Int64(f)) }
                if let c = CHAMP_FENETRE_ACTIVE { ev.setIntegerValueField(c, value: Int64(f)) }
            }
            ev.postToPid(pid)
        case .global:
            verrou.lock()
            dernierGlobal = ProcessInfo.processInfo.systemUptime
            if ev.type != .keyDown && ev.type != .keyUp && ev.type != .flagsChanged { _dernierPoint = ev.location }
            verrou.unlock()
            ev.post(tap: .cghidEventTap)
        }
    }

    func survoler(_ p: CGPoint, voie: Voie) {
        souris(.mouseMoved, p, .left, flags: [], voie: voie)
    }

    /// Clic (1, 2 ou 3 fois) au point, avec des modificateurs éventuels.
    func cliquer(_ p: CGPoint, bouton: String = "left", fois: Int = 1, flags: CGEventFlags = [], voie: Voie) {
        let (bas, haut, _, b) = types(bouton)
        survoler(p, voie: voie)
        Thread.sleep(forTimeInterval: 0.03)
        for i in 1...max(1, min(fois, 3)) {
            souris(bas, p, b, flags: flags, clics: Int64(i), voie: voie)
            Thread.sleep(forTimeInterval: 0.02)
            souris(haut, p, b, flags: flags, clics: Int64(i), voie: voie)
            if i < fois { Thread.sleep(forTimeInterval: 0.06) }
        }
    }

    func appuyer(_ p: CGPoint, voie: Voie) { souris(.leftMouseDown, p, .left, flags: [], clics: 1, voie: voie) }
    func relacher(_ p: CGPoint, voie: Voie) { souris(.leftMouseUp, p, .left, flags: [], clics: 1, voie: voie) }

    /// Glisser de a à b en 20 pas ; `continuer` est consulté à chaque pas (l'utilisateur reprend la main).
    func glisser(_ a: CGPoint, _ b: CGPoint, flags: CGEventFlags = [], voie: Voie, continuer: () -> Bool) {
        survoler(a, voie: voie)
        Thread.sleep(forTimeInterval: 0.05)
        souris(.leftMouseDown, a, .left, flags: flags, clics: 1, voie: voie)
        var dernier = a
        defer { souris(.leftMouseUp, dernier, .left, flags: flags, clics: 1, voie: voie) }
        // geste humain : appui tenu, petit décollage (seuil des bibliothèques de tri), trajet progressif
        // avec accélération puis freinage, arrêt sur la cible avant de lâcher (sinon le site l'ignore)
        Thread.sleep(forTimeInterval: 0.18)
        let n = Int(max(30, min(90, hypot(b.x - a.x, b.y - a.y) / 6)))
        for i in 1...4 {
            guard continuer() else { return }
            dernier = CGPoint(x: a.x + CGFloat(i) * 2, y: a.y + CGFloat(i))
            souris(.leftMouseDragged, dernier, .left, flags: flags, voie: voie)
            Thread.sleep(forTimeInterval: 0.03)
        }
        Thread.sleep(forTimeInterval: 0.12)
        let depart = dernier
        for i in 1...n {
            guard continuer() else { return }
            let t = Double(i) / Double(n)
            let k = CGFloat(t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2)
            dernier = CGPoint(x: depart.x + (b.x - depart.x) * k, y: depart.y + (b.y - depart.y) * k)
            souris(.leftMouseDragged, dernier, .left, flags: flags, voie: voie)
            Thread.sleep(forTimeInterval: 0.012)
        }
        for d in [CGFloat(1), -1, 0] {         // petit frémissement sur la cible : déclenche le survol de la zone de dépôt
            dernier = CGPoint(x: b.x + d, y: b.y)
            souris(.leftMouseDragged, dernier, .left, flags: flags, voie: voie)
            Thread.sleep(forTimeInterval: 0.08)
        }
        Thread.sleep(forTimeInterval: 0.2)
    }

    /// Défilement en lignes : dy > 0 vers le haut, dx > 0 vers la droite.
    func defiler(_ p: CGPoint, dx: Int, dy: Int, flags: CGEventFlags = [], voie: Voie) {
        survoler(p, voie: voie)
        guard let ev = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 2,
                               wheel1: Int32(max(-50, min(50, dy))), wheel2: Int32(max(-50, min(50, dx))), wheel3: 0) else { return }
        ev.location = p
        ev.flags = flags
        poster(ev, voie)
    }

    /// Défilement « deux doigts » comme le trackpad : pixels, continu, avec phases début / suite / fin.
    /// Les navigateurs (Firefox, Chrome, Safari) suivent ce geste bien mieux que la molette en lignes, qu'ils
    /// ignorent souvent quand elle arrive à une fenêtre en arrière-plan (28/12 : Tinder ne défilait pas).
    /// dy > 0 : vers le haut (contenu qui descend), comme la molette. Jamais de modificateur (Cmd/Ctrl = zoom).
    func defilerTrackpad(_ p: CGPoint, dx: Int, dy: Int, voie: Voie) {
        survoler(p, voie: voie)
        let totalY = Double(max(-60, min(60, dy))) * 40, totalX = Double(max(-60, min(60, dx))) * 40
        let pas = max(6, min(30, Int(max(abs(totalY), abs(totalX)) / 30)))
        func un(_ y: Double, _ x: Double, phase: Int64) {
            guard let ev = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                                   wheel1: Int32(y.rounded()), wheel2: Int32(x.rounded()), wheel3: 0) else { return }
            ev.location = p
            ev.flags = []
            ev.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            ev.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            poster(ev, voie)
        }
        un(0, 0, phase: 1)                                   // kCGScrollPhaseBegan
        for i in 0..<pas {
            // accélère puis freine, comme un vrai glissement de deux doigts
            let t = Double(i) + 0.5, n = Double(pas)
            let poids = sin(.pi * t / n) * .pi / (2 * n)
            un(totalY * poids, totalX * poids, phase: 2)     // kCGScrollPhaseChanged
            Thread.sleep(forTimeInterval: 0.012)
        }
        un(0, 0, phase: 4)                                   // kCGScrollPhaseEnded
    }

    /// Position actuelle du curseur système (origine en haut à gauche).
    static func positionSouris() -> CGPoint { CGEvent(source: nil)?.location ?? .zero }

    /// Remet le curseur système là où l'utilisateur l'avait laissé.
    static func remettreSouris(_ p: CGPoint) {
        CGWarpMouseCursorPosition(p)
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    // MARK: clavier

    /// Caractère → (code de touche, modificateurs) selon la disposition ACTUELLE du clavier (AZERTY…).
    /// macOS exige de lire la disposition dans le fil principal.
    func carteClavier() -> [Character: (UInt16, CGEventFlags)] {
        let lire = { () -> (String, [Character: (UInt16, CGEventFlags)]) in
            guard let src = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() else { return ("", [:]) }
            let id = TISGetInputSourceProperty(src, kTISPropertyInputSourceID).map {
                Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String } ?? ""
            if id == self.carteDe && !self.carte.isEmpty { return (id, self.carte) }
            guard let brut = TISGetInputSourceProperty(src, kTISPropertyUnicodeKeyLayoutData) else { return (id, [:]) }
            let donnees = Unmanaged<CFData>.fromOpaque(brut).takeUnretainedValue()
            guard let octets = CFDataGetBytePtr(donnees) else { return (id, [:]) }
            let disposition = UnsafeRawPointer(octets).assumingMemoryBound(to: UCKeyboardLayout.self)
            var carte: [Character: (UInt16, CGEventFlags)] = [:]
            // modificateurs au format UCKeyTranslate : (EventModifiers >> 8) & 0xFF ; shift = 2, option = 8
            let etats: [(UInt32, CGEventFlags)] = [(0, []), (2, .maskShift), (8, .maskAlternate), (10, [.maskShift, .maskAlternate])]
            for (etat, flags) in etats {
                for code in 0..<128 {
                    var mort: UInt32 = 0, n = 0
                    var car = [UniChar](repeating: 0, count: 4)
                    let err = UCKeyTranslate(disposition, UInt16(code), UInt16(kUCKeyActionDisplay), etat, UInt32(LMGetKbdType()),
                                             OptionBits(kUCKeyTranslateNoDeadKeysMask), &mort, 4, &n, &car)
                    guard err == noErr, n == 1, let s = Unicode.Scalar(car[0]) else { continue }
                    let c = Character(s)
                    if carte[c] == nil { carte[c] = (UInt16(code), flags) }
                }
            }
            return (id, carte)
        }
        let (id, c) = Thread.isMainThread ? lire() : DispatchQueue.main.sync(execute: lire)
        verrou.lock(); carte = c; carteDe = id; verrou.unlock()
        return c
    }

    private func touche(_ code: UInt16, bas: Bool, flags: CGEventFlags, texte: [UniChar]? = nil, voie: Voie) {
        guard let ev = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: bas) else { return }
        ev.flags = flags
        if let t = texte { t.withUnsafeBufferPointer { ev.keyboardSetUnicodeString(stringLength: t.count, unicodeString: $0.baseAddress) } }
        poster(ev, voie)
    }

    /// Une combinaison (« cmd+t », « return », « media_play_pause ») ; `tenir` : secondes d'appui.
    func combinaison(_ c: Combinaison, voie: Voie, tenir: Double = 0.02) throws {
        var flags = CGEventFlags()
        if c.cmd { flags.insert(.maskCommand) }
        if c.ctrl { flags.insert(.maskControl) }
        if c.alt { flags.insert(.maskAlternate) }
        if c.shift { flags.insert(.maskShift) }
        switch c.touche {
        case .media(let m)?:
            Evenements.toucheMedia(m)
        case .code(let code)?:
            touche(code, bas: true, flags: flags, voie: voie)
            Thread.sleep(forTimeInterval: tenir)
            touche(code, bas: false, flags: flags, voie: voie)
        case .caractere(let ch)?:
            let carte = carteClavier()
            guard let trouvee = carte[ch] ?? carte[Character(ch.uppercased())] else {
                throw ErreurMac.refus("la touche « \(ch) » n'existe pas sur ce clavier")
            }
            let (code, avec) = trouvee
            let f = flags.union(avec)
            touche(code, bas: true, flags: f, voie: voie)
            Thread.sleep(forTimeInterval: tenir)
            touche(code, bas: false, flags: f, voie: voie)
        case nil:       // modificateurs seuls : rien à envoyer avec une source privée
            Thread.sleep(forTimeInterval: tenir)
        }
    }

    /// Écrit un texte caractère par caractère, en Unicode direct : indépendant du clavier (AZERTY,
    /// accents, emojis). Retour à la ligne = Entrée, tabulation = Tab.
    func ecrire(_ texte: String, voie: Voie, continuer: () throws -> Void) rethrows {
        let carte = carteClavier()
        for ch in texte.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n") {
            try continuer()
            if ch == "\n" || ch == "\t" {
                let code: UInt16 = ch == "\n" ? 36 : 48
                touche(code, bas: true, flags: [], voie: voie)
                touche(code, bas: false, flags: [], voie: voie)
            } else {
                let u = Array(String(ch).utf16)
                let (code, flags) = carte[ch] ?? (0, [])
                touche(code, bas: true, flags: flags, texte: u, voie: voie)
                touche(code, bas: false, flags: flags, texte: u, voie: voie)
            }
            Thread.sleep(forTimeInterval: 0.008)
        }
    }

    /// Touches multimédia (lecture/pause, suivant, volume) : pour tout le système, comme le clavier du Mac.
    static func toucheMedia(_ code: Int32) {
        for bas in [true, false] {
            let etat = bas ? 0xa : 0xb
            let ev = NSEvent.otherEvent(with: .systemDefined, location: .zero,
                                        modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(etat << 8)), timestamp: 0,
                                        windowNumber: 0, context: nil, subtype: 8,
                                        data1: Int((code << 16) | Int32(etat << 8)), data2: -1)
            ev?.cgEvent?.post(tap: .cghidEventTap)
        }
    }

    // MARK: l'utilisateur est-il là ?

    /// Secondes depuis le dernier geste de souris (mouvement, clic, molette).
    static func calmeSouris() -> Double {
        let types: [CGEventType] = [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseDragged,
                                    .rightMouseDragged, .scrollWheel]
        return types.map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? 1e9
    }

    /// Secondes depuis le dernier geste MATÉRIEL de l'utilisateur (souris, clavier, molette).
    static func calmeUtilisateur() -> Double {
        let types: [CGEventType] = [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseDragged,
                                    .keyDown, .flagsChanged, .scrollWheel]
        return types.map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? 1e9
    }
}
#endif
