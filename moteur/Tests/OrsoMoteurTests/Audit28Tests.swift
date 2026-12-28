import XCTest
@testable import OrsoMoteur

/// Audit du 28/12 (version 0.103), anomalies vues en usage réel :
/// 1. « Il faut que tu » (pause pour chercher ses mots) traité comme une demande entière : Orso a répondu
///    « Ta phrase s'arrête à… » au lieu d'attendre la suite, dite quelques secondes plus tard.
/// 2. `agir` → « appelle d'abord `voir` » sur une tâche « défile la page » : un tour perdu pour un défilement.
final class Audit28Tests: XCTestCase {
    var t: TimeInterval = 0
    var dossier: URL!

    override func setUp() {
        dossier = FileManager.default.temporaryDirectory.appendingPathComponent("orso-audit28-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: dossier, withIntermediateDirectories: true)
        t = 100
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dossier) }

    func oreille(_ textes: [Int: String]) -> Oreille {
        let o = Oreille(modeles: dossier, dossier: dossier)
        o.attention.horloge = { [unowned self] in self.t }
        o.transcrireTest = { textes[$0.count] ?? "" }
        o.empreinteTest = { x in normaliser((0..<192).map { Float(($0 * 31 + x.count / 1000) % 17) + 1 }) }
        return o
    }

    func testFinsImpossibles() {
        XCTAssertTrue(phraseInachevee("Il faut que tu"))
        XCTAssertTrue(phraseInachevee("Il faut que tu."))            // le point mis par la reconnaissance ne compte pas
        XCTAssertTrue(phraseInachevee("Est-ce que je."))
        XCTAssertTrue(phraseInachevee("J'aimerais qu'"))
        XCTAssertFalse(phraseInachevee("Est-ce que tu m'entends ?"))
        XCTAssertFalse(phraseInachevee("Ouvre le site de la météo."))
        XCTAssertFalse(phraseInachevee("C'est ce qu'il faut."))
        XCTAssertFalse(phraseInachevee("Je sais que c'est toi."))
        XCTAssertFalse(phraseInachevee("Et tu ?"))
    }

    func testIlFautQueTuAttendLaSuiteMemeApresUnePauseDeSixSecondes() {
        let o = oreille([16000: "Orso, il faut que tu.", 48000: "ouvres le dossier des téléchargements"])
        var e = o.phrase([Float](repeating: 0.1, count: 16000), duree: 1.0)
        XCTAssertFalse(e.contains { if case .ordre = $0 { return true }; return false }, "réponse à un bout de phrase : \(e)")
        XCTAssertNotNil(o.enAttente)
        t += 6                                      // il cherche ses mots : plus que les 4 s d'une phrase ordinaire
        XCTAssertTrue(o.expirerAttente(parleEnCe: false).isEmpty, "la phrase a expiré trop tôt")
        e = o.phrase([Float](repeating: 0.1, count: 48000), duree: 3.0)
        XCTAssertTrue(e.contains {
            if case .ordre(let s, _, _) = $0 { return s.contains("il faut que tu") && s.contains("ouvres le dossier") }
            return false
        }, "\(e)")
    }

    func testIlFautQueTuSansSuiteFinitParEtreTraite() {
        let o = oreille([16000: "Orso, il faut que tu"])
        _ = o.phrase([Float](repeating: 0.1, count: 16000), duree: 1.0)
        t += Oreille.ATTENTE_SUITE_FORTE + 0.5
        let e = o.expirerAttente(parleEnCe: false)
        XCTAssertTrue(e.contains { if case .ordre = $0 { return true }; return false }, "\(e)")
    }

    func testDefilerSansVoirAvantNEchouePlus() async throws {
        let mains = FauxMains()
        mains.poser(FENETRE)
        let pilote = Pilote(mains: mains, voyant: VoyantTelephones(bulle: FauxVoyant()), systeme: FauxSysteme(),
                            cerveaux: FausseSource(nil), dossier: dossier.appendingPathComponent("donnees"), maison: dossier,
                            executeur: FauxExecuteur())
        let r = try await pilote.traduireTest("scroll", coordonnees: [640, 400], sens: "down")
        guard case .defiler(nil, _, let dy)? = r.first else { return XCTFail("\(r)") }
        XCTAssertLessThan(dy, 0)
        // un clic, lui, a toujours besoin de l'image : ses coordonnées n'ont pas de sens sans elle
        do {
            _ = try await pilote.traduireTest("left_click", coordonnees: [640, 400], sens: nil)
            XCTFail("clic sans image accepté")
        } catch {}
    }
}

extension Pilote {
    /// Pour les tests : `actionMac` sans faire passer un dictionnaire non Sendable d'un acteur à l'autre.
    func traduireTest(_ nom: String, coordonnees: [Double], sens: String?) throws -> [ActionMac] {
        var b: [String: Any] = ["coordinate": coordonnees]
        if let sens { b["scroll_direction"] = sens }
        return try actionMac(nom, b)
    }
}

/// 3. « Aucune de tes méthodes n'a défilé » : la molette envoyée à Firefox était ignorée, et annoncée comme faite.
final class Audit28DefilementTests: XCTestCase {
    func testDefilementSansEffetEssaieLaVraieMolette() {
        XCTAssertEqual(suiteDefilement(.incertain, vraieSourisPossible: true), .vraieSouris)
    }

    func testDefilementSansEffetNEstPlusAnnonceCommeFait() {
        guard case .fini(let m) = suiteDefilement(.incertain, vraieSourisPossible: false) else { return XCTFail() }
        XCTAssertTrue(m.contains("SANS EFFET"))
        XCTAssertTrue(m.contains("jamais ⌘+ / ⌘- (zoom)"))      // il avait dézoomé la page au lieu de descendre
        XCTAssertFalse(m.hasPrefix("défilé"))
    }

    func testDefilementVuNeTouchePasLaSouris() {
        guard case .fini(let m) = suiteDefilement(.vu, vraieSourisPossible: true) else { return XCTFail() }
        XCTAssertTrue(m.contains("ta souris n'a pas bougé"))
        XCTAssertEqual(suiteDefilement(.invisible, vraieSourisPossible: true),
                       .fini("molette envoyée à l'appli (ta souris n'a pas bougé) ; effet invisible pour l'accessibilité : relis l'écran"))
    }

    func testCompteRenduDeLaVraieMolette() {
        XCTAssertTrue(messageDefilementSouris(.vu).contains("souris remise en place"))
        XCTAssertTrue(messageDefilementSouris(.incertain).contains("SANS EFFET"))
    }
}
