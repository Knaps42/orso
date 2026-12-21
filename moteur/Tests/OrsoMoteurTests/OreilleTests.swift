import XCTest
@testable import OrsoMoteur

/// Tests sur du vrai son (voix de synthèse, jamais de voix d'utilisateur), avec les vrais modèles.
/// Ignorés si les modèles ou les sons ne sont pas présents (variable ORSO_MODELES).
final class OreilleTests: XCTestCase {
    let modeles = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ORSO_MODELES"] ?? "/home/claude/modeles")
    let sons = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("sons")

    func lireWav(_ nom: String) throws -> [Float] {
        let d = try Data(contentsOf: sons.appendingPathComponent(nom))
        return d.dropFirst(44).withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }.map { Float($0) / 32768 }
    }

    func ecouter(_ nom: String) throws -> (Oreille, [Oreille.Evenement]) {
        try XCTSkipUnless(Oreille.installes(modeles), "modèles absents")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: sons.appendingPathComponent(nom).path), "son absent")
        let dossier = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dossier, withIntermediateDirectories: true)
        let o = Oreille(modeles: modeles, dossier: dossier)
        var t: TimeInterval = 0
        o.attention.horloge = { t }
        let x = try lireWav(nom)
        var evts: [Oreille.Evenement] = []
        var i = 0
        while i < x.count {                // morceaux de 0,1 s, comme le micro
            let j = min(x.count, i + 1600)
            evts += try o.entendre(Array(x[i..<j]))
            t += Double(j - i) / 16000
            i = j
        }
        return (o, evts)
    }

    func ordres(_ e: [Oreille.Evenement]) -> [String] {
        e.compactMap { if case .ordre(let t, _, _) = $0 { return simple(t) } else { return nil } }
    }

    func testOrsoUneFoisPuisToutPasseEtPhraseRecollee() throws {
        let (o, evts) = try ecouter("conversation.wav")
        let o2 = ordres(evts)
        print("ÉVÉNEMENTS", evts)
        XCTAssertEqual(o2.count, 4, "\(evts)")
        XCTAssertTrue(o2[0].contains("safari"), o2[0])
        XCTAssertTrue(o2[1].contains("son"), o2[1])                 // sans redire le nom
        XCTAssertTrue(o2[2].contains("vite"), o2[2])
        XCTAssertTrue(o2[3].contains("site de") && o2[3].contains("paris"), o2[3])     // pause au milieu : recollée
        XCTAssertTrue(evts.contains { if case .enSuspens = $0 { return true }; return false })
        XCTAssertGreaterThan(o.derniereMesure.audio, 0)
    }

    func testConversationDesAutresIgnoree() throws {
        let (_, evts) = try ecouter("hors_conversation.wav")
        XCTAssertTrue(ordres(evts).isEmpty, "\(evts)")
        XCTAssertTrue(evts.contains { if case .ignore = $0 { return true }; return false }, "\(evts)")
    }
}
