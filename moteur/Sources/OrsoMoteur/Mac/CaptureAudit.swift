#if os(macOS)
import AppKit
import CoreGraphics
import ImageIO

// Captures pour l'AUDIT VISUEL d'Orso : canal d'essai « !capture » (tout l'écran, fenêtres d'Orso comprises)
// et « !capture_orso » (seulement les fenêtres d'Orso, composées, avec leurs cadres), capture automatique
// quand l'utilisateur se plaint de l'affichage (~/.pilote-mac/audit/), et `Orso --rendu-ui`.
// Les fenêtres d'Orso ont `sharingType = .none` (exclues des captures données aux IA) : le temps d'une capture
// d'audit, elles passent en lecture seule, puis reviennent à leur réglage. Rien ne part de la machine.
// Les fenêtres d'Orso sont reconnues à leur identifiant « orso.… » (bulle, curseurs, liseré) : jamais la
// fenêtre de bienvenue (elle peut montrer le code d'appairage de l'iPhone).

@MainActor
public enum CaptureOrso {
    /// Rendus de secours (fenêtre que macOS refuse de capturer) : préfixe d'identifiant → image du contenu de la
    /// fenêtre à l'échelle donnée (la bulle s'y inscrit avec son rendu SwiftUI).
    static var rendeurs: [String: @MainActor (CGFloat) -> CGImage?] = [:]
    /// Demander à macOS de composer les fenêtres même sans l'autorisation d'enregistrer l'écran (machine de CI
    /// seulement : chez l'utilisateur, aucune pop-up d'autorisation ne doit apparaître pour un audit).
    static var essayerSansAutorisation = false

    /// macOS compose les fenêtres pour nous sans rien demander : Orso a déjà l'enregistrement de l'écran.
    static var serveurPermis: Bool { essayerSansAutorisation || CGPreflightScreenCaptureAccess() }

    /// Les fenêtres d'Orso affichées, de l'arrière vers l'avant (niveau croissant).
    static func fenetres() -> [NSWindow] {
        NSApp.windows.filter { w in
            (w.identifier?.rawValue.hasPrefix("orso.") ?? false) && w.isVisible && w.alphaValue > 0.01
        }.sorted { $0.level.rawValue < $1.level.rawValue }
    }

    /// Cadre d'une fenêtre en points écran, origine en haut à gauche de l'écran principal (repère des captures).
    static func cadreEcran(_ w: NSWindow) -> CGRect {
        let hautPrincipal = NSScreen.screens.first?.frame.maxY ?? w.frame.maxY
        return CGRect(x: w.frame.minX, y: hautPrincipal - w.frame.maxY, width: w.frame.width, height: w.frame.height)
    }

    static func nom(_ w: NSWindow) -> String {
        let id = w.identifier?.rawValue ?? "?"
        return id.hasPrefix("orso.") ? String(id.dropFirst(5)) : id
    }

    /// Image entièrement transparente (macOS a refusé de la composer) ?
    static func transparente(_ img: CGImage) -> Bool {
        let c = 24
        var octets = [UInt8](repeating: 0, count: c * c * 4)
        let vide: Bool = octets.withUnsafeMutableBytes { tampon in
            guard let ctx = CGContext(data: tampon.baseAddress, width: c, height: c, bitsPerComponent: 8, bytesPerRow: c * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: c, height: c))
            let p = tampon.bindMemory(to: UInt8.self)
            for i in stride(from: 3, to: c * c * 4, by: 4) where p[i] > 0 { return false }
            return true
        }
        return vide
    }

    /// Image d'une fenêtre : composée par macOS (zone = `zone`), sinon redessinée (zone = son cadre).
    /// Renvoie l'image, la zone qu'elle couvre (points écran) et la méthode.
    static func image(_ w: NSWindow, zone: CGRect, echelle: CGFloat, serveur: Bool) -> (CGImage, CGRect, String)? {
        if serveur, w.windowNumber > 0,
           let img = CaptureEcran.listeFenetres(zone, option: CaptureEcran.LISTE_FENETRE, fenetre: CGWindowID(w.windowNumber),
                                                image: CaptureEcran.IMAGE_MEILLEURE),
           img.width > 1, img.height > 1, !transparente(img) {
            return (img, zone, "serveur")
        }
        let cadre = cadreEcran(w)
        if let id = w.identifier?.rawValue, let r = rendeurs.first(where: { id.hasPrefix($0.key) })?.value, let img = r(echelle) {
            return (img, cadre, "vue")
        }
        if let calque = w.contentView?.layer {
            let l = Int(cadre.width * echelle), h = Int(cadre.height * echelle)
            if l > 0, h > 0, let ctx = CGContext(data: nil, width: l, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                                 space: CGColorSpaceCreateDeviceRGB(),
                                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                ctx.scaleBy(x: echelle, y: echelle)
                calque.render(in: ctx)
                if let img = ctx.makeImage() { return (img, cadre, "calques") }
            }
        }
        return nil
    }

    /// Les fenêtres d'Orso (ou `seulement`) composées sur un damier, avec leurs cadres. `png` vide : rien d'affiché.
    public static func fenetresOrso(marge: CGFloat = 24, sombre: Bool = false, seulement: [NSWindow]? = nil) async -> CaptureAudit {
        let liste = seulement ?? fenetres()
        guard !liste.isEmpty else {
            return CaptureAudit(png: Data(), largeur: 0, hauteur: 0, echelle: 1, cadres: [], zone: Rectangle(x: 0, y: 0, l: 0, h: 0))
        }
        let serveur = serveurPermis
        let avant = liste.map(\.sharingType)
        if serveur {
            for w in liste { w.sharingType = .readOnly }
            try? await Task.sleep(nanoseconds: 60_000_000)      // le serveur de fenêtres prend le nouveau réglage
        }
        let k = max(1, liste.map(\.backingScaleFactor).max() ?? 1)
        var zone = CGRect.null
        for w in liste { zone = zone.union(cadreEcran(w).insetBy(dx: -marge, dy: -marge)) }
        var morceaux: [(CGImage, CGRect)] = []
        var cadres: [CadreAudit] = []
        for w in liste {
            let c = cadreEcran(w)
            let obtenue = image(w, zone: c.insetBy(dx: -marge, dy: -marge), echelle: k, serveur: serveur)
            if let o = obtenue { morceaux.append((o.0, o.1)) }
            cadres.append(CadreAudit(nom: nom(w), x: Double(c.minX), y: Double(c.minY), l: Double(c.width), h: Double(c.height),
                                     niveau: w.level.rawValue, opacite: Double(w.alphaValue), methode: obtenue?.2 ?? "aucune"))
        }
        if serveur { for (w, s) in zip(liste, avant) { w.sharingType = s } }
        let reperes = liste.map { cadreEcran($0) }
        guard let img = composer(morceaux, zone: zone, echelle: k, sombre: sombre, reperes: reperes) else {
            return CaptureAudit(png: Data(), largeur: 0, hauteur: 0, echelle: Double(k), cadres: cadres,
                                zone: Rectangle(x: Double(zone.minX), y: Double(zone.minY), l: Double(zone.width), h: Double(zone.height)))
        }
        return CaptureAudit(png: png(img), largeur: img.width, hauteur: img.height, echelle: Double(k), cadres: cadres,
                            zone: Rectangle(x: Double(zone.minX), y: Double(zone.minY), l: Double(zone.width), h: Double(zone.height)))
    }

    /// Tout l'écran, fenêtres d'Orso COMPRISES (au-dessus de ce qu'elles couvrent), fenêtres privées noircies
    /// (mêmes règles que `voir`). nil : macOS refuse l'enregistrement de l'écran.
    public static func ecranEntier(mots: [String]) async -> CaptureAudit? {
        guard serveurPermis else { return nil }       // jamais de pop-up d'autorisation pour un audit
        let liste = fenetres()
        let avant = liste.map(\.sharingType)
        for w in liste { w.sharingType = .readOnly }
        try? await Task.sleep(nanoseconds: 80_000_000)
        let ecrans = CaptureEcran.ecrans()
        var zone = CGRect.null
        for (_, b) in ecrans { zone = zone.union(b) }
        var brute = CaptureEcran.listeFenetres(zone, option: CaptureEcran.LISTE_ECRAN, fenetre: kCGNullWindowID,
                                               image: CaptureEcran.IMAGE_MEILLEURE)
        if brute == nil {
            // repli (CGWindowListCreateImage refusé ou retiré) : écran principal par ScreenCaptureKit
            if #available(macOS 14.0, *) {
                if let r = try? await CaptureEcran.ecranAvecOrso() {
                    brute = r.0
                    zone = r.1
                }
            }
        }
        let cadres = liste.map { w -> CadreAudit in
            let c = cadreEcran(w)
            return CadreAudit(nom: nom(w), x: Double(c.minX), y: Double(c.minY), l: Double(c.width), h: Double(c.height),
                              niveau: w.level.rawValue, opacite: Double(w.alphaValue))
        }
        for (w, s) in zip(liste, avant) { w.sharingType = s }
        guard let img = brute, img.width > 1 else { return nil }
        let principal = ecrans.first?.1 ?? zone
        let r = Rectangle(x: Double(principal.minX), y: Double(principal.minY), l: Double(principal.width), h: Double(principal.height))
        let privees = zonesPrivees(fenetresMac(), nomActif: nomActifMac(), mots: mots, ecran: r).0
        guard let fin = CaptureEcran.preparer(img, zone: zone, sortie: (img.width, img.height), privees: privees) else { return nil }
        return CaptureAudit(png: png(fin), largeur: fin.width, hauteur: fin.height, echelle: Double(img.width) / Double(max(1, zone.width)),
                            cadres: cadres, zone: Rectangle(x: Double(zone.minX), y: Double(zone.minY), l: Double(zone.width), h: Double(zone.height)))
    }

    // MARK: dessin

    /// Damier (gris clair ou sombre) : les bords, les coins et les ombres d'une fenêtre transparente s'y voient.
    static func damier(_ ctx: CGContext, largeur l: Int, hauteur h: Int, carre: Int, sombre: Bool) {
        ctx.setFillColor(sombre ? CGColor(gray: 0.13, alpha: 1) : CGColor(gray: 0.95, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: l, height: h))
        ctx.setFillColor(sombre ? CGColor(gray: 0.21, alpha: 1) : CGColor(gray: 0.84, alpha: 1))
        let c = max(1, carre)
        var y = 0, ligne = 0
        while y < h {
            var x = (ligne % 2) * c
            while x < l {
                ctx.fill(CGRect(x: x, y: y, width: c, height: c))
                x += 2 * c
            }
            y += c
            ligne += 1
        }
    }

    /// Compose des images (chacune couvre une zone en points écran, origine en haut à gauche) sur un damier qui
    /// couvre `zone`, à `echelle` pixels par point ; `reperes` : cadres des fenêtres, marqués par des coins magenta
    /// tracés EN DEHORS du cadre (le contenu n'est jamais recouvert).
    static func composer(_ morceaux: [(CGImage, CGRect)], zone: CGRect, echelle k: CGFloat, sombre: Bool, reperes: [CGRect]) -> CGImage? {
        guard !zone.isNull, zone.width >= 1, zone.height >= 1 else { return nil }
        let l = Int((zone.width * k).rounded()), h = Int((zone.height * k).rounded())
        guard let ctx = CGContext(data: nil, width: l, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        damier(ctx, largeur: l, hauteur: h, carre: Int(8 * k), sombre: sombre)
        ctx.interpolationQuality = .high
        func versContexte(_ r: CGRect) -> CGRect {
            CGRect(x: (r.minX - zone.minX) * k, y: (zone.maxY - r.maxY) * k, width: r.width * k, height: r.height * k)
        }
        for (img, z) in morceaux { ctx.draw(img, in: versContexte(z)) }
        ctx.setStrokeColor(CGColor(red: 1, green: 0, blue: 0.8, alpha: 0.9))
        ctx.setLineWidth(max(1, k))
        for r in reperes {
            let c = versContexte(r).insetBy(dx: -2 * k, dy: -2 * k)
            let b = 10 * k
            for (x, y, dx, dy) in [(c.minX, c.minY, b, b), (c.maxX, c.minY, -b, b), (c.minX, c.maxY, b, -b), (c.maxX, c.maxY, -b, -b)] {
                ctx.move(to: CGPoint(x: x + dx, y: y))
                ctx.addLine(to: CGPoint(x: x, y: y))
                ctx.addLine(to: CGPoint(x: x, y: y + dy))
            }
            ctx.strokePath()
        }
        return ctx.makeImage()
    }

    static func png(_ img: CGImage) -> Data {
        let d = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(d as CFMutableData, "public.png" as CFString, 1, nil) else { return Data() }
        CGImageDestinationAddImage(dest, img, nil)
        return CGImageDestinationFinalize(dest) ? d as Data : Data()
    }
}
#endif
