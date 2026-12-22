import Foundation

// Logique SANS AppKit du flux d'écran vers l'iPhone et du micro du Mac (testée sur Linux) :
// zones privées en pixels et noircissement d'une image BGRA, conversion H.264 AVCC → Annex B,
// débit H.264 d'après le crf de video.py, rythme de capture, filtre passe-bas et rééchantillonnage
// à 16 kHz du micro (port de mac/ecoute.swift), détection du silence absolu.

// MARK: - Zones privées dans une image

/// Rectangle en pixels d'image (origine en haut à gauche).
public struct ZonePixels: Equatable, Sendable {
    public var x, y, l, h: Int
    public init(x: Int, y: Int, l: Int, h: Int) { self.x = x; self.y = y; self.l = l; self.h = h }
}

/// Zones privées (points écran) → pixels d'une image de `largeur`×`hauteur` qui montre `ecran` (points).
/// Arrondi vers l'extérieur : un bord de fenêtre privée n'est jamais laissé visible.
public func zonesEnPixels(_ zones: [Rectangle], ecran: Rectangle, largeur: Int, hauteur: Int) -> [ZonePixels] {
    guard ecran.l > 0, ecran.h > 0, largeur > 0, hauteur > 0 else { return [] }
    let fx = Double(largeur) / ecran.l, fy = Double(hauteur) / ecran.h
    return zones.compactMap { z in
        let x0 = max(0, Int(((z.x - ecran.x) * fx).rounded(.down)))
        let y0 = max(0, Int(((z.y - ecran.y) * fy).rounded(.down)))
        let x1 = min(largeur, Int(((z.x + z.l - ecran.x) * fx).rounded(.up)))
        let y1 = min(hauteur, Int(((z.y + z.h - ecran.y) * fy).rounded(.up)))
        return x1 > x0 && y1 > y0 ? ZonePixels(x: x0, y: y0, l: x1 - x0, h: y1 - y0) : nil
    }
}

/// Noircit les zones d'une image BGRA (4 octets par pixel), en place, AVANT tout encodage.
public func noircir(_ base: UnsafeMutableRawPointer, octetsParLigne: Int, largeur: Int, hauteur: Int, zones: [ZonePixels]) {
    for z in zones {
        let x0 = max(0, z.x), x1 = min(largeur, z.x + z.l), y0 = max(0, z.y), y1 = min(hauteur, z.y + z.h)
        guard x1 > x0, y1 > y0 else { continue }
        for y in y0..<y1 {
            let ligne = base.advanced(by: y * octetsParLigne + x0 * 4).assumingMemoryBound(to: UInt32.self)
            // B, G, R = 0 et alpha = 255, quel que soit l'ordre des octets de la machine
            let noir = UInt32(littleEndian: 0xFF00_0000)
            for i in 0..<(x1 - x0) { ligne[i] = noir }
        }
    }
}

// MARK: - H.264

/// Unités NAL AVCC (longueur gros-boutiste devant chaque unité, comme VideoToolbox les rend) → flux Annex B
/// (00 00 00 01 devant chaque unité, comme x264 `annexb=1`). Une longueur incohérente arrête la lecture.
public func annexB(avcc: Data, tailleLongueur: Int = 4) -> Data {
    var sortie = Data(), i = avcc.startIndex
    while i + tailleLongueur <= avcc.endIndex {
        var n = 0
        for k in 0..<tailleLongueur { n = n << 8 | Int(avcc[i + k]) }
        i += tailleLongueur
        guard n > 0, i + n <= avcc.endIndex else { break }
        sortie.append(contentsOf: [0, 0, 0, 1])
        sortie.append(avcc[i..<(i + n)])
        i += n
    }
    return sortie
}

/// En-têtes SPS et PPS en Annex B (répétés devant chaque image entière, comme `repeat-headers=1`).
public func entetesAnnexB(_ ensembles: [Data]) -> Data {
    var d = Data()
    for e in ensembles where !e.isEmpty { d.append(contentsOf: [0, 0, 0, 1]); d.append(e) }
    return d
}

/// Réglages de débit pour VideoToolbox (qui n'a pas de crf) : même plafond que video.py (12 Mb/s,
/// tampon 6 Mb), débit moyen qui baisse quand le crf monte (niveaux réseau 23, 26, 29, 32).
public struct DebitH264: Equatable, Sendable {
    public var moyen: Int             // bits par seconde
    public var plafondOctets: Int     // octets au plus…
    public var fenetre: Double        // …par fenêtre de tant de secondes
}

public func debitH264(largeur: Int, hauteur: Int, crf: Int, images: Double = 20) -> DebitH264 {
    // ~0,12 bit par pixel à crf 23, ×0,7 tous les 3 crans (x264 : +6 crf ≈ débit / 2)
    let bpp = 0.12 * pow(0.7, Double(crf - 23) / 3)
    let moyen = Int(min(12_000_000, max(300_000, Double(largeur * hauteur) * images * bpp)))
    return DebitH264(moyen: moyen, plafondOctets: 750_000, fenetre: 0.5)
}

// MARK: - Rythme de capture (filmer de pilote_mac.py)

/// Pause avant la capture suivante : rapide quand ça bouge (trois changements en une seconde, ou
/// réveil récent), lente sinon. Un curseur qui clignote ne suffit pas à accélérer.
public func pauseCapture(changements: [Double], eveil: Double, maintenant: Double, duree: Double) -> Double {
    let trois = changements.suffix(3)
    let actif = (trois.count == 3 && maintenant - trois.first! < 1) || maintenant - eveil < 2
    return max(0.005, (actif ? 0.045 : 0.2) - duree)
}

// MARK: - Micro

/// Passe-bas à 7,2 kHz (sinus cardinal fenêtré, 63 coefficients) puis rééchantillonnage linéaire à
/// 16 kHz, sans couture d'un bloc à l'autre (port fidèle de mac/ecoute.swift). Un seul fil à la fois.
public final class Reechantillonneur: @unchecked Sendable {
    public let frequence: Double
    let noyau: [Float]
    private var historique: [Float]
    private var position = 0.0
    private var dernier: Float = 0

    public init(frequence: Double, cible: Double = 16000) {
        self.frequence = frequence
        let taps = 63, fc = 7200 / frequence
        var k = (0..<taps).map { i -> Float in
            let m = Double(i - taps / 2)
            let sinc = m == 0 ? 2 * fc : sin(2 * .pi * fc * m) / (.pi * m)
            let fenetre = 0.54 - 0.46 * cos(2 * .pi * Double(i) / Double(taps - 1))
            return Float(sinc * fenetre)
        }
        let somme = k.reduce(0, +)
        k = k.map { $0 / somme }
        noyau = k
        historique = [Float](repeating: 0, count: taps - 1)
        pas = frequence / cible
    }
    let pas: Double

    public func remettreAZero() {
        historique = [Float](repeating: 0, count: noyau.count - 1)
        position = 0
        dernier = 0
    }

    /// `n` échantillons du premier canal, pris tous les `ecart` (voies entrelacées) → son à 16 kHz.
    public func traiter(_ src: UnsafePointer<Float>, n: Int, ecart: Int = 1) -> [Float] {
        guard n > 0 else { return [] }
        var entree = historique
        entree.reserveCapacity(historique.count + n)
        for i in 0..<n { entree.append(src[i * ecart]) }
        let k = noyau.count
        var filtre = [Float](repeating: 0, count: n)
        entree.withUnsafeBufferPointer { e in
            noyau.withUnsafeBufferPointer { h in
                for i in 0..<n {
                    var acc: Float = 0
                    for j in 0..<k { acc += e[i + j] * h[k - 1 - j] }
                    filtre[i] = acc
                }
            }
        }
        historique = Array(entree.suffix(k - 1))
        var sortie: [Float] = []
        sortie.reserveCapacity(Int(Double(n) / pas) + 2)
        var x = position
        while x < Double(n - 1) {
            let v: Float
            if x < 0 {          // entre le dernier échantillon du bloc précédent et le premier de celui-ci
                let f = Float(x + 1)
                v = dernier * (1 - f) + filtre[0] * f
            } else {
                let i = Int(x), f = Float(x - Double(i))
                v = filtre[i] * (1 - f) + filtre[i + 1] * f
            }
            sortie.append(max(-1, min(1, v)))
            x += pas
        }
        position = x - Double(n)
        dernier = filtre[n - 1]
        return sortie
    }

    public func traiter(_ src: [Float]) -> [Float] { src.withUnsafeBufferPointer { traiter($0.baseAddress!, n: src.count) } }
}

/// Un micro autorisé rend toujours un peu de bruit : du zéro absolu pendant `secondes` = traitement
/// vocal en panne. `bloc` rend vrai une seule fois, quand le seuil est atteint.
public struct DetecteurSilence: Sendable {
    public let seuil: Int
    public private(set) var muet = 0
    private var signale = false
    public init(frequence: Double, secondes: Double = 3) { seuil = Int(frequence * secondes) }

    public mutating func bloc(crete: Float, n: Int) -> Bool {
        if crete != 0 { muet = 0; return false }
        muet += n
        if muet >= seuil && !signale { signale = true; return true }
        return false
    }
}

// MARK: - Pointeur et cibles montrés au téléphone (messages « souris » et « cible » de l'ancien moteur)

/// Point écran (points, origine en haut à gauche) → position de 0 à 1 sur l'écran montré, ou nil s'il est ailleurs.
public func positionRelative(_ p: Point, ecran: Rectangle) -> (Double, Double)? {
    guard ecran.l > 0, ecran.h > 0 else { return nil }
    let x = (p.x - ecran.x) / ecran.l, y = (p.y - ecran.y) / ecran.h
    guard (0...1).contains(x), (0...1).contains(y) else { return nil }
    return ((x * 10000).rounded() / 10000, (y * 10000).rounded() / 10000)
}

/// Diffuse aux téléphones la position du pointeur de l'utilisateur (`souris`, -1 s'il est sur un autre écran)
/// et les points où Orso agit (`cible`, montrés par un repère sur l'image), comme `filmer` et `agir` en Python.
public final class DiffuseurPointeur: @unchecked Sendable {
    let position: @Sendable () -> Point
    let ecran: @Sendable () -> Rectangle
    private let v = NSLock()
    private var telephones: Telephones?
    private var tache: Task<Void, Never>?
    private var derniere: String?
    /// Appelé quand le pointeur bouge (le téléphone vient d'agir ou l'utilisateur bouge) : accélère la capture.
    public var surMouvement: (@Sendable () -> Void)?

    public init(position: @escaping @Sendable () -> Point, ecran: @escaping @Sendable () -> Rectangle) {
        self.position = position; self.ecran = ecran
    }

    /// Un message « souris » s'il a changé depuis le dernier envoyé, sinon nil.
    func messageSouris() -> ValeurJSON? {
        let r = positionRelative(position(), ecran: ecran())
        let x = r?.0 ?? -1, y = r?.1 ?? -1
        let cle = "\(x),\(y)"
        let change: Bool = v.withLock {
            guard cle != derniere else { return false }
            derniere = cle
            return true
        }
        return change ? ["t": "souris", "x": .nombre(x), "y": .nombre(y)] : nil
    }

    public func demarrer(_ t: Telephones, rythme: Double = 0.05) {
        v.withLock { telephones = t; derniere = nil }
        tache?.cancel()
        tache = Task { [weak self] in
            while !Task.isCancelled {
                guard let s = self else { return }
                if await t.regardent(), let m = s.messageSouris() {
                    s.surMouvement?()
                    await t.diffuser(m)
                }
                try? await Task.sleep(nanoseconds: UInt64(rythme * 1e9))
            }
        }
    }

    public func arreter() { tache?.cancel(); tache = nil }

    /// Orso va agir à ce point (points écran) : repère sur l'image du téléphone. `nouveau` efface les précédents.
    public func cible(_ p: Point, nouveau: Bool = true) {
        guard let t = v.withLock({ telephones }), let (x, y) = positionRelative(p, ecran: ecran()) else { return }
        Task { await t.diffuser(["t": "cible", "nouveau": .booleen(nouveau), "x": .nombre(x), "y": .nombre(y)]) }
    }
}
