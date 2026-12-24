import XCTest
@testable import OrsoMoteur

/// Audit du 24/12 : la voix de l'utilisateur n'était jamais inscrite (`voix_inscrite: false`).
/// Une phrase « Orso, … » coupée par une pause perdait le nom à la reprise (et sa durée), et une phrase en suspens
/// traitée seule à l'expiration n'était jamais notée : aucune ne pouvait servir à apprendre sa voix.
final class Audit24Tests: XCTestCase {
    var t: TimeInterval = 0
    var dossier: URL!

    override func setUp() {
        dossier = FileManager.default.temporaryDirectory.appendingPathComponent("orso-audit24-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: dossier, withIntermediateDirectories: true)
        t = 100
    }

    /// Le texte « transcrit » est porté par la longueur du morceau (pas de modèle sous Linux).
    func oreille(_ textes: [Int: String]) -> Oreille {
        let o = Oreille(modeles: dossier, dossier: dossier)
        o.attention.horloge = { [unowned self] in self.t }
        o.transcrireTest = { textes[$0.count] ?? "" }
        o.empreinteTest = { x in normaliser((0..<192).map { Float(($0 * 31 + x.count / 1000) % 17) + 1 }) }
        return o
    }

    func testPhraseNommeeCoupeeParUnePauseSertAApprendreLaVoix() {
        let o = oreille([16000: "Orso, ouvre le dossier de", 16001: "téléchargements"])
        var e = o.phrase([Float](repeating: 0.1, count: 16000), duree: 1.0)
        XCTAssertNotNil(o.enAttente, "\(e)")                          // phrase inachevée : en suspens
        t += 1
        e = o.phrase([Float](repeating: 0.1, count: 16001), duree: 1.0)
        XCTAssertTrue(e.contains { if case .ordre(let s, _, true) = $0 { return s.contains("dossier de téléchargements") }; return false }, "\(e)")
        // la suite n'a pas le nom et dure 1 s : avant le correctif, aucune candidate
        XCTAssertEqual(o.candidates.count, 1)
        XCTAssertEqual(o.candidates.first?.texte, "ouvre le dossier de téléchargements")
    }

    func testPhraseNommeeEnSuspensExpireeSertAApprendreLaVoix() {
        let o = oreille([32000: "Orso, ouvre le dossier de"])
        _ = o.phrase([Float](repeating: 0.1, count: 32000), duree: 2.0)
        XCTAssertNotNil(o.enAttente)
        XCTAssertTrue(o.candidates.isEmpty)
        t += 10
        let e = o.expirerAttente(parleEnCe: false)                    // personne n'a complété la phrase
        XCTAssertEqual(e.count, 1, "\(e)")
        XCTAssertEqual(o.candidates.count, 1)                         // avant le correctif : jamais notée
        o.voixUtile("ouvre le dossier de")
        t += Oreille.DELAI_VALIDATION + 1
        _ = o.validerApprentissage()
        XCTAssertEqual(o.appris.count, 1)
    }
}
