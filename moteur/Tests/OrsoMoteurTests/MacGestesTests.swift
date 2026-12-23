import XCTest
@testable import OrsoMoteur

/// Gestes sans la souris de l'utilisateur, sous-menu « Cerveau », flux d'écran vers la page iPhone.
final class MacGestesTests: XCTestCase {
    func testVraieSourisSeulementEnDernierRecours() {
        XCTAssertNil(refusSourisGlobale(permise: true, appliDevant: true, pointVisible: true))
        XCTAssertNotNil(refusSourisGlobale(permise: false, appliDevant: true, pointVisible: true))
        // l'appli n'est pas devant : un vrai clic l'activerait et changerait ta fenêtre → refus
        XCTAssertTrue(refusSourisGlobale(permise: true, appliDevant: false, pointVisible: true)!.contains("je ne prends pas ton écran"))
        XCTAssertTrue(refusSourisGlobale(permise: true, appliDevant: true, pointVisible: false)!.contains("couvre"))
        XCTAssertEqual(CALME_SOURIS_GLOBALE, 1)
    }

    /// Glisser envoyé à l'appli : relu jusqu'à 1,5 s, jamais rejoué avec la vraie souris.
    func testGlisserRelitSansRejouer() {
        var lectures = 0, dormi = 0.0
        // l'effet apparaît à la 3e relecture : vu, on s'arrête là
        var e = attendreEffetGlisser(avant: "A", lire: { lectures += 1; return lectures >= 3 ? "B" : "A" }, dormir: { dormi += $0 })
        XCTAssertEqual(e, .vu); XCTAssertEqual(lectures, 3); XCTAssertEqual(dormi, 0.45, accuracy: 1e-9)
        // rien ne change : relu pendant 1,5 s (10 fois), puis incertain
        lectures = 0; dormi = 0
        e = attendreEffetGlisser(avant: "A", lire: { lectures += 1; return "A" }, dormir: { dormi += $0 })
        XCTAssertEqual(e, .incertain); XCTAssertEqual(lectures, 10); XCTAssertEqual(dormi, ATTENTE_EFFET_GLISSER, accuracy: 1e-9)
        XCTAssertTrue(messageGlisser(.incertain).contains("effet incertain : relis l'écran avant de recommencer"))
        XCTAssertTrue(messageGlisser(.incertain).contains("souris: true"))
        // l'appli n'expose rien
        XCTAssertEqual(attendreEffetGlisser(avant: "", lire: { "" }, dormir: { _ in }), .invisible)
        // arrêt demandé pendant l'attente : l'erreur remonte
        struct Stop: Error {}
        XCTAssertThrowsError(try attendreEffetGlisser(avant: "A", lire: { "A" }, dormir: { _ in throw Stop() }))
        XCTAssertTrue(GLISSER_SOURIS_NECESSAIRE.contains("rien n'a été fait"))
        XCTAssertEqual(decrire(.glisser(de: Point(x: 0, y: 0), vers: Point(x: 1, y: 1))), "glisser")
        XCTAssertEqual(decrire(.glisser(de: Point(x: 0, y: 0), vers: Point(x: 1, y: 1), souris: true)), "glisser avec la vraie souris")
    }

    func testUtilisateurRepriseSouris() {
        XCTAssertFalse(utilisateurAReprisLaSouris(position: Point(x: 100, y: 100), posee: nil))
        XCTAssertFalse(utilisateurAReprisLaSouris(position: Point(x: 101, y: 102), posee: Point(x: 100, y: 100)))
        XCTAssertTrue(utilisateurAReprisLaSouris(position: Point(x: 120, y: 100), posee: Point(x: 100, y: 100)))
    }

    func testCurseurEtDefilementParAccessibilite() {
        let h = Rectangle(x: 100, y: 0, l: 200, h: 20)
        XCTAssertEqual(valeurCurseur(minimum: 0, maximum: 100, cadre: h, point: Point(x: 150, y: 10)), 25, accuracy: 1e-9)
        XCTAssertEqual(valeurCurseur(minimum: 0, maximum: 100, cadre: h, point: Point(x: 900, y: 10)), 100)
        let v = Rectangle(x: 0, y: 0, l: 20, h: 200)          // vertical : le haut vaut le maximum
        XCTAssertEqual(valeurCurseur(minimum: 0, maximum: 1, cadre: v, point: Point(x: 10, y: 50)), 0.75, accuracy: 1e-9)
        XCTAssertEqual(valeurDefilement(0.5, lignes: -5, contenu: 1400, visible: 400), 0.7, accuracy: 1e-9)   // vers le bas
        XCTAssertEqual(valeurDefilement(0.1, lignes: 10, contenu: 1400, visible: 400), 0)
    }

    func testPositionRelative() {
        let e = Rectangle(x: 0, y: 0, l: 1000, h: 500)
        XCTAssertTrue(positionRelative(Point(x: 250, y: 125), ecran: e)! == (0.25, 0.25))
        XCTAssertNil(positionRelative(Point(x: 1200, y: 10), ecran: e))
        XCTAssertNil(positionRelative(Point(x: 10, y: 10), ecran: Rectangle(x: 0, y: 0, l: 0, h: 0)))
    }

    func testPointeurNeSEnvoieQueSIlBouge() {
        let boite = CasePoint(Point(x: 500, y: 250))
        let d = DiffuseurPointeur(position: { boite.valeur }, ecran: { Rectangle(x: 0, y: 0, l: 1000, h: 500) })
        XCTAssertEqual(d.messageSouris(), ["t": "souris", "x": 0.5, "y": 0.5])
        XCTAssertNil(d.messageSouris())
        boite.valeur = Point(x: 3000, y: 10)
        XCTAssertEqual(d.messageSouris(), ["t": "souris", "x": -1, "y": -1])
    }

    // MARK: Cerveau

    func testCerveauActuelEtOrdre() {
        let e = [EtatCerveau(identifiant: "claude-code", nom: "Claude Code", destinataire: "envoyé à anthropic", autorise: "", disponible: false),
                 EtatCerveau(identifiant: "ollama:qwen", nom: "Qwen", destinataire: "reste sur le Mac", autorise: "", disponible: true),
                 EtatCerveau(identifiant: "apple", nom: "Apple", destinataire: "reste sur le Mac", autorise: "", disponible: true)]
        XCTAssertEqual(cerveauActuel(ordre: ["claude-code", "apple"], etats: e), "apple")      // le préféré indisponible est sauté
        XCTAssertEqual(cerveauActuel(ordre: [], etats: e), "ollama:qwen")
        XCTAssertNil(cerveauActuel(ordre: [], etats: [e[0]]))
        XCTAssertEqual(ordreApresChoix("apple", ordre: ["claude-code", "apple", "codex"]), ["apple", "claude-code", "codex"])
    }

    func testChoixParRouteurGardeLesAutresReglages() async throws {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("orso-cerveau-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: d) }
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        try Data(#"{"apple": false, "ordre": ["claude-code"], "plafond_usd": 5}"#.utf8).write(to: d.appendingPathComponent("cerveaux.json"))
        let r = RouteurCerveaux([EntreeRouteur(FauxCerveau("claude-code"), cout: .abonnement),
                                 EntreeRouteur(FauxCerveau("ollama:qwen", distant: nil), cout: .gratuit),
                                 EntreeRouteur(FauxCerveau("lmstudio:x", distant: nil), cout: .gratuit)],
                                ordre: ["claude-code"], politique: PolitiqueLocaleStricte())
        let choix = ChoixParRouteur(routeur: r, dossier: d)
        var liste = await choix.cerveaux()
        XCTAssertEqual(liste.map(\.identifiant), ["claude-code", "ollama:qwen", "lmstudio:x"])
        XCTAssertEqual(liste.filter(\.actuel).map(\.identifiant), ["ollama:qwen"])           // Local strict : Claude grisé
        XCTAssertEqual(liste[0].titre, "claude-code (indisponible)")
        let nom = await choix.choisir("lmstudio:x")
        XCTAssertEqual(nom.map { $0.contains("lmstudio:x") }, true)
        liste = await choix.cerveaux()
        XCTAssertEqual(liste.filter(\.actuel).map(\.identifiant), ["lmstudio:x"])
        let nom2 = await choix.choisir("inconnu")
        XCTAssertNil(nom2)
        let j = try JSONSerialization.jsonObject(with: Data(contentsOf: d.appendingPathComponent("cerveaux.json"))) as! [String: Any]
        XCTAssertEqual(j["ordre"] as? [String], ["claude-code"])     // l'ordre n'est plus touché : le choix passe par « choisi »
        let choisi = await r.choisi
        XCTAssertEqual(choisi, "lmstudio:x")
        XCTAssertEqual(j["apple"] as? Bool, false)
        XCTAssertEqual(j["plafond_usd"] as? Double, 5)
        // le routeur choisit bien celui-là pour une tâche
        let c = await r.cerveauPour(tache: "bonjour")
        XCTAssertEqual(c?.identifiant, "lmstudio:x")
    }
}

final class CasePoint: @unchecked Sendable {
    private let v = NSLock()
    private var p: Point
    init(_ p: Point) { self.p = p }
    var valeur: Point { get { v.withLock { p } } set { v.withLock { p = newValue } } }
}

// MARK: - flux d'écran : la vraie page iPhone (app/page.html) servie par le serveur Swift reçoit les images

final class ImageTest: ImageEcran, @unchecked Sendable {
    let largeur = 2880, hauteur = 1800
}

/// Filmeur qui rend un flux H.264 Annex B factice : image entière d'abord (SPS, PPS, IDR), puis dépendantes.
final class FilmeurAnnexB: Filmeur, @unchecked Sendable {
    let v = NSLock()
    var premiere = true
    var oublis = 0
    var commandes: [CommandeImage] = []
    func fabriquer(_ image: any ImageEcran, _ c: CommandeImage) async throws -> (GenreImage, Data) {
        v.withLock { commandes.append(c) }
        if c.h264 {
            let cle = v.withLock { () -> Bool in let k = premiere || c.cle; premiere = false; return k }
            let avcc = cle ? Data([0, 0, 0, 2, 0x67, 0x42, 0, 0, 0, 1, 0x68, 0, 0, 0, 2, 0x65, 0x88]) : Data([0, 0, 0, 2, 0x41, 0x9A])
            return (cle ? .cle : .suite, annexB(avcc: avcc))
        }
        return (.jpeg, Data([0xFF, 0xD8, 0xFF, 0xD9]))
    }
    func oublierEncodeur() async { v.withLock { oublis += 1; premiere = true } }
}

final class SourceEcranTest: SourceEcran, @unchecked Sendable {
    let image = ImageTest()
    let filmeur = FilmeurAnnexB()
    let ici = CasePoint(Point(x: 720, y: 450))
    lazy var pointeur = DiffuseurPointeur(position: { [ici] in ici.valeur }, ecran: { Rectangle(x: 0, y: 0, l: 1440, h: 900) })
    var version = 1
    func imageCourante() -> (version: Int, image: (any ImageEcran)?) { (version, image) }
    func nouveauFilmeur() -> (any Filmeur)? { filmeur }
    var ecrans: Int { 1 }
    var points: Double { 900 }
    var verrouille: Bool { false }
    func demarrer(telephones: Telephones) async { pointeur.demarrer(telephones, rythme: 0.02) }
}

final class FluxPageIPhoneTests: XCTestCase {
    var dossier: URL!
    var serveur: ServeurOrso!
    var source: SourceEcranTest!
    var port: UInt16 = 0
    let jeton = String(repeating: "k", count: 40)

    /// La page livrée dans l'app (scripts/construire.sh la copie depuis app/page.html).
    static var page: String {
        let ici = URL(fileURLWithPath: #filePath)
        let f = ici.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("app/page.html")
        return (try? String(contentsOf: f, encoding: .utf8)) ?? ""
    }

    override func setUp() async throws {
        dossier = FileManager.default.temporaryDirectory.appendingPathComponent("orso-flux-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dossier, withIntermediateDirectories: true)
        try Data(FluxPageIPhoneTests.page.utf8).write(to: dossier.appendingPathComponent("page.html"))
        let mains = FauxMains()
        mains.poser(FENETRE)
        let voyant = VoyantTelephones(bulle: FauxVoyant())
        let pilote = Pilote(mains: mains, voyant: voyant, systeme: FauxSysteme(), cerveaux: FausseSource(nil),
                            dossier: dossier.appendingPathComponent("donnees"), maison: dossier, executeur: FauxExecuteur())
        source = SourceEcranTest()
        let passerelle = PasserelleServeur(pilote: pilote, voyant: voyant, jeton: jeton, ecran: source)
        serveur = ServeurOrso(moteur: passerelle, ressources: dossier)
        port = try await serveur.demarrer(port: 0, ecouteur: EcouteurPOSIX(hote: "127.0.0.1", port: 0))
    }

    override func tearDown() async throws {
        await serveur?.arreter()
        try? FileManager.default.removeItem(at: dossier)
    }

    /// Ce que fait `image(b)` dans page.html : genre (octet 0), numéro (1-4), zone (5-12, sur 65535), données après 13.
    func lireEntete(_ d: Data) -> (genre: UInt8, n: UInt32, zone: [Double], corps: Data) {
        let o = [UInt8](d)
        let n = UInt32(o[1]) << 24 | UInt32(o[2]) << 16 | UInt32(o[3]) << 8 | UInt32(o[4])
        let z = [5, 7, 9, 11].map { Double(UInt16(o[$0]) << 8 | UInt16(o[$0 + 1])) / 65535 }
        return (o[0], n, z, Data(o[13...]))
    }

    func image(_ c: ClientTest) async throws -> Trame {
        let r = await course(delai: 5) { () -> Trame? in
            while let t = try? await c.trame() { if t.op == .binaire { return t } }
            return nil
        }
        guard let t = r ?? nil else { XCTFail("aucune image reçue"); throw ErreurTransport.ferme }
        return t
    }

    func testPageLivreeAttendCeProtocole() {
        let p = FluxPageIPhoneTests.page
        XCTAssertFalse(p.isEmpty, "app/page.html introuvable")
        // ce que le serveur Swift sert et lit : mêmes routes et messages que l'ancien moteur
        for attendu in ["'/ws'", "binaryType='arraybuffer'", "JSON.stringify({jeton})", "t:'vue'", "zone:z", "px:[", "h264}",
                        "\"t\":\"vu\"", "env({t:'cle'})", "getUint8(0)", "getUint32(1)", "new Uint8Array(b,13)",
                        "avc1.42E032", "d.t==='souris'", "d.t==='cible'"] {
            XCTAssertTrue(p.contains(attendu), "page.html : « \(attendu) » absent, le serveur Swift ne correspond plus à la page")
        }
    }

    func testLaPageRecoitLesImagesJPEGPuisH264() async throws {
        let c = try ClientTest(port: port)
        defer { c.fermer() }
        let r = try await c.requete("GET", "/")
        XCTAssertEqual(r.statut, 200)
        XCTAssertTrue(r.texte.contains("avc1.42E032"))               // c'est bien la page iPhone qui est servie
        let ws = try await c.ouvrirWS("/ws")
        XCTAssertEqual(ws.statut, 101)
        try await c.envoyerJSON(["jeton": .texte(jeton)])
        // JPEG d'abord (téléphone sans décodeur vidéo)
        try await c.envoyerJSON(["t": "vue", "zone": [0, 0, 1, 1], "px": [1170, 2532], "h264": false])
        var e = lireEntete(try await image(c).charge)
        XCTAssertEqual(e.genre, 0)
        XCTAssertEqual(e.n, 1)
        XCTAssertEqual(e.zone, [0, 0, 1, 1])
        XCTAssertEqual(e.corps, Data([0xFF, 0xD8, 0xFF, 0xD9]))
        try await c.envoyerJSON(["t": "vu", "n": 1])
        // passage en H.264 : l'encodeur est oublié et la première image est entière, en Annex B
        try await c.envoyerJSON(["t": "vue", "zone": [0.5, 0.5, 1, 1], "px": [1170, 2532], "h264": true])
        e = lireEntete(try await image(c).charge)
        XCTAssertEqual(e.genre, 2)
        XCTAssertEqual(Array(e.corps.prefix(5)), [0, 0, 0, 1, 0x67])
        for (a, b) in zip(e.zone, [0.5, 0.5, 1, 1]) { XCTAssertEqual(a, b, accuracy: 1e-4) }
        XCTAssertGreaterThanOrEqual(source.filmeur.v.withLock { source.filmeur.oublis }, 1)
        let cmd = source.filmeur.v.withLock { source.filmeur.commandes.last! }
        XCTAssertEqual([cmd.x, cmd.y, cmd.largeur, cmd.hauteur], [1440, 900, 1440, 900])   // le morceau regardé, en vrais pixels
        XCTAssertTrue(cmd.sortieLargeur % 2 == 0 && cmd.sortieHauteur % 2 == 0)
        try await c.envoyerJSON(["t": "vu", "n": .nombre(Double(e.n))])
        // le décodeur du téléphone redemande une image entière
        try await c.envoyerJSON(["t": "cle"])
        e = lireEntete(try await image(c).charge)
        XCTAssertEqual(e.genre, 2)
        // le pointeur de l'utilisateur est montré sur l'image, dès qu'il bouge
        source.ici.valeur = Point(x: 360, y: 225)
        let s = await course(delai: 5) { () -> ValeurJSON? in
            while let m = try? await c.json() { if m["t"] == "souris" { return m } }
            return nil
        }
        XCTAssertEqual(s ?? nil, ["t": "souris", "x": 0.25, "y": 0.25])
        // là où Orso va cliquer : repère sur l'image (message « cible »)
        source.pointeur.cible(Point(x: 1080, y: 450))
        let k = await course(delai: 5) { () -> ValeurJSON? in
            while let m = try? await c.json() { if m["t"] == "cible" { return m } }
            return nil
        }
        XCTAssertEqual(k ?? nil, ["t": "cible", "nouveau": true, "x": 0.75, "y": 0.5])
    }
}
