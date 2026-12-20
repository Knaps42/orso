// La bulle d'Orso, dessinée par l'app (remplace voyant.py) : une seule fenêtre flottante, en verre dépoli,
// avec une orbe vivante qui bat au rythme de ta voix, ce qu'Orso a compris, ce qu'il fait et sa réponse.
// Elle se déplace où tu veux à la souris (position gardée) ; double-clic = retour en haut au centre.
// Le moteur lui parle par des messages JSON en UDP sur 127.0.0.1 (mêmes messages qu'avant pour voyant.py) :
//   {"etat": "repos|ecoute|reflechit|agit|accord", "texte": "…"}   {"bulle": "…", "qui": "claude|systeme|toi"}
// Elle n'apparaît pas dans les captures d'écran d'Orso (il ne se voit pas lui-même).
import AppKit
import Network
import QuartzCore
import SwiftUI

final class EtatBulle: ObservableObject {
    @Published var etat = "repos"
    @Published var ligne = ""            // ce qu'Orso fait ou a compris (une ligne)
    @Published var reponse = ""          // sa réponse ou un message (plusieurs lignes)
    @Published var qui = "claude"
    @Published var niveau: CGFloat = 0   // voix captée, 0…1
    var visible: Bool { etat != "repos" || !reponse.isEmpty }
}

private let couleurs: [String: Color] = [
    "repos": Color(red: 0.35, green: 0.55, blue: 1), "ecoute": Color(red: 0.13, green: 0.80, blue: 0.95),
    "reflechit": Color(red: 0.66, green: 0.45, blue: 1), "agit": Color(red: 1, green: 0.56, blue: 0.24),
    "accord": Color(red: 0.98, green: 0.74, blue: 0.18),
]
private let mots = ["repos": "Orso est là", "ecoute": "J'écoute…", "reflechit": "Je m'en occupe…",
                    "agit": "J'y vais…", "accord": "J'attends ton feu vert"]

struct Orbe: View {
    let couleur: Color
    let niveau: CGFloat
    let actif: Bool
    @State private var phase = false
    var body: some View {
        ZStack {
            Circle().fill(couleur.opacity(0.28))
                .scaleEffect(1 + niveau * 0.9 + (actif && phase ? 0.18 : 0))
            Circle().fill(RadialGradient(colors: [.white.opacity(0.95), couleur, couleur.opacity(0.7)],
                                         center: .init(x: 0.35, y: 0.3), startRadius: 0, endRadius: 11))
                .frame(width: 14, height: 14)
                .shadow(color: couleur.opacity(0.9), radius: 5 + niveau * 8)
        }
        .frame(width: 26, height: 26)
        .animation(.easeOut(duration: 0.12), value: niveau)
        .onAppear { withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { phase = true } }
    }
}

struct VueBulle: View {
    @ObservedObject var e: EtatBulle
    var body: some View {
        let c = couleurs[e.etat] ?? couleurs["repos"]!
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Orbe(couleur: c, niveau: e.niveau, actif: e.etat != "repos")
                Text(e.ligne.isEmpty ? (mots[e.etat] ?? "") : e.ligne)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.95))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
            }
            if !e.reponse.isEmpty {
                Text(e.reponse)
                    .font(.system(size: 14, weight: .regular, design: .rounded))
                    .foregroundStyle(e.qui == "systeme" ? Color(red: 1, green: 0.86, blue: 0.55) : .white)
                    .lineLimit(8)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 34)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .frame(maxWidth: 420, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(.ultraThinMaterial)
                .environment(\.colorScheme, .dark)
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(LinearGradient(colors: [c.opacity(0.9), c.opacity(0.25)], startPoint: .topLeading,
                                                 endPoint: .bottomTrailing), lineWidth: 1.2))
                .shadow(color: c.opacity(0.35), radius: 14)
        )
        .fixedSize(horizontal: true, vertical: true)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: e.reponse)
        .animation(.easeInOut(duration: 0.25), value: e.etat)
    }
}

/// Panneau sans bord qui ne prend jamais le clavier.
final class PanneauBulle: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// La vue de la bulle : se déplace à la souris (glisser), double-clic = retour à sa place d'origine.
final class HoteBulle: NSHostingView<VueBulle> {
    var auDoubleClic: (() -> Void)?
    var apresDeplacement: (() -> Void)?
    private var depart = NSPoint.zero
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { auDoubleClic?(); return }
        depart = event.locationInWindow
    }
    override func mouseDragged(with event: NSEvent) {
        guard let w = window else { return }
        let p = NSEvent.mouseLocation
        w.setFrameOrigin(NSPoint(x: p.x - depart.x, y: p.y - depart.y))
    }
    override func mouseUp(with event: NSEvent) {
        if event.clickCount < 2 { apresDeplacement?() }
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
    private var cacherReponse: DispatchWorkItem?
    private var minuterie: Timer?
    var niveauMicro: () -> CGFloat = { 0 }

    func demarrer() {
        hote = HoteBulle(rootView: VueBulle(e: e))
        panneau = PanneauBulle(contentRect: NSRect(x: 0, y: 0, width: 200, height: 44),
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
        ecouter()
        // la voix captée anime l'orbe (20 images/s, seulement quand la bulle est visible)
        minuterie = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            guard let s = self, s.panneau.isVisible else { return }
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

    func recevoir(_ m: [String: Any]) {
        if let etat = m["etat"] as? String {
            e.etat = couleurs[etat] != nil ? etat : "repos"
            e.ligne = ((m["texte"] as? String) ?? "").replacingOccurrences(of: "\n", with: " ")
            montrerLiseré(e.etat == "agit" || e.etat == "reflechit" || e.etat == "accord")
        }
        if let texte = m["bulle"] as? String, !texte.trimmingCharacters(in: .whitespaces).isEmpty {
            e.qui = (m["qui"] as? String) ?? "claude"
            e.reponse = String(texte.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(600))
            cacherReponse?.cancel()
            let tache = DispatchWorkItem { [weak self] in self?.e.reponse = ""; self?.ajuster() }
            cacherReponse = tache
            DispatchQueue.main.asyncAfter(deadline: .now() + min(20, 5 + Double(e.reponse.count) / 18), execute: tache)
        }
        ajuster()
    }

    // MARK: taille et place

    /// La fenêtre prend exactement la taille du contenu, quel que soit le texte (fini la bulle trop petite).
    private func ajuster(replacer: Bool = false) {
        cacher?.cancel()
        if !e.visible {
            let t = DispatchWorkItem { [weak self] in
                guard let s = self, !s.e.visible else { return }
                // disparition en fondu
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.35
                    s.panneau.animator().alphaValue = 0
                }, completionHandler: {
                    if !s.e.visible { s.panneau.orderOut(nil) }
                    s.panneau.alphaValue = 1
                })
            }
            cacher = t
            DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: t)
        }
        DispatchQueue.main.async { [self] in
            hote.layoutSubtreeIfNeeded()
            let taille = hote.fittingSize
            let ecran = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
            var haut: NSPoint      // coin haut-gauche gardé : la bulle grandit vers le bas
            if !replacer, panneau.isVisible {
                haut = NSPoint(x: panneau.frame.minX, y: panneau.frame.maxY)
            } else if let p = UserDefaults.standard.array(forKey: "bulle.position") as? [Double], p.count == 2 {
                haut = NSPoint(x: p[0], y: p[1])
            } else {
                haut = NSPoint(x: ecran.midX - taille.width / 2, y: ecran.maxY - 8)
            }
            var cadre = NSRect(x: haut.x, y: haut.y - taille.height, width: taille.width, height: taille.height)
            // toujours entièrement à l'écran
            cadre.origin.x = min(max(cadre.minX, ecran.minX + 4), ecran.maxX - cadre.width - 4)
            cadre.origin.y = min(max(cadre.minY, ecran.minY + 4), ecran.maxY - cadre.height)
            panneau.setFrame(cadre, display: true, animate: panneau.isVisible && !replacer)
            if e.visible && !panneau.isVisible {
                // apparition : fondu et léger rebond depuis le haut
                panneau.alphaValue = 0
                let arrivee = panneau.frame
                panneau.setFrame(arrivee.offsetBy(dx: 0, dy: 10), display: false)
                panneau.orderFrontRegardless()
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.28
                    ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1.15)
                    panneau.animator().alphaValue = 1
                    panneau.animator().setFrame(arrivee, display: true)
                }
            } else if e.visible {
                panneau.orderFrontRegardless()
            }
        }
    }

    /// Déplacée par toi : on retient l'endroit (coin haut-gauche), même après redémarrage.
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
            v.layer?.borderWidth = 3
            v.layer?.cornerRadius = 10
            v.layer?.shadowOpacity = 1
            v.layer?.shadowRadius = 12
            p.contentView = v
            liseré = p
        }
        let c = NSColor(couleurs[e.etat] ?? .orange)
        liseré?.contentView?.layer?.borderColor = c.withAlphaComponent(0.85).cgColor
        liseré?.contentView?.layer?.shadowColor = c.cgColor
        liseré?.orderFrontRegardless()
    }
}
