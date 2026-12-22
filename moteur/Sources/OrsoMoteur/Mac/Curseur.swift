#if os(macOS)
import AppKit
import QuartzCore

// Le curseur d'Orso : un anneau irisé (comme le logo) qui glisse jusqu'au point d'action et fait une
// onde au clic. Il est dessiné dans un petit panneau transparent au-dessus de tout, qui ignore la
// souris, ne devient jamais clé, n'active jamais Orso et ne ramène aucune fenêtre devant : la fenêtre
// que l'utilisateur regarde (même en plein écran) reste la sienne. Un curseur par tâche ; plusieurs
// peuvent être visibles en même temps. Absent des captures d'Orso (exclu de ScreenCaptureKit, et
// `sharingType = .none` pour l'ancienne capture).

private final class PanneauCurseur: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private let IRISE: [CGColor] = [
    CGColor(red: 1, green: 0.58, blue: 0.2, alpha: 1), CGColor(red: 1, green: 0.3, blue: 0.6, alpha: 1),
    CGColor(red: 0.62, green: 0.35, blue: 1, alpha: 1), CGColor(red: 0.25, green: 0.5, blue: 1, alpha: 1),
    CGColor(red: 0.2, green: 0.85, blue: 1, alpha: 1), CGColor(red: 1, green: 0.58, blue: 0.2, alpha: 1),
]

@MainActor
public final class CurseurOrso {
    public let tache: String
    static let cote: CGFloat = 110          // panneau ; l'anneau fait 30 points, l'onde déborde
    static let rayon: CGFloat = 15
    private let panneau: PanneauCurseur
    private let racine: CALayer
    private let anneau: CAGradientLayer
    private var position: CGPoint?          // point visé, en points écran (origine en haut à gauche)
    private var effacement: Task<Void, Never>?

    init(tache: String, etiquette: String, decalage: Int) {
        self.tache = tache
        let c = CurseurOrso.cote
        let pan = PanneauCurseur(contentRect: NSRect(x: 0, y: 0, width: c, height: c),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        pan.isOpaque = false
        pan.backgroundColor = .clear
        pan.hasShadow = false
        pan.ignoresMouseEvents = true
        pan.level = .screenSaver
        pan.sharingType = .none
        pan.hidesOnDeactivate = false
        pan.isReleasedWhenClosed = false
        pan.becomesKeyOnlyIfNeeded = true
        pan.animationBehavior = .none
        pan.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        let vue = NSView(frame: NSRect(x: 0, y: 0, width: c, height: c))
        vue.wantsLayer = true
        pan.contentView = vue
        let rac = vue.layer ?? CALayer()

        // anneau irisé qui tourne doucement ; chaque tâche a sa nuance (couleurs décalées)
        let r = CurseurOrso.rayon
        panneau = pan
        racine = rac
        anneau = CAGradientLayer()
        anneau.type = .conic
        let couleurs = IRISE.dropLast()
        let k = decalage % couleurs.count
        let tournees = Array(couleurs[k...] + couleurs[..<k])
        anneau.colors = tournees + [tournees[0]]
        anneau.startPoint = CGPoint(x: 0.5, y: 0.5)
        anneau.endPoint = CGPoint(x: 0.5, y: 0)
        anneau.frame = CGRect(x: c / 2 - r, y: c / 2 - r, width: 2 * r, height: 2 * r)
        let masque = CAShapeLayer()
        masque.path = CGPath(ellipseIn: CGRect(x: 2.5, y: 2.5, width: 2 * r - 5, height: 2 * r - 5), transform: nil)
        masque.fillColor = nil
        masque.strokeColor = CGColor(gray: 0, alpha: 1)
        masque.lineWidth = 4.5
        anneau.mask = masque
        let lueur = CALayer()
        lueur.frame = anneau.frame
        lueur.cornerRadius = r
        lueur.shadowColor = IRISE[2]
        lueur.shadowOpacity = 0.9
        lueur.shadowRadius = 8
        lueur.shadowOffset = .zero
        lueur.shadowPath = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: 2 * r, height: 2 * r), transform: nil)
        racine.addSublayer(lueur)
        racine.addSublayer(anneau)
        let tour = CABasicAnimation(keyPath: "transform.rotation.z")
        tour.fromValue = 0
        tour.toValue = -2 * Double.pi
        tour.duration = 3
        tour.repeatCount = .infinity
        anneau.add(tour, forKey: "tour")

        // point central : l'endroit exact de l'action
        let point = CAShapeLayer()
        point.path = CGPath(ellipseIn: CGRect(x: c / 2 - 3, y: c / 2 - 3, width: 6, height: 6), transform: nil)
        point.fillColor = CGColor(gray: 1, alpha: 1)
        point.shadowColor = CGColor(gray: 0, alpha: 1)
        point.shadowOpacity = 0.6
        point.shadowRadius = 2
        point.shadowOffset = .zero
        racine.addSublayer(point)

        // étiquette de la tâche (utile quand plusieurs curseurs travaillent)
        if !etiquette.isEmpty {
            let t = CATextLayer()
            let mot = String(etiquette.prefix(14))
            t.string = mot
            t.fontSize = 10
            t.font = NSFont.systemFont(ofSize: 10, weight: .semibold)
            t.foregroundColor = CGColor(gray: 1, alpha: 1)
            t.backgroundColor = CGColor(red: 0.08, green: 0.09, blue: 0.12, alpha: 0.85)
            t.cornerRadius = 6
            t.alignmentMode = .center
            t.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
            let l = min(c - 4, CGFloat(mot.count) * 6.5 + 12)
            t.frame = CGRect(x: (c - l) / 2, y: c / 2 - r - 20, width: l, height: 14)     // sous l'anneau
            racine.addSublayer(t)
        }
        panneau.alphaValue = 0
    }

    /// Point écran (origine en haut à gauche) → origine du panneau dans le repère Cocoa (origine en bas
    /// à gauche de l'écran principal).
    private func origine(_ p: CGPoint) -> CGPoint {
        let hautPrincipal = NSScreen.screens.first?.frame.maxY ?? 0
        return CGPoint(x: p.x - CurseurOrso.cote / 2, y: hautPrincipal - p.y - CurseurOrso.cote / 2)
    }

    private func montrer() {
        effacement?.cancel()
        if panneau.alphaValue < 1 {
            panneau.orderFrontRegardless()          // n'active pas Orso, ne prend pas le focus
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.15
                panneau.animator().alphaValue = 1
            }
        } else if !panneau.isVisible {
            panneau.orderFrontRegardless()
        }
    }

    /// Glisse jusqu'au point (points écran) ; revient quand il y est.
    public func aller(_ p: Point) async {
        let cible = CGPoint(x: p.x, y: p.y)
        let depart = position ?? {
            // première apparition : depuis le centre de l'écran principal
            let f = NSScreen.screens.first?.frame ?? .zero
            return CGPoint(x: f.midX, y: f.midY)
        }()
        if position == nil { panneau.setFrameOrigin(origine(depart)) }
        montrer()
        let distance = hypot(cible.x - depart.x, cible.y - depart.y)
        let duree = distance < 2 ? 0 : min(0.45, max(0.12, Double(distance) / 2500))
        position = cible
        if duree > 0 {
            let cadre = NSRect(origin: origine(cible), size: panneau.frame.size)
            let p = panneau
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = duree
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                MainActor.assumeIsolated { p.animator().setFrame(cadre, display: true) }
            }, completionHandler: nil)
            try? await Task.sleep(nanoseconds: UInt64(duree * 1_000_000_000))
        }
        panneau.setFrameOrigin(origine(cible))
        effacerPlusTard()
    }

    /// Onde au clic (deux ondes pour un double-clic).
    public func onde(fois: Int = 1) {
        montrer()
        let c = CurseurOrso.cote, r = CurseurOrso.rayon
        for i in 0..<max(1, min(fois, 3)) {
            let o = CAShapeLayer()
            o.frame = CGRect(x: 0, y: 0, width: c, height: c)
            o.path = CGPath(ellipseIn: CGRect(x: c / 2 - r, y: c / 2 - r, width: 2 * r, height: 2 * r), transform: nil)
            o.fillColor = nil
            o.strokeColor = IRISE[(i + 1) % IRISE.count]
            o.lineWidth = 3
            o.opacity = 0
            racine.addSublayer(o)
            let echelle = CABasicAnimation(keyPath: "transform.scale")
            echelle.fromValue = 0.7
            echelle.toValue = 2.6
            let fondu = CABasicAnimation(keyPath: "opacity")
            fondu.fromValue = 0.95
            fondu.toValue = 0
            let g = CAAnimationGroup()
            g.animations = [echelle, fondu]
            g.duration = 0.45
            g.beginTime = CACurrentMediaTime() + Double(i) * 0.12
            g.timingFunction = CAMediaTimingFunction(name: .easeOut)
            g.fillMode = .backwards
            o.add(g, forKey: "onde")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5 + Double(i) * 0.12) { o.removeFromSuperlayer() }
        }
        effacerPlusTard()
    }

    /// Le curseur s'efface quand la tâche ne fait plus rien.
    private func effacerPlusTard(_ secondes: Double = 8) {
        effacement?.cancel()
        effacement = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(secondes * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.cacher()
        }
    }

    public func cacher() {
        effacement?.cancel()
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.25
            panneau.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.panneau.alphaValue == 0 else { return }
                self.panneau.orderOut(nil)
                self.position = nil
            }
        })
    }

    func fermer() {
        effacement?.cancel()
        panneau.orderOut(nil)
        panneau.close()
    }
}

/// Les curseurs d'Orso, un par tâche.
@MainActor
public final class Curseurs {
    public static let partage = Curseurs()
    private var parTache: [String: CurseurOrso] = [:]
    private var compteur = 0

    /// Le curseur de cette tâche (créé à la demande). `etiquette` s'affiche à côté quand il y en a plusieurs.
    public func curseur(_ tache: String, etiquette: String = "") -> CurseurOrso {
        if let c = parTache[tache] { return c }
        let c = CurseurOrso(tache: tache, etiquette: etiquette, decalage: compteur)
        compteur += 1
        parTache[tache] = c
        return c
    }

    public func retirer(_ tache: String) {
        parTache.removeValue(forKey: tache)?.fermer()
    }

    public var actifs: [String] { Array(parTache.keys) }
}
#endif
