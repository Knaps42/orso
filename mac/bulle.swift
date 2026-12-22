// Ce qu'Orso montre à l'écran, dessiné par l'app : de petites cartes qui s'empilent comme des notifications,
// une par information (ce que tu as dit, ce qu'il fait, sa réponse), qui apparaissent puis s'effacent seules.
// Une seule carte « vivante » en haut montre l'état du moment (il écoute, il réfléchit, il attend ton feu vert),
// avec une orbe qui bat au rythme de ta voix. La pile se déplace à la souris (position gardée) ; double-clic = retour.
// Le moteur parle à l'app en UDP local (127.0.0.1:8766), avec les messages de voyant.py :
//   {"etat": "repos|ecoute|reflechit|agit|accord", "texte": "…"}   {"bulle": "…", "qui": "claude|systeme|toi"}
// Rien de tout cela n'apparaît dans les captures d'écran d'Orso.
import AppKit
import Network
import QuartzCore
import SwiftUI

enum Sorte { case toi, action, reponse, systeme }

struct Carte: Identifiable, Equatable {
    let id = UUID()
    let sorte: Sorte
    let texte: String
}

final class EtatBulle: ObservableObject {
    @Published var etat = "repos"
    @Published var vivant = ""             // texte de la carte d'état (vide = carte cachée)
    @Published var cartes: [Carte] = []
    @Published var niveau: CGFloat = 0
    /// Il écoute (conversation ouverte) : seule l'orbe s'affiche, sans texte.
    @Published var orbe = false
    var visible: Bool { orbe || !vivant.isEmpty || !cartes.isEmpty }
}

private let teintes: [String: Color] = [
    "repos": Color(red: 0.55, green: 0.55, blue: 1), "ecoute": Color(red: 0.25, green: 0.82, blue: 1),
    "reflechit": Color(red: 0.70, green: 0.48, blue: 1), "agit": Color(red: 1, green: 0.58, blue: 0.30),
    "accord": Color(red: 1, green: 0.78, blue: 0.25),
]

private let irise: [Color] = [.orange, .pink, .purple, .blue, .cyan, .orange]

/// Orbe irisée (comme le logo) : elle tourne doucement, et grossit avec ta voix.
struct Orbe: View {
    let teinte: Color
    let niveau: CGFloat
    @State private var tour = false
    var body: some View {
        ZStack {
            Circle()
                .fill(AngularGradient(colors: irise, center: .center))
                .blur(radius: 6)
                .opacity(0.55 + Double(niveau) * 0.45)
                .scaleEffect(0.9 + niveau * 0.6)
            Circle()
                .strokeBorder(AngularGradient(colors: irise, center: .center), lineWidth: 3)
                .rotationEffect(.degrees(tour ? 360 : 0))
            Circle().fill(teinte.opacity(0.9)).frame(width: 6, height: 6)
        }
        .frame(width: 22, height: 22)
        .animation(.easeOut(duration: 0.12), value: niveau)
        .onAppear { withAnimation(.linear(duration: 4).repeatForever(autoreverses: false)) { tour = true } }
    }
}

/// Une carte : verre sombre, coins continus, une icône discrète et une ou plusieurs lignes de texte.
struct VueCarte<Icone: View>: View {
    let icone: Icone
    let texte: String
    var taille: CGFloat = 13
    var poids: Font.Weight = .regular
    var couleur: Color = .white
    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            icone.frame(width: 22, height: 22)
            if texte.count > 420 {      // réponse longue : tout le texte, avec défilement
                ScrollView(.vertical, showsIndicators: true) {
                    Text(texte)
                        .font(.system(size: taille, weight: poids, design: .rounded))
                        .foregroundColor(couleur)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: 380, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(width: 380, height: 300)
            } else {
                Text(texte)
                    .font(.system(size: taille, weight: poids, design: .rounded))
                    .foregroundColor(couleur)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 380, alignment: .leading)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.black.opacity(0.35)))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 1))
                .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
        )
        .environment(\.colorScheme, .dark)
    }
}

struct IconeCarte: View {
    let sorte: Sorte
    var body: some View {
        let nom: String
        let teinte: Color
        switch sorte {
        case .toi: nom = "person.wave.2.fill"; teinte = .white.opacity(0.7)
        case .action: nom = "cursorarrow.click.2"; teinte = Color(red: 1, green: 0.62, blue: 0.35)
        case .reponse: nom = "sparkle"; teinte = Color(red: 0.75, green: 0.6, blue: 1)
        case .systeme: nom = "info.circle.fill"; teinte = Color(red: 1, green: 0.82, blue: 0.4)
        }
        return Image(systemName: nom).font(.system(size: 13, weight: .semibold)).foregroundColor(teinte)
    }
}

struct VueBulle: View {
    @ObservedObject var e: EtatBulle

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if e.orbe && e.vivant.isEmpty {       // il t'écoute : l'orbe seule, sans un mot
                Orbe(teinte: teintes[e.etat] ?? .white, niveau: e.niveau)
                    .scaleEffect(1.6)
                    .frame(width: 40, height: 40)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
            if !e.vivant.isEmpty {
                VueCarte(icone: Orbe(teinte: teintes[e.etat] ?? .white, niveau: e.niveau), texte: e.vivant,
                         poids: .semibold)
                    .transition(.asymmetric(insertion: .scale(scale: 0.9).combined(with: .opacity), removal: .opacity))
            }
            ForEach(e.cartes) { c in
                VueCarte(icone: IconeCarte(sorte: c.sorte), texte: c.texte,
                         taille: c.sorte == .reponse ? 14 : 13,
                         couleur: c.sorte == .toi ? .white.opacity(0.75) : .white)
                    .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity),
                                            removal: .opacity.combined(with: .scale(scale: 0.95))))
            }
        }
        .padding(14)          // marge pour les ombres
        .fixedSize(horizontal: true, vertical: true)
        .animation(.spring(response: 0.38, dampingFraction: 0.82), value: e.cartes)
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: e.vivant)
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: e.orbe)
    }
}

/// Panneau sans bord qui ne prend jamais le clavier.
final class PanneauBulle: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// La pile se déplace à la souris (glisser) ; double-clic = retour à sa place d'origine.
final class HoteBulle: NSHostingView<VueBulle> {
    var auDoubleClic: (() -> Void)?
    var apresDeplacement: (() -> Void)?
    var auClic: (() -> Void)?
    private var depart = NSPoint.zero
    private var bouge = false
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { auDoubleClic?(); return }
        depart = event.locationInWindow
        bouge = false
    }
    override func mouseDragged(with event: NSEvent) {
        guard let w = window else { return }
        let p = NSEvent.mouseLocation
        bouge = true
        w.setFrameOrigin(NSPoint(x: p.x - depart.x, y: p.y - depart.y))
    }
    override func mouseUp(with event: NSEvent) {
        if event.clickCount < 2 { bouge ? apresDeplacement?() : auClic?() }   // un simple clic ferme les réponses
    }
}

final class Bulle: NSObject {
    static let port: UInt16 = 8766
    let e = EtatBulle()
    private var panneau: PanneauBulle!
    private var hote: HoteBulle!
    private var liseré: NSPanel?
    private var ecouteur: NWListener?
    private var cacher: DispatchWorkItem?
    private var minuterie: Timer?
    private var derniere = ""
    var niveauMicro: () -> CGFloat = { 0 }

    func demarrer() {
        hote = HoteBulle(rootView: VueBulle(e: e))
        panneau = PanneauBulle(contentRect: NSRect(x: 0, y: 0, width: 200, height: 60),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panneau.isOpaque = false
        panneau.backgroundColor = .clear
        panneau.hasShadow = false
        panneau.level = .statusBar
        panneau.sharingType = .none
        panneau.hidesOnDeactivate = false
        panneau.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        panneau.contentView = hote
        hote.auDoubleClic = { [weak self] in
            UserDefaults.standard.removeObject(forKey: "bulle.position")
            self?.ajuster(replacer: true)
        }
        hote.apresDeplacement = { [weak self] in self?.deplacee() }
        hote.auClic = { [weak self] in
            guard let s = self else { return }
            s.e.cartes.removeAll()
            s.derniere = ""
            s.ajuster()
        }
        ecouter()
        minuterie = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            guard let s = self, s.panneau.isVisible, s.e.orbe || !s.e.vivant.isEmpty else { return }
            let n = min(1, s.niveauMicro() * 3)
            if abs(n - s.e.niveau) > 0.02 { s.e.niveau = n }
        }
    }

    func arreter() {
        ecouteur?.cancel()
        minuterie?.invalidate()
        panneau?.orderOut(nil)
        liseré?.orderOut(nil)
    }

    // MARK: messages du moteur

    private func ecouter() {
        let p = NWParameters.udp
        p.requiredInterfaceType = .loopback
        p.allowLocalEndpointReuse = true
        guard let port = NWEndpoint.Port(rawValue: Bulle.port), let l = try? NWListener(using: p, on: port) else { return }
        l.newConnectionHandler = { [weak self] c in
            c.start(queue: .main)
            self?.lire(c)
        }
        l.start(queue: .main)
        ecouteur = l
    }

    private func lire(_ c: NWConnection) {
        c.receiveMessage { [weak self] data, _, _, erreur in
            if let d = data, let m = try? JSONSerialization.jsonObject(with: d) as? [String: Any] { self?.recevoir(m) }
            if erreur == nil { self?.lire(c) }
        }
    }

    private static func propre(_ t: String) -> String {
        let s = t.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: "«» \""))
        return String(s.prefix(6000))
    }

    func recevoir(_ m: [String: Any]) {
        if let etat = m["etat"] as? String {
            let nouvel = teintes[etat] != nil ? etat : "repos"
            let texte = Bulle.propre((m["texte"] as? String) ?? "")
            let sorte = (m["sorte"] as? String) ?? ""
            e.etat = nouvel
            switch nouvel {
            case "repos":
                e.vivant = ""
                e.orbe = false
            case "ecoute":
                // il t'écoute : l'orbe seule (pas de « J'écoute » écrit)
                e.vivant = ""
                e.orbe = true
            case "reflechit":
                // ta phrase devient une carte à part ; l'orbe (violette) montre qu'il travaille
                e.orbe = true
                if sorte == "toi" && !texte.isEmpty { ajouter(.toi, texte) }
                e.vivant = sorte == "pense" && !texte.isEmpty ? texte : ""
            case "agit":
                e.orbe = true
                e.vivant = ""
                if !texte.isEmpty { ajouter(.action, texte) }
            case "accord":
                e.orbe = true
                e.vivant = texte.isEmpty ? "J'attends ton feu vert" : texte
            default:
                break
            }
            montrerLiseré(nouvel == "agit" || nouvel == "reflechit" || nouvel == "accord")
        }
        if let texte = m["bulle"] as? String {
            let t = Bulle.propre(texte)
            let qui = (m["qui"] as? String) ?? "claude"
            if !t.isEmpty { ajouter(qui == "systeme" ? .systeme : qui == "toi" ? .toi : .reponse, t) }
        }
        ajuster()
    }

    /// Une carte par information : ta phrase (brève), ce qu'il fait (une seule carte, mise à jour sur place),
    /// sa réponse (reste affichée en entier jusqu'à un clic ou ta prochaine phrase).
    private func ajouter(_ sorte: Sorte, _ texte: String) {
        guard texte != derniere else { return }         // pas deux fois la même carte d'affilée
        derniere = texte
        if sorte == .toi { e.cartes.removeAll { $0.sorte == .reponse || $0.sorte == .systeme } }   // nouvelle demande : on range
        if sorte == .action { e.cartes.removeAll { $0.sorte == .action } }                       // action remplacée sur place
        let c = Carte(sorte: sorte, texte: texte)
        e.cartes.append(c)
        if e.cartes.count > 3 { e.cartes.removeFirst(e.cartes.count - 3) }
        let duree: Double
        switch sorte {
        case .toi: duree = 4
        case .action: duree = 6
        case .systeme: duree = min(20, 6 + Double(texte.count) / 14)
        case .reponse: duree = texte.count > 160 ? 600 : min(30, 8 + Double(texte.count) / 10)   // longue : reste jusqu'au clic
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + duree) { [weak self] in
            guard let s = self else { return }
            s.e.cartes.removeAll { $0.id == c.id }
            if s.derniere == texte { s.derniere = "" }
            s.ajuster()
        }
    }

    // MARK: taille et place

    /// La fenêtre prend la taille de la pile ; son coin haut-gauche reste où tu l'as mis.
    private func ajuster(replacer: Bool = false) {
        cacher?.cancel()
        if !e.visible {
            let t = DispatchWorkItem { [weak self] in
                guard let s = self, !s.e.visible else { return }
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.3
                    s.panneau.animator().alphaValue = 0
                }, completionHandler: {
                    if !s.e.visible { s.panneau.orderOut(nil) }
                    s.panneau.alphaValue = 1
                })
            }
            cacher = t
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: t)
            return
        }
        DispatchQueue.main.async { [self] in
            hote.layoutSubtreeIfNeeded()
            let taille = hote.fittingSize
            let ecran = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
            let haut: NSPoint
            if !replacer, panneau.isVisible {
                haut = NSPoint(x: panneau.frame.minX, y: panneau.frame.maxY)
            } else if let p = UserDefaults.standard.array(forKey: "bulle.position") as? [Double], p.count == 2 {
                haut = NSPoint(x: p[0], y: p[1])
            } else {
                haut = NSPoint(x: ecran.maxX - taille.width - 8, y: ecran.maxY - 4)     // en haut à droite, comme les notifications
            }
            var cadre = NSRect(x: haut.x, y: haut.y - taille.height, width: taille.width, height: taille.height)
            cadre.origin.x = min(max(cadre.minX, ecran.minX), ecran.maxX - cadre.width)
            cadre.origin.y = min(max(cadre.minY, ecran.minY), ecran.maxY - cadre.height)
            panneau.setFrame(cadre, display: true)
            if !panneau.isVisible {
                panneau.alphaValue = 0
                panneau.orderFrontRegardless()
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.22
                    panneau.animator().alphaValue = 1
                }
            }
        }
    }

    private func deplacee() {
        UserDefaults.standard.set([Double(panneau.frame.minX), Double(panneau.frame.maxY)], forKey: "bulle.position")
    }

    // MARK: liseré autour de l'écran quand Orso a la main

    private func montrerLiseré(_ oui: Bool) {
        guard oui else { liseré?.orderOut(nil); return }
        if liseré == nil {
            let ecran = (NSScreen.main ?? NSScreen.screens[0]).frame
            let p = NSPanel(contentRect: ecran, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.ignoresMouseEvents = true
            p.level = .statusBar
            p.sharingType = .none
            p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
            let v = NSView(frame: NSRect(origin: .zero, size: ecran.size))
            v.wantsLayer = true
            v.layer?.borderWidth = 2
            v.layer?.cornerRadius = 10
            v.layer?.shadowOpacity = 1
            v.layer?.shadowRadius = 14
            p.contentView = v
            liseré = p
        }
        let c = NSColor(teintes[e.etat] ?? .orange)
        liseré?.contentView?.layer?.borderColor = c.withAlphaComponent(0.7).cgColor
        liseré?.contentView?.layer?.shadowColor = c.cgColor
        liseré?.orderFrontRegardless()
    }
}
