import XCTest
@testable import OrsoMoteur

/// De bout en bout : vrai `ServeurOrso` (sockets POSIX) + `PasserelleServeur` + `Pilote`, avec faux Mains et Cerveau.
final class PasserelleTests: XCTestCase {
    var dossier: URL!
    var mains: FauxMains!
    var bulle: FauxVoyant!
    var cerveau: FauxCerveau!
    var pilote: Pilote!
    var passerelle: PasserelleServeur!
    var serveur: ServeurOrso!
    var port: UInt16 = 0
    let jeton = String(repeating: "j", count: 40)

    func monter(cerveau c: FauxCerveau, mode: ModeConfidentialite = .cloudAutorise) async throws {
        dossier = FileManager.default.temporaryDirectory.appendingPathComponent("orso-passerelle-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dossier, withIntermediateDirectories: true)
        try Data("<html>page</html>".utf8).write(to: dossier.appendingPathComponent("page.html"))
        mains = FauxMains()
        mains.poser(FENETRE)
        bulle = FauxVoyant()
        cerveau = c
        let voyant = VoyantTelephones(bulle: bulle)
        pilote = Pilote(mains: mains, voyant: voyant, systeme: FauxSysteme(), cerveaux: FausseSource(c),
                        dossier: dossier.appendingPathComponent("donnees"), maison: dossier, executeur: FauxExecuteur())
        pilote.politique.choisirMode(mode)
        await pilote.regler(rythme: 0.001, patience: 10)
        passerelle = PasserelleServeur(pilote: pilote, voyant: voyant, jeton: jeton)
        passerelle.rythme = 0.05
        serveur = ServeurOrso(moteur: passerelle, ressources: dossier)
        port = try await serveur.demarrer(port: 0, ecouteur: EcouteurPOSIX(hote: "127.0.0.1", port: 0))
    }

    override func tearDown() async throws {
        await serveur?.arreter()
        if let d = dossier { try? FileManager.default.removeItem(at: d) }
    }

    /// Téléphone connecté et authentifié, messages d'ouverture lus.
    func telephone() async throws -> (ClientTest, [ValeurJSON]) {
        let c = try ClientTest(port: port)
        let r = try await c.ouvrirWS("/ws")
        XCTAssertEqual(r.statut, 101)
        try await c.envoyerJSON(["jeton": .texte(jeton)])
        return (c, [try await c.json(), try await c.json(), try await c.json()])
    }

    /// Lit les messages jusqu'à celui qui convient (5 s au plus).
    func jusqua(_ c: ClientTest, _ ok: @escaping @Sendable (ValeurJSON) -> Bool) async throws -> (ValeurJSON, [ValeurJSON]) {
        let r = await course(delai: 5) { () -> (ValeurJSON?, [ValeurJSON]) in
            var vus: [ValeurJSON] = []
            while let m = try? await c.json() {
                vus.append(m)
                if ok(m) { return (m, vus) }
            }
            return (nil, vus)
        }
        guard let (m0, vus) = r, let m = m0 else { XCTFail("message jamais reçu ; vus : \(r?.1 ?? [])"); throw ErreurTransport.ferme }
        return (m, vus)
    }

    func testTelephoneConsigneHistoireEnDirectEtReponse() async throws {
        let c = FauxCerveau()
        c.reponses = ["Résumé fait."]
        try await monter(cerveau: c)
        let (tel, ouverture) = try await telephone()
        defer { tel.fermer() }
        XCTAssertEqual(ouverture.map { $0["t"]?.texte }, ["histoire", "memoire", "etat"])
        let etat = ouverture[2]
        XCTAssertEqual(etat["confidentialite"], "cloud_autorise")
        XCTAssertEqual(etat["accord"], .nul)
        XCTAssertEqual(etat["ia"], .booleen(true))
        for k in ["ecrans", "points", "verrouille", "actif", "confirmer", "voix", "inscrit", "suite", "cout", "proposees"] {
            XCTAssertNotNil(etat[k], k)
        }
        try await tel.envoyerJSON(["t": "consigne", "texte": "Résume la page"])
        let (_, vus) = try await jusqua(tel) { $0["t"] == "log" && $0["qui"] == "claude" && $0["texte"] == "Résumé fait." }
        XCTAssertTrue(vus.contains { $0["t"] == "log" && $0["qui"] == "toi" && $0["texte"] == "Résume la page" })
        _ = try await jusqua(tel) { $0["t"] == "log" && $0["qui"] == "fin" }
        XCTAssertEqual(c.tours, 1)
        // l'histoire rejouée à un téléphone qui arrive ensuite
        let (tel2, o2) = try await telephone()
        defer { tel2.fermer() }
        let lignes = o2[0]["lignes"]?.tableau ?? []
        XCTAssertTrue(lignes.contains { $0["texte"] == "Résumé fait." })
        // geste du téléphone : clic au milieu de l'écran (1440 x 900)
        try await tel2.envoyerJSON(["t": "clic", "x": 0.5, "y": 0.5])
        try await attendre { !self.mains.actions.isEmpty }
        XCTAssertEqual(mains.actions.first, .clic(Point(x: 720, y: 450), bouton: "left", fois: 1, touches: nil))
    }

    func testAccordDemandePuisAccepteDepuisLeTelephone() async throws {
        let c = FauxCerveau()
        c.script = { _, o in try await appel(o, "demander_accord", ["action": "envoyer le mail à Paul"]) }
        try await monter(cerveau: c)
        let (tel, _) = try await telephone()
        defer { tel.fermer() }
        try await tel.envoyerJSON(["t": "consigne", "texte": "Envoie le mail à Paul"])
        let (e, _) = try await jusqua(tel) { $0["t"] == "etat" && !($0["accord"] ?? .nul).estNul }
        let id = try XCTUnwrap(e["accord"]?["id"]?.texte)
        XCTAssertEqual(e["accord"]?["texte"], "envoyer le mail à Paul")
        try await tel.envoyerJSON(["t": "accord", "id": .texte(id), "ok": true])
        _ = try await jusqua(tel) { $0["t"] == "log" && $0["qui"] == "claude" && $0["texte"] == "Accord donné." }
        _ = try await jusqua(tel) { $0["t"] == "etat" && ($0["accord"] ?? .nul).estNul && $0["actif"] == .booleen(false) }
    }

    func testMCPListeEtAppelDUnOutilDuPilote() async throws {
        let c = FauxCerveau()
        let feu = Feu()
        c.script = { _, _ in await feu.attendre(); return "lu" }       // l'agent travaille : la tâche est en cours
        try await monter(cerveau: c)
        let secret = try XCTUnwrap(passerelle.secretMCP)
        let http = try ClientTest(port: port)
        defer { http.fermer() }
        let auth = ["Authorization": "Bearer " + secret, "Content-Type": "application/json"]
        let refus = try await http.requete("POST", "/mcp", entetes: ["Authorization": "Bearer faux"], corps: "{}")
        XCTAssertEqual(refus.statut, 401)
        let liste = try await http.requete("POST", "/mcp", entetes: auth, corps: #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#)
        let outils = try ValeurJSON.analyser(liste.corps)["result"]?["tools"]?.tableau ?? []
        let noms = outils.compactMap { $0["name"]?.texte }
        XCTAssertEqual(Set(noms), Set(Consignes.outils.map(\.nom)))
        XCTAssertTrue(noms.contains("terminal"))
        // un outil appelé pendant la tâche s'exécute dans le Pilote (protections comprises)
        await pilote.instruction("Lis la fenêtre")
        try await attendre { c.tours == 1 }
        let appelOutil = try await http.requete("POST", "/mcp", entetes: auth,
                                                corps: #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"regarder","arguments":{}}}"#)
        XCTAssertEqual(appelOutil.entetes["Content-Type"], "text/event-stream")
        let donnees = try XCTUnwrap(appelOutil.texte.components(separatedBy: "data: ").last)
        let r = try ValeurJSON.analyser(donnees.trimmingCharacters(in: .whitespacesAndNewlines))
        XCTAssertEqual(r["result"]?["isError"], .booleen(false))
        let texte = r["result"]?["content"]?.tableau?.first?["text"]?.texte ?? ""
        XCTAssertTrue(texte.contains("Appli : Safari"), texte)
        XCTAssertTrue(texte.contains("[2] bouton « Envoyer »"), texte)
        await feu.ouvrir()
        await pilote.attendreRepos()
        // hors tâche : refusé par le Pilote
        let horsTache = try await http.requete("POST", "/mcp", entetes: auth,
                                               corps: #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"regarder","arguments":{}}}"#)
        XCTAssertTrue(horsTache.texte.contains("aucune tâche en cours"))
    }

    func testSiriVoixEtImage() async throws {
        let c = FauxCerveau("ollama:qwen", distant: nil)
        c.reponses = ["14 h 32."]
        try await monter(cerveau: c, mode: .localStrict)
        let http = try ClientTest(port: port)
        defer { http.fermer() }
        let auth = ["Authorization": "Bearer " + jeton]
        let voix = try await http.requete("POST", "/siri?voix=1", entetes: auth, corps: #"{"texte":"quelle heure est-il ?"}"#)
        XCTAssertEqual(try ValeurJSON.analyser(voix.corps)["dire"], "14 h 32.")
        let stop = try await http.requete("POST", "/siri?voix=1", entetes: auth, corps: #"{"texte":"stop"}"#)
        XCTAssertEqual(try ValeurJSON.analyser(stop.corps)["dire"], "Arrêté.")
        let rien = try await http.requete("POST", "/siri?voix=1", entetes: auth, corps: #"{"texte":"  "}"#)
        XCTAssertEqual(try ValeurJSON.analyser(rien.corps)["dire"], "Je n'ai rien entendu.")
        let image = try await http.requete("POST", "/siri", entetes: auth, corps: #"{"texte":"ouvre Safari"}"#)
        XCTAssertEqual(image.entetes["Content-Type"], "image/jpeg")
        XCTAssertEqual([UInt8](image.corps), [0xFF, 0xD8, 0xFF])
        XCTAssertEqual(mains.ouverts, ["safari"])
    }

    func testAppOrsoSansOreille() async throws {
        try await monter(cerveau: FauxCerveau())
        let http = try ClientTest(port: port)
        defer { http.fermer() }
        let auth = ["Authorization": "Bearer " + jeton]
        let e = try await http.requete("POST", "/entendu", entetes: auth, corps: #"{"texte":"Orso ouvre Mail"}"#)
        XCTAssertEqual(try ValeurJSON.analyser(e.corps), ["ok": false])
        let s = try await http.requete("POST", "/session", entetes: auth, corps: #"{"quoi":"ouvrir"}"#)
        XCTAssertEqual(try ValeurJSON.analyser(s.corps), ["session": false])
        XCTAssertEqual(PasserelleServeur.echantillons(Data([0x00, 0x80, 0xFF, 0x7F])), [-1, Float(32767) / 32768])
    }
}
