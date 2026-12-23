import XCTest
@testable import OrsoMoteur

// Audit visuel (remarques de l'utilisateur sur la 0.91) : curseur qui saute de gauche à droite, orbe dans un
// carré, bulles coupées ou mal cadrées, carte qui recopie sa phrase. Logique de Mac/AffichageLogique.swift et
// captures d'audit (canal d'essai, remarque sur l'affichage).

final class AuditVisuelTests: XCTestCase {

    // MARK: étiquette du curseur : toujours du même côté, bascule seulement au bord, avec hystérésis

    func testEtiquetteADroiteParDefautEtAGaucheSeulementAuBordDroit() {
        var p = PlacementEtiquette()
        XCTAssertEqual(p.placer(x: 720, largeur: 60, minX: 0, maxX: 1440), .droite)        // centre
        XCTAssertEqual(p.placer(x: 30, largeur: 60, minX: 0, maxX: 1440), .droite)         // bord gauche : reste à droite
        XCTAssertEqual(p.placer(x: 1340, largeur: 60, minX: 0, maxX: 1440), .droite)       // tient encore à droite
        XCTAssertEqual(p.placer(x: 1400, largeur: 60, minX: 0, maxX: 1440), .gauche)       // sortirait de l'écran
    }

    func testEtiquetteNeFaitJamaisDAllerRetourPresDuBord() {
        var p = PlacementEtiquette()
        var bascules = 0
        var avant = p.cote
        // il clique alternativement près du bord droit et un peu plus loin (toujours dans la moitié droite)
        for x in [720.0, 1410, 1250, 1420, 1100, 1430, 900, 1415, 760] {
            let c = p.placer(x: x, largeur: 60, minX: 0, maxX: 1440)
            if c != avant { bascules += 1 }
            avant = c
        }
        XCTAssertEqual(bascules, 1, "une seule bascule (au bord droit), jamais de retour tant qu'il reste à droite")
        XCTAssertEqual(p.cote, .gauche)
        // revenu dans la moitié gauche : de nouveau à droite, et il y reste
        XCTAssertEqual(p.placer(x: 700, largeur: 60, minX: 0, maxX: 1440), .droite)
        XCTAssertEqual(p.placer(x: 1300, largeur: 60, minX: 0, maxX: 1440), .droite)
    }

    func testEtiquetteASautDuBordDroitAuBordGaucheRevientADroite() {
        var p = PlacementEtiquette(cote: .gauche)
        XCTAssertEqual(p.placer(x: 10, largeur: 60, minX: 0, maxX: 1440), .droite)         // à gauche elle sortirait
        // deuxième écran à droite du premier : mêmes règles dans ses bornes
        var q = PlacementEtiquette()
        XCTAssertEqual(q.placer(x: 2860, largeur: 60, minX: 1440, maxX: 2880), .gauche)
        XCTAssertEqual(q.placer(x: 2000, largeur: 60, minX: 1440, maxX: 2880), .droite)
    }

    func testDecalageDeLEtiquette() {
        XCTAssertEqual(PlacementEtiquette.decalage(.droite, largeur: 50), 21)
        XCTAssertEqual(PlacementEtiquette.decalage(.gauche, largeur: 50), -71)
    }

    // MARK: gabarit de la bulle : la fenêtre a la taille exacte du dessin

    func testCarteCourteTailleExacte() {
        let d = GabaritBulle.disposer([.init(hauteur: 21, largeurLigne: 104)], largeurTexte: 380, orbe: false, hauteurMax: 500)
        XCTAssertEqual(d.blocs, [GabaritBulle.Bloc(hauteurTexte: 21, defile: false, hauteur: 43)])
        XCTAssertEqual(d.largeurTexte, 104)               // une ligne : la carte épouse le texte
        XCTAssertEqual(d.largeurCarte, 14 + 20 + 10 + 104 + 14)
        XCTAssertEqual(d.largeur, 20 + 162 + 20)
        XCTAssertEqual(d.hauteur, 20 + 43 + 20)
    }

    func testOrbeSeuleCarreeTransparenteEtHaloToujoursDansSonCadre() {
        let d = GabaritBulle.disposer([], largeurTexte: 0, orbe: true, hauteurMax: 500)
        XCTAssertEqual(d.largeur, GabaritBulle.cadreOrbe + 2 * GabaritBulle.marge)
        XCTAssertEqual(d.hauteur, GabaritBulle.cadreOrbe + 2 * GabaritBulle.marge)
        for n in stride(from: -0.5, through: 1.5, by: 0.05) {
            XCTAssertLessThanOrEqual(GabaritBulle.halo(niveau: n), GabaritBulle.cadreOrbe, "halo rogné à niveau \(n)")
            XCTAssertGreaterThan(GabaritBulle.halo(niveau: n), GabaritBulle.orbe)
        }
        XCTAssertEqual(GabaritBulle.disposer([], largeurTexte: 0, orbe: false, hauteurMax: 500), .vide)
    }

    func testLongueReponseDefileSansDepasserSeptanteCentEtBarreAPart() {
        let ecran = 743.0
        let hMax = GabaritBulle.hauteurTexteMax(ecran: ecran)
        let d = GabaritBulle.disposer([.init(hauteur: 2400, largeurLigne: 30000)], largeurTexte: 520, orbe: false, hauteurMax: hMax)
        XCTAssertTrue(d.blocs[0].defile)
        XCTAssertEqual(d.blocs[0].hauteurTexte, hMax)
        XCTAssertLessThanOrEqual(d.hauteur, (ecran * 0.7).rounded(.down))
        XCTAssertEqual(d.largeurCarte, 28 + 20 + 10 + 520 + GabaritBulle.barre, "place réservée à la barre de défilement")
    }

    func testCartesEmpileesMemeLargeurJamaisCoupeesEtDansLEcran() {
        let ecran = 900.0
        let hMax = GabaritBulle.hauteurTexteMax(ecran: ecran)
        // action courte, réponse moyenne, info longue, avec l'orbe au-dessus
        let mesures: [GabaritBulle.Mesure] = [.init(hauteur: 21, largeurLigne: 210), .init(hauteur: 190, largeurLigne: 4000),
                                              .init(hauteur: 1800, largeurLigne: 20000)]
        let d = GabaritBulle.disposer(mesures, largeurTexte: 520, orbe: true, hauteurMax: hMax)
        XCTAssertEqual(d.blocs.count, 3)
        XCTAssertEqual(d.largeurTexte, 520)
        for (m, b) in zip(mesures, d.blocs) where !b.defile {
            XCTAssertEqual(b.hauteurTexte, m.hauteur, "un texte qui ne défile pas a toute sa hauteur")
            XCTAssertGreaterThanOrEqual(b.hauteur, m.hauteur + 2 * GabaritBulle.interieurV)
        }
        XCTAssertTrue(d.blocs[2].defile)
        let somme = d.blocs.map(\.hauteur).reduce(0, +)
        XCTAssertEqual(d.hauteur, 2 * GabaritBulle.marge + GabaritBulle.cadreOrbe + somme + 3 * GabaritBulle.espacement)
        XCTAssertLessThanOrEqual(d.hauteur, (ecran * 0.7).rounded(.down) + 3)
    }

    func testEpingleElargitToutesLesCartes() {
        let sans = GabaritBulle.disposer([.init(hauteur: 21, largeurLigne: 100)], largeurTexte: 380, orbe: false, hauteurMax: 500)
        let avec = GabaritBulle.disposer([.init(hauteur: 21, largeurLigne: 100)], largeurTexte: 380, orbe: false, hauteurMax: 500, epingle: true)
        XCTAssertEqual(avec.largeurCarte - sans.largeurCarte, GabaritBulle.epingle)
    }

    func testLargeurDuTexteSelonLaLongueur() {
        XCTAssertEqual(GabaritBulle.largeurTexte(caracteres: 20), 380)
        XCTAssertEqual(GabaritBulle.largeurTexte(caracteres: 400), 440)
        XCTAssertEqual(GabaritBulle.largeurTexte(caracteres: 3000), 520)
    }

    // MARK: place de la bulle : le bord extérieur ne bouge plus d'une réponse à l'autre

    func testAncrageADroiteGardeLeBordDroitQuandLaLargeurChange() {
        let ecran = (x: 0.0, y: 0.0, l: 1440.0, h: 875.0)
        let a = AncrageBulle.parDefaut(maxX: 1440, maxY: 875)
        let etroite = a.cadre(240, 90, ecran: ecran)
        let large = a.cadre(600, 300, ecran: ecran)
        XCTAssertEqual(etroite.x + etroite.l, large.x + large.l, "bord droit immobile")
        XCTAssertEqual(etroite.y + etroite.h, large.y + large.h, "haut immobile")
        // la pile visible (fenêtre moins la marge des ombres) reste dans l'écran, à 10 points du bord droit
        XCTAssertEqual(1440 - (large.x + large.l - GabaritBulle.marge), GabaritBulle.marge - AncrageBulle.debordX)
    }

    func testAncrageAGaucheApresUnGlisserEtTableau() {
        let a = AncrageBulle.depuis(cadre: 100, 300, 300, 200, ecranMinX: 0, ecranMaxX: 1440)
        XCTAssertFalse(a.aDroite)
        let c1 = a.cadre(300, 200, ecran: (x: 0, y: 0, l: 1440, h: 875)), c2 = a.cadre(560, 400, ecran: (x: 0, y: 0, l: 1440, h: 875))
        XCTAssertEqual(c1.x, c2.x, "bord gauche immobile")
        let b = AncrageBulle.depuis(cadre: 1000, 300, 300, 200, ecranMinX: 0, ecranMaxX: 1440)
        XCTAssertTrue(b.aDroite)
        XCTAssertEqual(b.x, 1300)
        XCTAssertEqual(AncrageBulle.depuis(tableau: b.tableau), b)
        XCTAssertNil(AncrageBulle.depuis(tableau: [1, 2]))
        // une pile plus grande que l'écran est ramenée dedans
        let geant = b.cadre(3000, 3000, ecran: (x: 0, y: 0, l: 1440, h: 875))
        XCTAssertLessThanOrEqual(geant.l, 1440 + 2 * AncrageBulle.debordX)
        XCTAssertGreaterThanOrEqual(geant.x, -AncrageBulle.debordX)
    }

    // MARK: cartes : plus jamais ta phrase recopiée

    func testTaPhraseNEstJamaisUneCarte() {
        var p = PileBulle()
        p.recevoir(["etat": "ecoute"])
        XCTAssertTrue(p.orbe)
        XCTAssertTrue(p.cartes.isEmpty)
        let ajoutees = p.recevoir(["etat": "reflechit", "texte": "Ouvre Safari et va sur la météo", "sorte": "toi"])
        XCTAssertTrue(ajoutees.isEmpty)
        XCTAssertTrue(p.cartes.isEmpty, "ta phrase n'est pas recopiée")
        XCTAssertEqual(p.vivant, "")
        XCTAssertTrue(p.orbe, "l'orbe montre qu'il réfléchit")
        p.recevoir(["bulle": "Ouvre Safari", "qui": "toi"])
        XCTAssertTrue(p.cartes.isEmpty)
        XCTAssertFalse(p.resume.textes.contains { $0.contains("Safari") })
    }

    func testNouvelleDemandeRangeLesReponsesEtLaMemeReponsePeutRevenir() {
        var p = PileBulle()
        p.recevoir(["bulle": "Firefox ouvert.", "qui": "claude"])
        p.gardee = true
        XCTAssertEqual(p.cartes.map(\.sorte), [.reponse])
        p.recevoir(["etat": "reflechit", "texte": "rouvre Firefox", "sorte": "toi"])
        XCTAssertTrue(p.cartes.isEmpty)
        XCTAssertFalse(p.gardee)
        let encore = p.recevoir(["bulle": "Firefox ouvert.", "qui": "claude"])
        XCTAssertEqual(encore.count, 1, "même réponse à une nouvelle demande : affichée")
        XCTAssertTrue(p.recevoir(["bulle": "Firefox ouvert.", "qui": "claude"]).isEmpty, "pas deux fois d'affilée")
    }

    func testActionRemplaceeEtTroisCartesAuPlus() {
        var p = PileBulle()
        p.recevoir(["etat": "agit", "texte": "J'ouvre Mail"])
        p.recevoir(["etat": "agit", "texte": "Je clique sur Envoyer"])
        XCTAssertEqual(p.cartes.map(\.texte), ["Je clique sur Envoyer"])
        for i in 1...4 { p.recevoir(["bulle": "Réponse \(i)", "qui": i % 2 == 0 ? "systeme" : "claude"]) }
        XCTAssertEqual(p.cartes.count, PileBulle.MAX_CARTES)
        XCTAssertEqual(p.cartes.last?.texte, "Réponse 4")
        XCTAssertEqual(p.cartes.last?.sorte, .systeme)
    }

    func testEtatsDeLOrbeEtCarteDAccord() {
        var p = PileBulle()
        p.recevoir(["etat": "accord", "texte": ""])
        XCTAssertEqual(p.vivant, "J'attends ton feu vert")
        XCTAssertTrue(p.orbe)
        p.recevoir(["etat": "reflechit", "texte": "Oui ?", "sorte": "pense"])
        XCTAssertEqual(p.vivant, "Oui ?")
        p.recevoir(["etat": "inconnu"])
        XCTAssertEqual(p.etat, "repos")
        XCTAssertFalse(p.orbe)
        XCTAssertFalse(p.visible)
    }

    func testRetirerEtViderPermettentDeReafficher() {
        var p = PileBulle()
        let c = p.recevoir(["bulle": "Fait.", "qui": "claude"])[0]
        XCTAssertEqual(PileBulle.duree(c), BulleAffichee.duree(caracteres: 5))
        p.retirer(c.id)
        XCTAssertTrue(p.cartes.isEmpty)
        XCTAssertEqual(p.recevoir(["bulle": "Fait.", "qui": "claude"]).count, 1)
        p.viderCartes()
        XCTAssertTrue(p.cartes.isEmpty)
        XCTAssertEqual(p.recevoir(["bulle": "Fait.", "qui": "claude"]).count, 1)
        XCTAssertEqual(PileBulle.duree(CarteBulle(sorte: .action, texte: "x")), 6)
    }

    // MARK: captures d'audit

    func temporaire() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("orso-audit-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    func droits(_ u: URL) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: u.path))?[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    func testCapturesDAuditPriveesEtVingtAuPlus() throws {
        let racine = try temporaire()
        let d = AuditVisuel.dossier(racine)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var premiers: [URL] = []
        for i in 0..<25 {
            let f = try AuditVisuel.enregistrer(Data([0x89, 0x50, UInt8(i)]), dans: d, maintenant: t0.addingTimeInterval(Double(i)))
            if i < 5 { premiers.append(f) }
            XCTAssertEqual(droits(f), 0o600)
        }
        XCTAssertEqual(droits(d), 0o700)
        let restes = AuditVisuel.captures(d)
        XCTAssertEqual(restes.count, AuditVisuel.MAX_FICHIERS)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: d.path).count, 20, "20 fichiers au plus dans le dossier")
        for f in premiers { XCTAssertFalse(FileManager.default.fileExists(atPath: f.path), "les plus anciennes partent") }
        // même milliseconde : pas d'écrasement
        let a = try AuditVisuel.enregistrer(Data([1]), dans: d, maintenant: t0.addingTimeInterval(100))
        let b = try AuditVisuel.enregistrer(Data([2]), dans: d, maintenant: t0.addingTimeInterval(100))
        XCTAssertNotEqual(a, b)
        // au bout de 7 jours, tout part
        try AuditVisuel.enregistrer(Data([3]), dans: d, maintenant: t0.addingTimeInterval(8 * 24 * 3600))
        XCTAssertEqual(AuditVisuel.captures(d).count, 1)
        AuditVisuel.toutEffacer(racine)
        XCTAssertFalse(FileManager.default.fileExists(atPath: d.path))
    }

    func testPlainteSurLAffichageReconnue() {
        for phrase in ["Tes bulles elles sont coupées, mal cadrées, c'est très bizarre",
                       "ta orbe qui est très rectangulaire carrée autour de ton rond",
                       "c'est toujours bizarre où tu es placé au niveau du curseur qui change à gauche, à droite",
                       "ta bulle ne marche pas", "le curseur saute dans tous les sens"] {
            XCTAssertTrue(Pilote.plainteAffichage(simplifier(phrase)), phrase)
        }
        for phrase in ["ouvre Safari", "cache la bulle", "coupe le son", "lis-moi ta bulle", "mets une carte de vœux sur le bureau"] {
            XCTAssertFalse(Pilote.plainteAffichage(simplifier(phrase)), phrase)
        }
    }

    static let fausseCapture = CaptureAudit(png: Data([0x89, 0x50, 0x4E, 0x47]), largeur: 4, hauteur: 2, echelle: 2,
                                            cadres: [CadreAudit(nom: "bulle", x: 1200, y: 30, l: 240, h: 90, niveau: 25)],
                                            zone: Rectangle(x: 1176, y: 6, l: 288, h: 138))

    func testRemarqueSurLAffichageCaptureLesFenetresDOrsoAvantDeChangerLaBulle() async throws {
        let b = await Banc(cerveau: FauxCerveau(), mode: .cloudAutorise)
        b.systeme.captureRendue = AuditVisuelTests.fausseCapture
        final class Boite: @unchecked Sendable { var annonces: [Annonce] = [] }
        let vu = Boite()
        let voyant = b.voyant
        b.systeme.auMomentDeLaCapture = { vu.annonces = voyant.annonces }
        let phrase = "Tes bulles elles sont coupées, mal cadrées"
        await b.pilote.instruction(phrase)
        await b.pilote.attendreRepos()
        XCTAssertEqual(b.systeme.capturesDemandees, [false], "les fenêtres d'Orso seules, jamais l'écran entier")
        XCTAssertFalse(vu.annonces.contains(.toi(phrase)), "capturée AVANT que ta phrase ne change la bulle")
        let captures = AuditVisuel.captures(AuditVisuel.dossier(b.dossier))
        XCTAssertEqual(captures.count, 1)
        XCTAssertEqual(droits(captures[0]), 0o600)
        let lignes = b.pilote.irritants.lire().filter { $0["type"] as? String == "capture_audit" }
        XCTAssertEqual(lignes.count, 1)
        XCTAssertTrue((lignes.first?["detail"] as? String ?? "").contains("bulle 240×90"))
        // une demande ordinaire ne capture rien
        await b.pilote.instruction("ouvre Safari")
        await b.pilote.attendreRepos()
        XCTAssertEqual(b.systeme.capturesDemandees.count, 1)
        // « oublie tout » efface aussi les captures
        await b.pilote.instruction("oublie tout")
        XCTAssertFalse(FileManager.default.fileExists(atPath: AuditVisuel.dossier(b.dossier).path))
    }

    func testRemarqueSansRienDAfficheNoteSeulement() async throws {
        let b = await Banc(cerveau: FauxCerveau(), mode: .cloudAutorise)
        b.systeme.captureRendue = CaptureAudit(png: Data(), largeur: 0, hauteur: 0, echelle: 1, cadres: [], zone: Rectangle(x: 0, y: 0, l: 0, h: 0))
        await b.pilote.instruction("c'est un bug")
        await b.pilote.attendreRepos()
        XCTAssertEqual(b.systeme.capturesDemandees, [false])
        XCTAssertTrue(AuditVisuel.captures(AuditVisuel.dossier(b.dossier)).isEmpty)
        XCTAssertTrue(b.pilote.irritants.lire().contains { ($0["detail"] as? String ?? "").contains("aucune fenêtre d'Orso") })
    }

    func testCanalCaptureOrsoEtCaptureEcranEntier() async throws {
        let b = await Banc(cerveau: FauxCerveau(), mode: .cloudAutorise)
        b.systeme.captureRendue = AuditVisuelTests.fausseCapture
        let fm = FileManager.default
        let canal = b.dossier.appendingPathComponent("essai")
        try fm.createDirectory(at: canal, withIntermediateDirectories: true)
        _ = fm.createFile(atPath: b.dossier.appendingPathComponent("canal").path, contents: nil)
        try fm.setAttributes([.modificationDate: b.horloge.t], ofItemAtPath: b.dossier.appendingPathComponent("canal").path)
        for (nom, texte) in [("c1", "!capture_orso"), ("c2", "!capture")] {
            let f = canal.appendingPathComponent("\(nom).txt")
            try Data(texte.utf8).write(to: f)
            try fm.setAttributes([.modificationDate: b.horloge.t.addingTimeInterval(-10)], ofItemAtPath: f.path)
        }
        _ = await b.pilote.traiterCanal(canal)
        XCTAssertEqual(b.systeme.capturesDemandees, [false, true])
        let res = canal.appendingPathComponent("resultats")
        for nom in ["c1", "c2"] {
            let png = res.appendingPathComponent("\(nom).png")
            XCTAssertEqual(try Data(contentsOf: png), AuditVisuelTests.fausseCapture.png)
            XCTAssertEqual(droits(png), 0o600)
            let j = try JSONSerialization.jsonObject(with: Data(contentsOf: res.appendingPathComponent("\(nom).json"))) as? [String: Any]
            XCTAssertEqual(j?["image"] as? String, "\(nom).png")
            XCTAssertEqual((j?["cadres"] as? [[String: Any]])?.first?["nom"] as? String, "bulle")
        }
        // sans l'app (ou capture refusée) : une erreur claire, pas d'image
        b.systeme.captureRendue = nil
        let f = canal.appendingPathComponent("c3.txt")
        try Data("!capture_orso".utf8).write(to: f)
        try fm.setAttributes([.modificationDate: b.horloge.t.addingTimeInterval(-10)], ofItemAtPath: f.path)
        _ = await b.pilote.traiterCanal(canal)
        let j3 = try JSONSerialization.jsonObject(with: Data(contentsOf: res.appendingPathComponent("c3.json"))) as? [String: Any]
        XCTAssertNotNil(j3?["erreur"])
        XCTAssertFalse(fm.fileExists(atPath: res.appendingPathComponent("c3.png").path))
    }
}
