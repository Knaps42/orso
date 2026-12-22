import XCTest
@testable import OrsoMoteur

/// Flux d'écran vers l'iPhone et micro du Mac : logique sans AppKit.
final class FluxLogiqueTests: XCTestCase {
    func testZonesEnPixelsArrondiesVersLExterieur() {
        let ecran = Rectangle(x: 0, y: 0, l: 1000, h: 500)
        let z = zonesEnPixels([Rectangle(x: 10.4, y: 10.6, l: 100, h: 50), Rectangle(x: 900, y: 450, l: 300, h: 300),
                               Rectangle(x: -50, y: -50, l: 10, h: 10)], ecran: ecran, largeur: 2000, hauteur: 1000)
        XCTAssertEqual(z, [ZonePixels(x: 20, y: 21, l: 201, h: 101), ZonePixels(x: 1800, y: 900, l: 200, h: 100)])
        // écran secondaire décalé
        XCTAssertEqual(zonesEnPixels([Rectangle(x: 1100, y: 0, l: 100, h: 100)], ecran: Rectangle(x: 1000, y: 0, l: 1000, h: 500),
                                     largeur: 1000, hauteur: 500), [ZonePixels(x: 100, y: 0, l: 100, h: 100)])
    }

    func testNoircirAvantEncodage() {
        let l = 8, h = 4, ligne = l * 4 + 8          // lignes avec marge, comme un CVPixelBuffer
        var px = [UInt8](repeating: 200, count: ligne * h)
        px.withUnsafeMutableBytes { noircir($0.baseAddress!, octetsParLigne: ligne, largeur: l, hauteur: h,
                                             zones: [ZonePixels(x: 2, y: 1, l: 3, h: 2), ZonePixels(x: 6, y: 3, l: 10, h: 10)]) }
        func pixel(_ x: Int, _ y: Int) -> [UInt8] { Array(px[(y * ligne + x * 4)..<(y * ligne + x * 4 + 4)]) }
        XCTAssertEqual(pixel(2, 1), [0, 0, 0, 255])
        XCTAssertEqual(pixel(4, 2), [0, 0, 0, 255])
        XCTAssertEqual(pixel(5, 1), [200, 200, 200, 200])
        XCTAssertEqual(pixel(1, 1), [200, 200, 200, 200])
        XCTAssertEqual(pixel(7, 3), [0, 0, 0, 255])                 // zone coupée au bord
        XCTAssertEqual(px[3 * ligne + l * 4], 200)                 // la marge n'est pas touchée
    }

    func testAnnexB() {
        let avcc = Data([0, 0, 0, 2, 0x65, 0xAA, 0, 0, 0, 1, 0x41])
        XCTAssertEqual(annexB(avcc: avcc), Data([0, 0, 0, 1, 0x65, 0xAA, 0, 0, 0, 1, 0x41]))
        XCTAssertEqual(annexB(avcc: Data([0, 0, 0, 9, 1])), Data())        // longueur incohérente
        XCTAssertEqual(entetesAnnexB([Data([0x67, 1]), Data([0x68])]), Data([0, 0, 0, 1, 0x67, 1, 0, 0, 0, 1, 0x68]))
        // tranche de Data qui ne commence pas à 0
        let tranche = Data([9, 9, 0, 0, 0, 1, 0x41]).dropFirst(2)
        XCTAssertEqual(annexB(avcc: tranche), Data([0, 0, 0, 1, 0x41]))
    }

    func testDebit() {
        let a = debitH264(largeur: 1920, hauteur: 1200, crf: 23), b = debitH264(largeur: 1920, hauteur: 1200, crf: 32)
        XCTAssertLessThanOrEqual(a.moyen, 12_000_000)
        XCTAssertLessThan(b.moyen, a.moyen)
        XCTAssertEqual(debitH264(largeur: 64, hauteur: 64, crf: 32).moyen, 300_000)
    }

    func testPauseCapture() {
        XCTAssertEqual(pauseCapture(changements: [9.2, 9.5, 9.9], eveil: 0, maintenant: 10, duree: 0.01), 0.035, accuracy: 1e-9)
        XCTAssertEqual(pauseCapture(changements: [1, 5, 9.9], eveil: 0, maintenant: 10, duree: 0), 0.2, accuracy: 1e-9)
        XCTAssertEqual(pauseCapture(changements: [], eveil: 9, maintenant: 10, duree: 0), 0.045, accuracy: 1e-9)
        XCTAssertEqual(pauseCapture(changements: [], eveil: 0, maintenant: 10, duree: 1), 0.005, accuracy: 1e-9)
    }

    func sinus(_ f: Double, _ n: Int, _ fe: Double = 48000) -> [Float] { (0..<n).map { Float(0.8 * sin(2 * .pi * f * Double($0) / fe)) } }
    func crete(_ s: [Float]) -> Float { s.dropFirst(200).map(abs).max() ?? 0 }

    func testReechantillonnage48kVers16k() {
        let r = Reechantillonneur(frequence: 48000)
        let voix = r.traiter(sinus(440, 48000))
        XCTAssertEqual(Double(voix.count), 16000, accuracy: 2)
        XCTAssertEqual(crete(voix), 0.8, accuracy: 0.03)          // la voix passe
        let aigu = Reechantillonneur(frequence: 48000).traiter(sinus(12000, 48000))
        XCTAssertLessThan(crete(aigu), 0.02)                     // les aigus ne se replient pas
    }

    func testSansCoutureEntreBlocs() {
        let son = sinus(1000, 4800, 44100)
        let entier = Reechantillonneur(frequence: 44100).traiter(son)
        let r = Reechantillonneur(frequence: 44100)
        var morceaux: [Float] = []
        for i in stride(from: 0, to: son.count, by: 1024) { morceaux += r.traiter(Array(son[i..<min(i + 1024, son.count)])) }
        XCTAssertEqual(morceaux.count, entier.count, accuracy: 1)
        for i in 0..<min(morceaux.count, entier.count) { XCTAssertEqual(morceaux[i], entier[i], accuracy: 1e-4) }
    }

    func testVoiesEntrelacees() {
        let mono = sinus(440, 4800)
        var stereo: [Float] = []
        for v in mono { stereo += [v, 0.5] }
        let a = Reechantillonneur(frequence: 48000).traiter(mono)
        let b = stereo.withUnsafeBufferPointer { Reechantillonneur(frequence: 48000).traiter($0.baseAddress!, n: mono.count, ecart: 2) }
        XCTAssertEqual(a, b)
    }

    func testSilenceAbsolu() {
        var d = DetecteurSilence(frequence: 48000)
        var alertes = 0
        for _ in 0..<100 { if d.bloc(crete: 0, n: 1024) { alertes += 1 } }      // ~2,1 s
        XCTAssertEqual(alertes, 0)
        _ = d.bloc(crete: 0.001, n: 1024)                                      // un peu de bruit : on repart de zéro
        for _ in 0..<200 { if d.bloc(crete: 0, n: 1024) { alertes += 1 } }      // ~4,3 s
        XCTAssertEqual(alertes, 1)
    }
}
