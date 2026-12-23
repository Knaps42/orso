#if os(macOS)
import AppKit
import CoreGraphics
import CoreText
import ImageIO
import ScreenCaptureKit

// Captures d'écran pour l'IA (port de Machine.capturer / pixels / capturer_ia / stabiliser, jpeg,
// bloc_image, numeroter, bandeau).
// - macOS 14 et plus : ScreenCaptureKit (SCScreenshotManager), en excluant les fenêtres d'Orso
//   (curseurs, bulle) : depuis macOS 15, `sharingType = .none` ne suffit plus à les cacher à SCK.
// - macOS 13 : CGWindowListCreateImage, chargé dynamiquement (marqué obsolète dans le SDK macOS 15) ;
//   les fenêtres d'Orso y sont exclues par `sharingType = .none`.
// Les fenêtres privées sont noircies AVANT que l'image ne quitte cette fonction.

enum CaptureEcran {
    /// Écrans actifs (le principal d'abord), en points, origine en haut à gauche.
    static func ecrans() -> [(CGDirectDisplayID, CGRect)] {
        var n: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &n) == .success, n > 0 else { return [(CGMainDisplayID(), CGDisplayBounds(CGMainDisplayID()))] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(n))
        guard CGGetActiveDisplayList(n, &ids, &n) == .success else { return [(CGMainDisplayID(), CGDisplayBounds(CGMainDisplayID()))] }
        let principal = CGMainDisplayID()
        let liste = Array(ids.prefix(Int(n)))
        return (liste.filter { $0 == principal } + liste.filter { $0 != principal }).map { ($0, CGDisplayBounds($0)) }
    }

    /// Pixels par point de cet écran (2 sur un écran Retina).
    static func densite(_ id: CGDirectDisplayID) -> CGFloat {
        guard let mode = CGDisplayCopyDisplayMode(id), mode.width > 0 else { return 1 }
        return CGFloat(mode.pixelWidth) / CGFloat(mode.width)
    }

    /// Image brute de la zone (points écran), en pixels réels.
    static func brute(_ zone: CGRect, ecran: CGDirectDisplayID) async throws -> CGImage {
        if #available(macOS 14.0, *) {
            return try await parScreenCaptureKit(zone, ecran: ecran)
        }
        guard let img = parListeFenetres(zone) else {
            throw ErreurMac.autorisation("capture impossible : macOS refuse peut-être l'enregistrement de l'écran à Orso")
        }
        return img
    }

    @available(macOS 14.0, *)
    static func parScreenCaptureKit(_ zone: CGRect, ecran: CGDirectDisplayID) async throws -> CGImage {
        let contenu = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let d = contenu.displays.first(where: { $0.displayID == ecran }) ?? contenu.displays.first else {
            throw ErreurMac.refus("aucun écran à capturer")
        }
        let moi = contenu.applications.filter { $0.processID == getpid() }
        let filtre = SCContentFilter(display: d, excludingApplications: moi, exceptingWindows: [])
        let conf = SCStreamConfiguration()
        let bornes = CGDisplayBounds(d.displayID)
        let locale = zone.offsetBy(dx: -bornes.minX, dy: -bornes.minY).intersection(CGRect(origin: .zero, size: bornes.size))
        guard !locale.isNull, locale.width >= 1, locale.height >= 1 else { throw ErreurMac.refus("zone hors de l'écran") }
        let k = densite(d.displayID)
        conf.sourceRect = locale
        conf.width = max(1, Int((locale.width * k).rounded()))
        conf.height = max(1, Int((locale.height * k).rounded()))
        conf.showsCursor = false
        return try await SCScreenshotManager.captureImage(contentFilter: filtre, configuration: conf)
    }

    /// Écran principal ENTIER, fenêtres d'Orso comprises (audit visuel « !capture », repli de CGWindowListCreateImage).
    @available(macOS 14.0, *)
    static func ecranAvecOrso() async throws -> (CGImage, CGRect) {
        let contenu = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let d = contenu.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? contenu.displays.first else {
            throw ErreurMac.refus("aucun écran à capturer")
        }
        let filtre = SCContentFilter(display: d, excludingWindows: [])
        let conf = SCStreamConfiguration()
        let bornes = CGDisplayBounds(d.displayID)
        let k = densite(d.displayID)
        conf.width = max(1, Int((bornes.width * k).rounded()))
        conf.height = max(1, Int((bornes.height * k).rounded()))
        conf.showsCursor = false
        return (try await SCScreenshotManager.captureImage(contentFilter: filtre, configuration: conf), bornes)
    }

    private typealias FonctionCapture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    private static let capturerListe: FonctionCapture? = {
        guard let h = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW),
              let f = dlsym(h, "CGWindowListCreateImage") else { return nil }
        return unsafeBitCast(f, to: FonctionCapture.self)
    }()

    /// macOS 13 : CGWindowListCreateImage(zone, kCGWindowListOptionOnScreenOnly, kCGNullWindowID, kCGWindowImageDefault).
    static func parListeFenetres(_ zone: CGRect) -> CGImage? {
        capturerListe?(zone, CGWindowListOption.optionOnScreenOnly.rawValue, kCGNullWindowID, 0)?.takeRetainedValue()
    }

    /// Valeurs de CGWindowListOption / CGWindowImageOption (CGWindow.h), en clair : les types d'image sont
    /// marqués obsolètes dans le SDK macOS 15.
    static let LISTE_ECRAN: UInt32 = 1 << 0            // kCGWindowListOptionOnScreenOnly
    static let LISTE_FENETRE: UInt32 = 1 << 3          // kCGWindowListOptionIncludingWindow
    static let IMAGE_MEILLEURE: UInt32 = 1 << 3        // kCGWindowImageBestResolution

    /// CGWindowListCreateImage brut (audit visuel) : `zone` en points écran (origine en haut à gauche).
    /// Une seule fenêtre : `option` = LISTE_FENETRE et son numéro ; tout l'écran : LISTE_ECRAN et kCGNullWindowID.
    static func listeFenetres(_ zone: CGRect, option: UInt32, fenetre: CGWindowID, image: UInt32) -> CGImage? {
        capturerListe?(zone, option, fenetre, image)?.takeRetainedValue()
    }

    // MARK: dessin

    static func contexte(_ l: Int, _ h: Int) -> CGContext? {
        CGContext(data: nil, width: l, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    }

    /// Redimensionne l'image et noircit les zones privées (rectangles en points écran ; `zone` = ce que couvre l'image).
    static func preparer(_ img: CGImage, zone: CGRect, sortie: (Int, Int), privees: [Rectangle]) -> CGImage? {
        let (l, h) = sortie
        guard let ctx = contexte(l, h) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: l, height: h))
        let f = CGFloat(l) / zone.width             // pixels de sortie par point
        for z in privees {
            let r = CGRect(x: (z.x - zone.minX) * f, y: CGFloat(h) - (z.y - zone.minY + z.h) * f, width: z.l * f, height: z.h * f)
            guard r.intersects(CGRect(x: 0, y: 0, width: l, height: h)) else { continue }
            ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
            ctx.fill(r)
            texte(ctx, "privé", at: CGPoint(x: r.minX + 12, y: r.maxY - 12 - max(12, 14 * f)), taille: max(12, 14 * f),
                  couleur: CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        }
        return ctx.makeImage()
    }

    /// Texte (CoreText) ; `at` = coin bas-gauche de la ligne, repère CoreGraphics (origine en bas).
    static func texte(_ ctx: CGContext, _ t: String, at p: CGPoint, taille: CGFloat, couleur: CGColor, gras: Bool = false) {
        let police = CTFontCreateUIFontForLanguage(gras ? .emphasizedSystem : .system, taille, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, taille, nil)
        let attrs: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): police,
                                                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): couleur]
        let ligne = CTLineCreateWithAttributedString(NSAttributedString(string: t, attributes: attrs))
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.textPosition = p
        CTLineDraw(ligne, ctx)
        ctx.restoreGState()
    }

    static func jpeg(_ img: CGImage, qualite: Double = 0.8) -> Data {
        let d = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(d as CFMutableData, "public.jpeg" as CFString, 1, nil) else { return Data() }
        CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: qualite] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? d as Data : Data()
    }

    static func image(_ jpeg: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(jpeg as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    /// Vignette 160×100 en niveaux de gris, pour savoir si l'écran bouge encore.
    static func vignette(_ img: CGImage) -> [UInt8] {
        var octets = [UInt8](repeating: 0, count: 160 * 100)
        octets.withUnsafeMutableBytes { tampon in
            guard let ctx = CGContext(data: tampon.baseAddress, width: 160, height: 100, bitsPerComponent: 8, bytesPerRow: 160,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            ctx.interpolationQuality = .low
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: 160, height: 100))
        }
        return octets
    }

    /// Dessine les numéros cliquables sur la capture (retour Siri). Positions des éléments en points écran.
    static func numeroter(_ c: Capture, _ elements: [ElementNumerote]) -> Capture {
        guard let img = image(c.jpeg), let ctx = contexte(img.width, img.height) else { return c }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        let jaune = CGColor(red: 1, green: 0.847, blue: 0.302, alpha: 1), sombre = CGColor(red: 0.082, green: 0.094, blue: 0.11, alpha: 1)
        for e in elements.prefix(150) {
            guard let p = c.versImage(Point(x: e.cx, y: e.cy)) else { continue }
            let t = String(e.n), demi = CGFloat(5 + 5 * t.count)
            let y = CGFloat(img.height) - CGFloat(p.y)
            let r = CGRect(x: CGFloat(p.x) - demi, y: y - 10, width: 2 * demi, height: 20)
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: 6, cornerHeight: 6, transform: nil))
            ctx.setFillColor(jaune); ctx.setStrokeColor(sombre); ctx.setLineWidth(1)
            ctx.drawPath(using: .fillStroke)
            texte(ctx, t, at: CGPoint(x: r.minX + 5, y: y - 5), taille: 13, couleur: sombre, gras: true)
        }
        guard let fin = ctx.makeImage() else { return c }
        var sortie = c
        sortie.jpeg = jpeg(fin)
        return sortie
    }

    /// Ajoute le compte rendu au-dessus de la capture renvoyée à Siri (56 pixels de bandeau).
    static func bandeau(_ c: Capture, _ message: String) -> Capture {
        guard let img = image(c.jpeg), let ctx = contexte(img.width, img.height + 56) else { return c }
        ctx.setFillColor(CGColor(red: 0.082, green: 0.094, blue: 0.11, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: img.width, height: img.height + 56))
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        texte(ctx, String(message.prefix(105)), at: CGPoint(x: 16, y: CGFloat(img.height) + 20), taille: 22,
              couleur: CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        guard let fin = ctx.makeImage() else { return c }
        var sortie = c
        sortie.jpeg = jpeg(fin)
        sortie.hauteur = img.height + 56
        sortie.origine.y -= 56 * c.echelle          // le bandeau est au-dessus de l'écran
        return sortie
    }
}

extension Capture {
    /// Bloc image pour les IA.
    public var bloc: Bloc { .image(jpeg: jpeg) }
}
#endif
