import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import OrsoMoteur

// Remontée anonyme des irritants : rien du texte des détails ne part, rien sans consentement, l'identifiant change chaque mois.

private final class HorlogeRemontee: @unchecked Sendable {
    private let v = NSLock()
    private var t: Date
    init(_ t: Date) { self.t = t }
    var maintenant: Date { v.withLock { t } }
    func avancer(_ s: TimeInterval) { v.withLock { t = t.addingTimeInterval(s) } }
}

private final class CaptureRemontee: @unchecked Sendable {
    private let v = NSLock()
    private var corps: [Data] = []
    var statut: Int? = 200
    func noter(_ r: URLRequest) -> Int? { v.withLock { corps.append(r.httpBody ?? Data()) }; return statut }
    var envois: [Data] { v.withLock { corps } }
}

final class RemonteeTests: XCTestCase {
    var dossier: URL!
    override func setUp() {
        dossier = FileManager.default.temporaryDirectory.appendingPathComponent("remontee-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dossier, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dossier) }

    private func date(_ s: String) -> Date { Irritants.format().date(from: s)! }

    private func banc(_ h: HorlogeRemontee, _ c: CaptureRemontee) -> (Irritants, Remontee) {
        let irr = Irritants(dossier, horloge: { h.maintenant })
        let r = Remontee(dossier: dossier, horloge: { h.maintenant }, puce: "apple", macos: 15, envoi: { c.noter($0) })
        r.reglerVersion("0.91")
        return (irr, r)
    }

    /// Des détails pleins de données privées : aucune de leurs chaînes ne se retrouve dans le lot envoyé.
    func testAucunTexteDesDetailsNePart() async throws {
        let h = HorlogeRemontee(date("2026-12-10T10:00:00Z")), c = CaptureRemontee()
        let (irr, r) = banc(h, c)
        Remontee.reglerConsentement(true, dossier: dossier, maintenant: h.maintenant)
        h.avancer(5)
        let prives = ["Jean Dupont", "jean.dupont@exemple.fr", "06 12 34 56 78", "rue de Rivoli", "MotDePasse123",
                      "Banque Postale", "Bianca", "/Users/jean/Documents/secret.pdf"]
        irr.noter("correction", "non je t'ai dit d'écrire à Jean Dupont jean.dupont@exemple.fr")
        irr.noter("repetition", "même demande répétée en moins de 2 min : appelle le 06 12 34 56 78")
        irr.noter("refus", "accord refusé ou sans réponse : envoie MotDePasse123 à la Banque Postale")
        irr.noter("abandon", "définitif : « écris à Bianca rue de Rivoli » (réponse de 40 caractères, contenu non gardé)")
        irr.noter("outil_echec", "terminal : cat /Users/jean/Documents/secret.pdf impossible")
        irr.noter("outil_echec", "Jean Dupont : bizarre")                         // préfixe hors liste blanche : pas de cause
        irr.noter("bloque", "voir : BLOQUÉ zone privée Banque Postale")
        irr.noter("latence", "3.4 s avant la première réaction (1re action, objectif < 2 s)")
        irr.noter("latence", "2.6 s avant la première réaction (1re action, objectif < 2 s)")
        irr.noter("latence_tours", "4 appels d'outils ; réflexion de l'IA 5.0 s par tour en moyenne (max 9.0 s) ; outils : voir ×2 1.0 s")
        irr.noter("mode_rapide", "cerveau rapide indisponible (reseau) : le cerveau principal reprend")
        irr.noter("ignoree", "raison : autre voix — 23 caractères — Bianca rue de Rivoli")
        irr.noter("precoce_divergente", "lancé « écris à Jean Dupont », phrase finale « écris à Bianca »")
        irr.noter("signalement", "note ça comme un problème : Banque Postale MotDePasse123")
        irr.noter("type_inconnu_avec_texte", "Jean Dupont")
        irr.noter("latence", "9.9 s avant la première réaction (1er mot, objectif < 2 s) (essai)")
        h.avancer(60)
        let res = await r.envoyerMaintenant()
        XCTAssertEqual(res, Remontee.Resultat.envoye)
        let corps = try XCTUnwrap(c.envois.first)
        let texte = String(decoding: corps, as: UTF8.self)
        for p in prives { XCTAssertFalse(texte.contains(p), "fuite : \(p) dans \(texte)") }
        XCTAssertFalse(texte.contains("detail"))
        XCTAssertFalse(texte.contains("type_inconnu"))
        // seulement les champs prévus, et des causes de la liste blanche
        let lot = try XCTUnwrap(try JSONSerialization.jsonObject(with: corps) as? [String: Any])
        XCTAssertEqual(Set(lot.keys), ["id_anonyme", "version", "puce", "macos", "evenements"])
        XCTAssertEqual(lot["version"] as? String, "0.91")
        XCTAssertEqual(lot["puce"] as? String, "apple")
        XCTAssertEqual(lot["macos"] as? Int, 15)
        let ev = try XCTUnwrap(lot["evenements"] as? [[String: Any]])
        for e in ev {
            XCTAssertTrue(Set(e.keys).isSubset(of: ["type", "n", "duree_ms", "cause"]), "\(e)")
            if let c = e["cause"] as? String {
                XCTAssertTrue(Remontee.causesPermises(e["type"] as! String).contains(c), c)
            }
        }
        func trouve(_ t: String, _ c: String?) -> [String: Any]? { ev.first { $0["type"] as? String == t && $0["cause"] as? String == c } }
        XCTAssertEqual(trouve("latence", "action")?["n"] as? Int, 2)
        XCTAssertEqual(trouve("latence", "action")?["duree_ms"] as? Int, 3000)       // médiane de 3,4 et 2,6 s
        XCTAssertEqual(trouve("latence_tours", nil)?["duree_ms"] as? Int, 5000)
        XCTAssertEqual(trouve("outil_echec", "terminal")?["n"] as? Int, 1)
        XCTAssertEqual(trouve("outil_echec", nil)?["n"] as? Int, 1)
        XCTAssertEqual(trouve("bloque", "voir")?["n"] as? Int, 1)
        XCTAssertEqual(trouve("mode_rapide", "reseau")?["n"] as? Int, 1)
        XCTAssertEqual(trouve("ignoree", "autre_voix")?["n"] as? Int, 1)
        XCTAssertEqual(trouve("abandon", "definitif")?["n"] as? Int, 1)
        XCTAssertNil(trouve("latence", "mot"), "les essais ne partent pas")
        // envoi suivant : seulement ce qui est arrivé depuis
        h.avancer(10)
        irr.noter("echo", "écho d'Orso jeté (12 caractères)")
        h.avancer(10)
        _ = await r.envoyerMaintenant()
        let second = try XCTUnwrap(try JSONSerialization.jsonObject(with: try XCTUnwrap(c.envois.last)) as? [String: Any])
        let ev2 = try XCTUnwrap(second["evenements"] as? [[String: Any]])
        XCTAssertEqual(ev2.count, 1)
        XCTAssertEqual(ev2.first?["type"] as? String, "echo")
    }

    /// Sans remontee_ok : rien ne part, aucun état n'est créé. Le retrait du consentement arrête et oublie l'identifiant.
    func testRienSansConsentement() async {
        let h = HorlogeRemontee(date("2026-12-10T10:00:00Z")), c = CaptureRemontee()
        let (irr, r) = banc(h, c)
        irr.noter("echo", "écho")
        h.avancer(60)
        let res = await r.envoyerMaintenant()
        XCTAssertEqual(res, Remontee.Resultat.nonConsentie)
        XCTAssertTrue(c.envois.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dossier.appendingPathComponent("remontee.json").path))
        // ce qui précède le consentement ne part pas
        Remontee.reglerConsentement(true, dossier: dossier, maintenant: h.maintenant)
        h.avancer(60)
        let rien = await r.envoyerMaintenant()
        XCTAssertEqual(rien, Remontee.Resultat.rien)
        XCTAssertTrue(c.envois.isEmpty)
        irr.noter("echo", "écho")
        h.avancer(1)
        Remontee.reglerConsentement(false, dossier: dossier)
        let apres = await r.envoyerMaintenant()
        XCTAssertEqual(apres, Remontee.Resultat.nonConsentie)
        XCTAssertTrue(c.envois.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dossier.appendingPathComponent("remontee_ok").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dossier.appendingPathComponent("remontee.json").path))
    }

    /// Même identifiant dans le mois, nouveau le mois suivant ; un échec réseau ne fait pas avancer la borne.
    func testRotationMensuelleEtEchec() async throws {
        let h = HorlogeRemontee(date("2026-12-30T10:00:00Z")), c = CaptureRemontee()
        let (irr, r) = banc(h, c)
        Remontee.reglerConsentement(true, dossier: dossier, maintenant: h.maintenant)
        func id(_ d: Data) throws -> String { try XCTUnwrap((try JSONSerialization.jsonObject(with: d) as? [String: Any])?["id_anonyme"] as? String) }
        h.avancer(1); irr.noter("echo", "a"); h.avancer(1)
        _ = await r.envoyerMaintenant()
        h.avancer(3600); irr.noter("echo", "b"); h.avancer(1)
        _ = await r.envoyerMaintenant()
        XCTAssertEqual(c.envois.count, 2)
        let id1 = try id(c.envois[0]), id2 = try id(c.envois[1])
        XCTAssertEqual(id1, id2)
        XCTAssertTrue(Remontee.estUUID(id1))
        h.avancer(3 * 86400)                       // janvier
        irr.noter("echo", "c"); h.avancer(1)
        c.statut = nil                             // réseau coupé
        let echec = await r.envoyerMaintenant()
        XCTAssertEqual(echec, Remontee.Resultat.echec(nil))
        c.statut = 200
        let ok = await r.envoyerMaintenant()
        XCTAssertEqual(ok, Remontee.Resultat.envoye)
        let id3 = try id(c.envois[3])
        XCTAssertNotEqual(id3, id1)
        let ev = (try JSONSerialization.jsonObject(with: c.envois[3]) as? [String: Any])?["evenements"] as? [[String: Any]]
        XCTAssertEqual(ev?.first?["n"] as? Int, 1, "l'événement de l'envoi raté repart une seule fois")
        let etat = try String(contentsOf: dossier.appendingPathComponent("remontee.json"), encoding: .utf8)
        XCTAssertTrue(etat.contains("2027-01"))
        XCTAssertTrue(etat.contains(id3))
    }

    /// La liste blanche du moteur est exactement celle du service (retours/liste_blanche.json) et couvre les outils.
    func testListeBlancheIdentiqueAuService() throws {
        let f = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("retours/liste_blanche.json")
        let j = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: f)) as? [String: Any])
        let types = try XCTUnwrap(j["types"] as? [String: [String]])
        XCTAssertEqual(types, Remontee.TYPES)
        XCTAssertEqual(Set(try XCTUnwrap(j["outils"] as? [String])), Set(Remontee.OUTILS))
        XCTAssertEqual(Set(try XCTUnwrap(j["avec_duree"] as? [String])), Remontee.AVEC_DUREE)
        XCTAssertEqual(Set(Consignes.outils.map(\.nom)), Set(Remontee.OUTILS), "un outil ajouté doit entrer dans la liste blanche")
        let sortes = ["absent", "nonConnecte", "confidentialite", "budget", "reseau", "fournisseur", "interrompu", "configuration", "indisponible"]
        XCTAssertEqual(sortes.compactMap(ErreurCerveau.Sorte.init(rawValue:)).count, sortes.count)
        XCTAssertEqual(Set(Remontee.TYPES["mode_rapide"]!), Set(sortes))
    }

    /// Les causes ne sortent jamais d'un texte libre.
    func testCausesStrictes() {
        XCTAssertNil(Remontee.cause("outil_echec", "rm -rf : nope"))
        XCTAssertNil(Remontee.cause("mode_rapide", "cerveau rapide indisponible (Jean Dupont)"))
        XCTAssertNil(Remontee.cause("correction", "non"))
        XCTAssertEqual(Remontee.cause("ignoree", "raison : bout de phrase sans suite — 3 caractères"), "fragment")
        XCTAssertEqual(Remontee.cause("voix_inscription", "inscription annulée"), "annulee")
        XCTAssertEqual(Remontee.duree("latence_coup", "résumé de la tâche : latence_coup : 3 coup(s), moyenne 2.5 s, max 4.0 s"), 2500)
        XCTAssertNil(Remontee.duree("echo", "1.0 s"))
    }
}

final class RemonteeFermetureTests: XCTestCase {
    /// À la fermeture, un réseau lent ne retient pas l'arrêt au-delà de la borne.
    func testFermetureBornee() async {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("remontee-f-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: d) }
        Remontee.reglerConsentement(true, dossier: d, maintenant: Date().addingTimeInterval(-60))
        Irritants(d).noter("echo", "écho")
        let r = Remontee(dossier: d, puce: "intel", macos: 14, envoi: { _ in
            try? await Task.sleep(nanoseconds: 5_000_000_000); return 200 })
        let debut = Date()
        await r.envoyerAvantFermeture(auPlus: 0.3)
        XCTAssertLessThan(Date().timeIntervalSince(debut), 2)
    }
}
