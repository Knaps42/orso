#if os(macOS)
import AppKit
import CoreMedia
import CoreVideo
import ScreenCaptureKit
import VideoToolbox

// Image de l'écran du Mac pour l'iPhone (port de `filmer` de pilote_mac.py et de video.py).
// - `SourceEcranMac` : capture continue ScreenCaptureKit (SCStream, n'envoie une image que quand l'écran
//   change ; fenêtres d'Orso exclues), avec repli sur des captures répétées (rythme de `filmer`).
//   Les fenêtres privées sont noircies dans l'image AVANT qu'elle ne soit publiée, donc avant tout encodage.
// - `FilmeurMac` (un par téléphone) : morceau demandé, redimensionné, puis H.264 sans retard
//   (VideoToolbox, Annex B, en-têtes devant chaque image entière) ou JPEG (ImageIO, toujours disponible).

/// Une image de l'écran : pixels BGRA (CVPixelBuffer), déjà masquée.
public final class ImageMac: ImageEcran, @unchecked Sendable {
    public let tampon: CVPixelBuffer
    /// Ce que montre l'image, en points écran (origine en haut à gauche).
    public let bornes: CGRect
    public var largeur: Int { CVPixelBufferGetWidth(tampon) }
    public var hauteur: Int { CVPixelBufferGetHeight(tampon) }
    init(_ t: CVPixelBuffer, bornes: CGRect) { tampon = t; self.bornes = bornes }
}

enum Pixels {
    static let attributs: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                                             kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any]() as CFDictionary,
                                             kCVPixelBufferCGImageCompatibilityKey: true,
                                             kCVPixelBufferCGBitmapContextCompatibilityKey: true]

    static func nouveau(_ l: Int, _ h: Int) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, l, h, kCVPixelFormatType_32BGRA, attributs as CFDictionary, &pb)
        return pb
    }

    /// Dessine (en redimensionnant) une image dans un tampon BGRA.
    static func dessiner(_ img: CGImage, dans pb: CVPixelBuffer, qualite: CGInterpolationQuality = .medium) -> Bool {
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let base = CVPixelBufferGetBaseAddress(pb),
              let ctx = CGContext(data: base, width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb), bitsPerComponent: 8,
                                  bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return false }
        ctx.interpolationQuality = qualite
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb)))
        return true
    }

    static func image(_ pb: CVPixelBuffer) -> CGImage? {
        var img: CGImage?
        VTCreateCGImageFromCVPixelBuffer(pb, options: nil, imageOut: &img)
        return img
    }

    /// Noircit les zones privées (points écran) d'un tampon qui montre `bornes`.
    static func masquer(_ pb: CVPixelBuffer, bornes: CGRect, zones: [Rectangle]) {
        guard !zones.isEmpty else { return }
        let l = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        let px = zonesEnPixels(zones, ecran: Rectangle(x: bornes.minX, y: bornes.minY, l: bornes.width, h: bornes.height),
                               largeur: l, hauteur: h)
        guard !px.isEmpty else { return }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return }
        noircir(base, octetsParLigne: CVPixelBufferGetBytesPerRow(pb), largeur: l, hauteur: h, zones: px)
    }
}

/// Les fenêtres privées à noircir, lues à chaque image (liste des fenêtres : rapide) ; l'appli au
/// clavier, plus lente à lire, est gardée une demi-seconde.
final class GardePrivee: @unchecked Sendable {
    private let dossier: URL
    private var nomActif = "", nomLe = 0.0, mots: [String] = [], motsLe = 0.0
    private var precedentes: [Rectangle] = []
    init(dossier: URL) { self.dossier = dossier }

    func zones(ecran: CGRect) -> [Rectangle] {
        let t = ProcessInfo.processInfo.systemUptime
        if t - motsLe > 5 { mots = motsPrives(dossier: dossier); motsLe = t }
        if t - nomLe > 0.5 { nomActif = nomActifMac(); nomLe = t }
        let r = Rectangle(x: ecran.minX, y: ecran.minY, l: ecran.width, h: ecran.height)
        let maintenant = zonesPrivees(fenetresMac(), nomActif: nomActif, mots: mots, ecran: r).0
        defer { precedentes = maintenant }
        return maintenant + precedentes         // une fenêtre a pu bouger pendant la capture
    }
}

/// Capture continue de l'écran montré (EcranMontre), une seule pour tous les téléphones.
public final class SourceEcranMac: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let verrou = NSLock()
    private let fileImages = DispatchQueue(label: "app.orso.ecran", qos: .userInteractive)
    private let garde: GardePrivee
    private var version = 0
    private var derniere: ImageMac?
    private var flux: SCStream?
    private var fluxEcran: CGDirectDisplayID = 0
    private var bornes = CGRect.zero
    private var repli: Task<Void, Never>?
    private var veille: Task<Void, Never>?
    private var enMarche = false
    private var eveil = 0.0
    /// Erreur à montrer à l'utilisateur (une fois par panne).
    public var surErreur: (@Sendable (String) -> Void)?

    public init(dossier: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".pilote-mac")) {
        garde = GardePrivee(dossier: dossier)
    }

    public func imageCourante() -> (version: Int, image: (any ImageEcran)?) {
        verrou.lock(); defer { verrou.unlock() }
        return (version, derniere)
    }

    /// Le téléphone vient d'agir : capturer vite pendant deux secondes (mode de repli).
    public func reveiller() { verrou.lock(); eveil = ProcessInfo.processInfo.systemUptime; verrou.unlock() }

    private func publier(_ pb: CVPixelBuffer, bornes b: CGRect) {
        Pixels.masquer(pb, bornes: b, zones: garde.zones(ecran: b))      // AVANT publication et encodage
        verrou.lock()
        derniere = ImageMac(pb, bornes: b)
        version += 1
        verrou.unlock()
    }

    /// Démarre (si un téléphone regarde). Suit le changement d'écran montré.
    public func demarrer() {
        verrou.lock()
        guard !enMarche else { verrou.unlock(); return }
        enMarche = true
        verrou.unlock()
        Task { await self.lancerFlux() }
        veille = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let s = self else { return }
                let id = EcranMontre.partage.choisi().0
                if s.flux != nil && id != s.fluxEcran { await s.arreterFlux(); await s.lancerFlux() }
            }
        }
    }

    public func arreter() {
        verrou.lock(); enMarche = false; verrou.unlock()
        veille?.cancel(); veille = nil
        repli?.cancel(); repli = nil
        Task { await self.arreterFlux() }
    }

    private func lancerFlux() async {
        let (id, b) = EcranMontre.partage.choisi()
        do {
            let contenu = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let d = contenu.displays.first(where: { $0.displayID == id }) ?? contenu.displays.first else {
                throw ErreurMac.refus("aucun écran")
            }
            let moi = contenu.applications.filter { $0.processID == getpid() }
            let filtre = SCContentFilter(display: d, excludingApplications: moi, exceptingWindows: [])
            let conf = SCStreamConfiguration()
            let k = CaptureEcran.densite(d.displayID)
            conf.width = max(2, Int(b.width * k)) / 2 * 2
            conf.height = max(2, Int(b.height * k)) / 2 * 2
            conf.pixelFormat = kCVPixelFormatType_32BGRA
            conf.minimumFrameInterval = CMTime(value: 1, timescale: 30)
            conf.queueDepth = 5             // une image gardée par la source, d'autres chez les filmeurs
            conf.showsCursor = false        // le pointeur est envoyé à part au téléphone
            let s = SCStream(filter: filtre, configuration: conf, delegate: self)
            try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: fileImages)
            try await s.startCapture()
            verrou.lock(); flux = s; fluxEcran = d.displayID; bornes = CGDisplayBounds(d.displayID); verrou.unlock()
        } catch {
            demarrerRepli(raison: error.localizedDescription)
        }
    }

    private func arreterFlux() async {
        verrou.lock(); let s = flux; flux = nil; verrou.unlock()
        try? await s?.stopCapture()
    }

    // SCStreamOutput : une image complète = l'écran a changé
    public func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, CMSampleBufferIsValid(sb), let pb = CMSampleBufferGetImageBuffer(sb),
              let pieces = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let brut = pieces.first?[.status] as? Int, SCFrameStatus(rawValue: brut) == .complete else { return }
        verrou.lock(); let b = bornes; verrou.unlock()
        publier(pb, bornes: b)
    }

    // SCStreamDelegate : flux coupé (autorisation retirée, écran débranché…) → captures répétées
    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        verrou.lock(); flux = nil; let actif = enMarche; verrou.unlock()
        if actif { demarrerRepli(raison: error.localizedDescription) }
    }

    /// Repli : captures répétées, rapides quand ça bouge, lentes sinon (rythme de `filmer`).
    private func demarrerRepli(raison: String) {
        verrou.lock()
        guard enMarche, repli == nil else { verrou.unlock(); return }
        verrou.unlock()
        surErreur?("Capture vidéo indisponible (\(raison)) : images une par une.")
        repli = Task { [weak self] in
            var changements: [Double] = [], avant: [UInt8]?, rate = false
            while !Task.isCancelled {
                guard let s = self else { return }
                let debut = ProcessInfo.processInfo.systemUptime
                let (id, b) = EcranMontre.partage.choisi()
                do {
                    let img = try await CaptureEcran.brute(b, ecran: id)
                    let mini = CaptureEcran.vignette(img)
                    if avant == nil || pointsChanges(avant!, mini, seuil: 0) > 0, let pb = Pixels.nouveau(img.width, img.height),
                       Pixels.dessiner(img, dans: pb, qualite: .none) {
                        avant = mini
                        s.publier(pb, bornes: b)
                        changements = Array((changements + [ProcessInfo.processInfo.systemUptime]).suffix(3))
                    }
                    rate = false
                } catch {
                    if !rate { s.surErreur?("Capture d'écran impossible : \(error.localizedDescription)") }
                    rate = true
                }
                s.verrou.lock(); let e = s.eveil; s.verrou.unlock()
                let t = ProcessInfo.processInfo.systemUptime
                let pause = pauseCapture(changements: changements, eveil: e, maintenant: t, duree: t - debut)
                try? await Task.sleep(nanoseconds: UInt64(pause * 1e9))
            }
        }
    }
}

/// Encode les images pour UN téléphone (H.264 sans retard, ou JPEG).
public final class FilmeurMac: Filmeur, @unchecked Sendable {
    private let file = DispatchQueue(label: "app.orso.filmeur", qos: .userInteractive)
    private var session: VTCompressionSession?
    private var reglage: (Int, Int, Int)?
    private var premiere = true
    private var reserve: CVPixelBufferPool?
    private var reserveTaille = (0, 0)
    /// H.264 refusé par cette machine : JPEG seulement.
    private var sansH264 = false

    public init() {}
    deinit { if let s = session { VTCompressionSessionInvalidate(s) } }

    public func fabriquer(_ image: any ImageEcran, _ c: CommandeImage) async throws -> (GenreImage, Data) {
        guard let im = image as? ImageMac else { return (.jpeg, Data()) }
        return await withCheckedContinuation { (k: CheckedContinuation<(GenreImage, Data), Never>) in
            file.async { k.resume(returning: self.fabriquerSync(im, c)) }
        }
    }

    public func oublierEncodeur() async {
        await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in
            file.async { self.fermer(); k.resume() }
        }
    }

    private func fermer() {
        if let s = session { VTCompressionSessionInvalidate(s) }
        session = nil
        reglage = nil
    }

    private func fabriquerSync(_ im: ImageMac, _ c: CommandeImage) -> (GenreImage, Data) {
        guard let morceau = reduire(im, c) else { return (.jpeg, Data()) }
        if c.h264 && !sansH264, let r = h264(morceau, c) { return r }
        guard let img = Pixels.image(morceau) else { return (.jpeg, Data()) }
        return (.jpeg, CaptureEcran.jpeg(img, qualite: Double(min(max(c.qualiteJPEG, 10), 95)) / 100))
    }

    /// Le morceau demandé (pixels de l'image), redimensionné (bilinéaire) à la taille d'envoi.
    private func reduire(_ im: ImageMac, _ c: CommandeImage) -> CVPixelBuffer? {
        guard let tout = Pixels.image(im.tampon),
              let bout = tout.cropping(to: CGRect(x: c.x, y: c.y, width: c.largeur, height: c.hauteur)) else { return nil }
        let l = max(32, c.sortieLargeur), h = max(32, c.sortieHauteur)
        if reserve == nil || reserveTaille != (l, h) {
            var attrs = Pixels.attributs
            attrs[kCVPixelBufferWidthKey] = l
            attrs[kCVPixelBufferHeightKey] = h
            var p: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &p)
            reserve = p
            reserveTaille = (l, h)
        }
        var pb: CVPixelBuffer?
        if let r = reserve { CVPixelBufferPoolCreatePixelBuffer(nil, r, &pb) }
        guard let sortie = pb ?? Pixels.nouveau(l, h), Pixels.dessiner(bout, dans: sortie) else { return nil }
        return sortie
    }

    private func creerSession(_ l: Int, _ h: Int, crf: Int) -> VTCompressionSession? {
        var s: VTCompressionSession?
        let rapide = [kVTVideoEncoderSpecification_EnableLowLatencyRateControl: kCFBooleanTrue] as CFDictionary
        var st = VTCompressionSessionCreate(allocator: nil, width: Int32(l), height: Int32(h), codecType: kCMVideoCodecType_H264,
                                            encoderSpecification: rapide, imageBufferAttributes: nil, compressedDataAllocator: nil,
                                            outputCallback: nil, refcon: nil, compressionSessionOut: &s)
        if st != noErr || s == nil {        // sans le mode basse latence (encodeur logiciel, vieux Mac Intel)
            st = VTCompressionSessionCreate(allocator: nil, width: Int32(l), height: Int32(h), codecType: kCMVideoCodecType_H264,
                                            encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil,
                                            outputCallback: nil, refcon: nil, compressionSessionOut: &s)
        }
        guard st == noErr, let session = s else { return nil }
        let d = debitH264(largeur: l, hauteur: h, crf: crf)
        func regler(_ cle: CFString, _ v: CFTypeRef) { _ = VTSessionSetProperty(session, key: cle, value: v) }
        regler(kVTCompressionPropertyKey_RealTime, kCFBooleanTrue)
        if VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel,
                                value: kVTProfileLevel_H264_ConstrainedBaseline_AutoLevel) != noErr {
            regler(kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_Baseline_AutoLevel)
        }
        regler(kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse)
        regler(kVTCompressionPropertyKey_MaxKeyFrameInterval, NSNumber(value: 100_000))           // keyint très grand
        regler(kVTCompressionPropertyKey_AverageBitRate, NSNumber(value: d.moyen))
        regler(kVTCompressionPropertyKey_DataRateLimits, [NSNumber(value: d.plafondOctets), NSNumber(value: d.fenetre)] as CFArray)
        regler(kVTCompressionPropertyKey_ExpectedFrameRate, NSNumber(value: 20))
        VTCompressionSessionPrepareToEncodeFrames(session)
        return session
    }

    private final class Recolte { var octets = Data(); var cle = false; var statut: OSStatus = noErr }

    /// Une image H.264 encodée tout de suite (zéro latence), en Annex B ; nil si l'encodeur refuse.
    private func h264(_ pb: CVPixelBuffer, _ c: CommandeImage) -> (GenreImage, Data)? {
        let l = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        if session == nil || reglage.map({ $0 != (l, h, c.crf) }) ?? true || c.cle {
            fermer()
            guard let s = creerSession(l, h, crf: c.crf) else { sansH264 = true; return nil }
            session = s
            reglage = (l, h, c.crf)
            premiere = true
        }
        guard let s = session else { return nil }
        let recolte = Recolte()
        let pts = CMTime(seconds: ProcessInfo.processInfo.systemUptime, preferredTimescale: 1000)
        let options: CFDictionary? = premiere ? [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue] as CFDictionary : nil
        premiere = false
        let st = VTCompressionSessionEncodeFrame(s, imageBuffer: pb, presentationTimeStamp: pts, duration: .invalid,
                                                 frameProperties: options, infoFlagsOut: nil) { statut, _, sb in
            recolte.statut = statut
            guard statut == noErr, let sb else { return }
            FilmeurMac.recolter(sb, dans: recolte)
        }
        _ = VTCompressionSessionCompleteFrames(s, untilPresentationTimeStamp: pts)
        guard st == noErr, recolte.statut == noErr else { fermer(); return nil }
        if recolte.octets.isEmpty { return (.suite, Data()) }       // rien à envoyer
        return (recolte.cle ? .cle : .suite, recolte.octets)
    }

    private static func recolter(_ sb: CMSampleBuffer, dans r: Recolte) {
        var cle = true
        if let pieces = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[CFString: Any]],
           let pas = pieces.first?[kCMSampleAttachmentKey_NotSync] as? Bool { cle = !pas }
        var longueur: Int32 = 4
        if cle, let fd = CMSampleBufferGetFormatDescription(sb) {
            var n = 0
            CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fd, parameterSetIndex: 0, parameterSetPointerOut: nil,
                                                               parameterSetSizeOut: nil, parameterSetCountOut: &n,
                                                               nalUnitHeaderLengthOut: &longueur)
            var ensembles: [Data] = []
            for i in 0..<n {
                var p: UnsafePointer<UInt8>?, t = 0
                if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fd, parameterSetIndex: i, parameterSetPointerOut: &p,
                                                                      parameterSetSizeOut: &t, parameterSetCountOut: nil,
                                                                      nalUnitHeaderLengthOut: nil) == noErr, let p {
                    ensembles.append(Data(bytes: p, count: t))
                }
            }
            r.octets.append(entetesAnnexB(ensembles))
        }
        guard let bloc = CMSampleBufferGetDataBuffer(sb) else { return }
        let n = CMBlockBufferGetDataLength(bloc)
        var avcc = Data(count: n)
        let ok = avcc.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(bloc, atOffset: 0, dataLength: n, destination: $0.baseAddress!) }
        guard ok == kCMBlockBufferNoErr else { return }
        r.octets.append(annexB(avcc: avcc, tailleLongueur: Int(longueur)))
        r.cle = r.cle || cle
    }
}
#endif
