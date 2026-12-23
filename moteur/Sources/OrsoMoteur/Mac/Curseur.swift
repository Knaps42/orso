#if os(macOS)
import AppKit
import QuartzCore

// Le curseur d'Orso : un anneau irisé (comme le logo) qui glisse jusqu'au point d'action et fait une
// onde au clic. Il est dessiné dans un petit panneau transparent au-dessus de tout, qui ignore la
// souris, ne devient jamais clé, n'active jamais Orso et ne ramène aucune fenêtre devant : la fenêtre
// que l'utilisateur regarde (même en plein écran) reste la sienne. Un curseur par tâche ; plusieurs
// peuvent être visibles en même temps. Absent des captures d'Orso (exclu de ScreenCaptureKit, et
// `sharingType = .none` pour l'ancienne capture).
//
// L'étiquette (nom de la tâche) est À DROITE de l'anneau, à mi-hauteur, et ne passe à gauche qu'au bord
// droit de l'écran (`PlacementEtiquette`, avec hystérésis) : elle ne saute plus d'un côté à l'autre.
// L'anneau est une image dessinée une fois (pas un masque) : la capture d'audit sait le redessiner.

private final class PanneauCurseur: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Couleurs irisées du logo (rouge, vert, bleu), de l'orange au cyan.
private let IRISE: [(Double, Double, Double)] = [
    (1, 0.58, 0.2), (1, 0.3, 0.6), (0.62, 0.35, 1), (0.25, 0.5, 1), (0.2, 0.85, 1),
]

private func couleur(_ c: (Double, Double, Double), _ a: Double = 1) -> CGColor {
    CGColor(red: CGFloat(c.0), green: CGFloat(c.1), blue: CGFloat(c.2), alpha: CGFloat(a))
}

@MainActor
public final class CurseurOrso {
    public let tache: String
    /// Panneau : l'anneau au centre, la place de l'étiquette des deux côtés, l'onde qui déborde de l'anneau.
    static let largeur: CGFloat = 270
    static let hauteur: CGFloat = 110
    static let rayon: CGFloat = 15
    private let panneau: PanneauCurseur
    private let racine: CALayer
    private let anneau: CALayer
    private let etiquette: CALayer?
    private let largeurEtiquette: CGFloat
    private var placement = PlacementEtiquette()
    private var position: CGPoint?          // point visé, en points écran (origine en haut à gauche)
    /// Où il était avant de s'effacer : il en repart s'il revient dans la minute (au lieu de traverser l'écran).
    private var derniereVue: CGPoint?
    private var derniereVueLe = Date.distantPast
    private var effacement: Task<Void, Never>?

    init(tache: String, etiquette texteEtiquette: String, decalage: Int) {
        self.tache = tache
        let L = CurseurOrso.largeur, H = CurseurOrso.hauteur
        let pan = PanneauCurseur(contentRect: NSRect(x: 0, y: 0, width: L, height: H),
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
        pan.identifier = NSUserInterfaceItemIdentifier("orso.curseur." + tache)
        let vue = NSView(frame: NSRect(x: 0, y: 0, width: L, height: H))
        vue.wantsLayer = true
        pan.contentView = vue
        let rac = vue.layer ?? CALayer()
        rac.backgroundColor = nil           // aucun fond : seul l'anneau et l'étiquette se voient
        let echelle = NSScreen.main?.backingScaleFactor ?? 2

        // anneau irisé qui tourne doucement ; chaque tâche a sa nuance (couleurs décalées)
        let r = CurseurOrso.rayon
        let centre = CGPoint(x: L / 2, y: H / 2)
        let k = decalage % IRISE.count
        let tournees = Array(IRISE[k...] + IRISE[..<k])
        let lueur = CALayer()
        lueur.frame = CGRect(x: centre.x - r, y: centre.y - r, width: 2 * r, height: 2 * r)
        lueur.shadowColor = couleur(IRISE[2])
        lueur.shadowOpacity = 0.9
        lueur.shadowRadius = 8
        lueur.shadowOffset = .zero
        lueur.shadowPath = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: 2 * r, height: 2 * r), transform: nil)
        rac.addSublayer(lueur)
        let an = CALayer()
        an.frame = lueur.frame
        an.contents = CurseurOrso.imageAnneau(tournees, rayon: r, epaisseur: 4.5, echelle: max(2, echelle))
        an.contentsGravity = .resizeAspect
        rac.addSublayer(an)
        let tour = CABasicAnimation(keyPath: "transform.rotation.z")
        tour.fromValue = 0
        tour.toValue = -2 * Double.pi
        tour.duration = 3
        tour.repeatCount = .infinity
        an.add(tour, forKey: "tour")

        // point central : l'endroit exact de l'action
        let point = CAShapeLayer()
        point.path = CGPath(ellipseIn: CGRect(x: centre.x - 3, y: centre.y - 3, width: 6, height: 6), transform: nil)
        point.fillColor = CGColor(gray: 1, alpha: 1)
        point.shadowColor = CGColor(gray: 0, alpha: 1)
        point.shadowOpacity = 0.6
        point.shadowRadius = 2
        point.shadowOffset = .zero
        rac.addSublayer(point)

        // étiquette de la tâche (utile quand plusieurs curseurs travaillent), à mi-hauteur de l'anneau
        var fond: CALayer?
        var lEtiquette: CGFloat = 0
        if !texteEtiquette.isEmpty {
            let mot = String(texteEtiquette.prefix(14))
            let police = NSFont.systemFont(ofSize: 10, weight: .semibold)
            let texte = (mot as NSString).size(withAttributes: [.font: police])
            lEtiquette = min(110, ceil(texte.width) + 14)
            let f = CALayer()
            f.backgroundColor = CGColor(red: 0.08, green: 0.09, blue: 0.12, alpha: 0.88)
            f.cornerRadius = 8
            f.borderColor = CGColor(gray: 1, alpha: 0.14)
            f.borderWidth = 0.5
            let t = CATextLayer()
            t.string = mot
            t.font = police
            t.fontSize = 10
            t.foregroundColor = CGColor(gray: 1, alpha: 1)
            t.alignmentMode = .center
            t.truncationMode = .end
            t.contentsScale = echelle
            t.frame = CGRect(x: 4, y: 2, width: lEtiquette - 8, height: 13)
            f.addSublayer(t)
            rac.addSublayer(f)
            fond = f
        }
        panneau = pan
        racine = rac
        anneau = an
        etiquette = fond
        largeurEtiquette = lEtiquette
        poserEtiquette(.droite)
        panneau.alphaValue = 0
    }

    /// L'anneau irisé, dessiné une fois en arcs de couleurs fondues (96 segments : aucune couture visible).
    static func imageAnneau(_ couleurs: [(Double, Double, Double)], rayon: CGFloat, epaisseur: CGFloat, echelle: CGFloat) -> CGImage? {
        let cote = Int((2 * rayon * echelle).rounded(.up))
        guard cote > 0, !couleurs.isEmpty,
              let ctx = CGContext(data: nil, width: cote, height: cote, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.scaleBy(x: echelle, y: echelle)
        ctx.setLineWidth(epaisseur)
        ctx.setLineCap(.butt)
        let centre = CGPoint(x: rayon, y: rayon)
        let r = rayon - epaisseur / 2 - 0.5
        let n = 96
        for i in 0..<n {
            let t = Double(i) / Double(n) * Double(couleurs.count)
            let a = couleurs[Int(t) % couleurs.count], b = couleurs[(Int(t) + 1) % couleurs.count]
            let f = t - t.rounded(.down)
            ctx.setStrokeColor(couleur((a.0 + (b.0 - a.0) * f, a.1 + (b.1 - a.1) * f, a.2 + (b.2 - a.2) * f)))
            let debut = CGFloat(i) / CGFloat(n) * 2 * .pi
            let fin = CGFloat(i + 1) / CGFloat(n) * 2 * .pi
            ctx.addArc(center: centre, radius: r, startAngle: debut - 0.004, endAngle: fin + 0.004, clockwise: false)
            ctx.strokePath()
        }
        return ctx.makeImage()
    }

    /// Place l'étiquette du côté voulu (sans animation : elle ne glisse pas d'un côté à l'autre).
    private func poserEtiquette(_ cote: CoteEtiquette) {
        guard let f = etiquette else { return }
        let L = CurseurOrso.largeur, H = CurseurOrso.hauteur
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        f.frame = CGRect(x: L / 2 + CGFloat(PlacementEtiquette.decalage(cote, largeur: Double(largeurEtiquette))),
                         y: H / 2 - 8, width: largeurEtiquette, height: 16)
        CATransaction.commit()
    }

    /// Côté de l'étiquette pour ce point (écran qui le contient) : change seulement au bord de l'écran.
    private func placerEtiquette(pour p: CGPoint) {
        guard etiquette != nil else { return }
        let ecrans = CaptureEcran.ecrans().map { $0.1 }
        let bornes = ecrans.first(where: { $0.contains(p) }) ?? ecrans.first ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let avant = placement.cote
        let cote = placement.placer(x: Double(p.x), largeur: Double(largeurEtiquette), minX: Double(bornes.minX), maxX: Double(bornes.maxX))
        if cote != avant { poserEtiquette(cote) }
    }

    /// Point écran (origine en haut à gauche) → origine du panneau dans le repère Cocoa (origine en bas
    /// à gauche de l'écran principal).
    private func origine(_ p: CGPoint) -> CGPoint {
        let hautPrincipal = NSScreen.screens.first?.frame.maxY ?? 0
        return CGPoint(x: p.x - CurseurOrso.largeur / 2, y: hautPrincipal - p.y - CurseurOrso.hauteur / 2)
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

    /// Glisse jusqu'au point (points écran) ; revient quand il y est. À sa première apparition il apparaît
    /// directement au point visé (avant : il partait du centre de l'écran et traversait vers la gauche puis la
    /// droite à chaque nouvelle action, « bizarre ») ; revenu dans la minute, il repart d'où il s'était effacé.
    public func aller(_ p: Point) async {
        let cible = CGPoint(x: p.x, y: p.y)
        let depart: CGPoint
        if let actuelle = position {
            depart = actuelle
        } else if let avant = derniereVue, Date().timeIntervalSince(derniereVueLe) < 60 {
            depart = avant
        } else {
            depart = cible
        }
        if position == nil { panneau.setFrameOrigin(origine(depart)) }
        placerEtiquette(pour: cible)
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
        let L = CurseurOrso.largeur, H = CurseurOrso.hauteur, r = CurseurOrso.rayon
        for i in 0..<max(1, min(fois, 3)) {
            let o = CAShapeLayer()
            o.frame = CGRect(x: 0, y: 0, width: L, height: H)
            o.path = CGPath(ellipseIn: CGRect(x: L / 2 - r, y: H / 2 - r, width: 2 * r, height: 2 * r), transform: nil)
            o.fillColor = nil
            o.strokeColor = couleur(IRISE[(i + 1) % IRISE.count])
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
                if let p = self.position { self.derniereVue = p; self.derniereVueLe = Date() }
                self.position = nil
            }
        })
    }

    func fermer() {
        effacement?.cancel()
        panneau.orderOut(nil)
        panneau.close()
    }

    // MARK: audit visuel (Orso --rendu-ui, captures d'audit)

    /// Le panneau du curseur.
    var fenetre: NSWindow { panneau }
    /// Côté actuel de l'étiquette.
    var coteEtiquette: CoteEtiquette { placement.cote }
    /// Largeur de l'étiquette (0 : pas d'étiquette).
    var largeurDeLEtiquette: CGFloat { largeurEtiquette }

    /// Pose le curseur tout de suite à ce point (points écran), sans glisser ni s'effacer seul.
    func poser(_ p: CGPoint) {
        effacement?.cancel()
        placerEtiquette(pour: p)
        position = p
        panneau.setFrameOrigin(origine(p))
        panneau.alphaValue = 1
        panneau.orderFrontRegardless()
    }

    /// Le curseur redessiné hors écran (Core Animation), à `echelle` pixels par point, fond transparent.
    func imageCalques(echelle: CGFloat) -> CGImage? {
        let L = CurseurOrso.largeur, H = CurseurOrso.hauteur
        guard let ctx = CGContext(data: nil, width: Int(L * echelle), height: Int(H * echelle), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.scaleBy(x: echelle, y: echelle)
        racine.render(in: ctx)
        return ctx.makeImage()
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

    /// Le curseur de cette tâche s'il existe (audit visuel).
    func existant(_ tache: String) -> CurseurOrso? { parTache[tache] }
}
#endif
