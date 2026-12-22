import XCTest
import Foundation
@testable import OrsoMoteur

// Tests du serveur local (Serveur/) : code pur, puis bout en bout sur une vraie connexion TCP locale
// (transport POSIX), avec un faux moteur et de faux outils.

final class ServeurPurTests: XCTestCase {
    func hex(_ o: [UInt8]) -> String { o.map { String(format: "%02x", $0) }.joined() }

    // MARK: SHA-1 (RFC 3174 §7.3, et chaîne vide)
    func testSHA1Vecteurs() {
        XCTAssertEqual(hex(SHA1.empreinte(Array("abc".utf8))), "a9993e364706816aba3e25717850c26c9cd0d89d")
        XCTAssertEqual(hex(SHA1.empreinte(Array("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8))),
                       "84983e441c3bd26ebaae4aa1f95129e5e54670f1")
        XCTAssertEqual(hex(SHA1.empreinte([UInt8](repeating: UInt8(ascii: "a"), count: 1_000_000))),
                       "34aa973cd4c4daa4f61eeb2bdbad27316534016f")
        let t4 = String(repeating: "0123456701234567012345670123456701234567012345670123456701234567", count: 10)
        XCTAssertEqual(hex(SHA1.empreinte(Array(t4.utf8))), "dea356a2cddd90c7a7ecedc5ebb563934f460452")
        XCTAssertEqual(hex(SHA1.empreinte([UInt8]())), "da39a3ee5e6b4b0d3255bfef95601890afd80709")
        // ajout en plusieurs fois = d'un coup
        var s = SHA1()
        s.ajouter(Array("abcdbcdecdefdefgefghfghigh".utf8))
        s.ajouter(Array("ijhijkijkljklmklmnlmnomnopnopq".utf8))
        XCTAssertEqual(hex(s.finir()), "84983e441c3bd26ebaae4aa1f95129e5e54670f1")
    }

    // MARK: poignée de main (RFC 6455 §1.3)
    func testPoigneeRFC6455() {
        XCTAssertEqual(PoigneeWebSocket.accepter(cle: "dGhlIHNhbXBsZSBub25jZQ=="), "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")
        var e = EntetesHTTP()
        e["Host"] = "127.0.0.1:8765"; e["Upgrade"] = "websocket"; e["Connection"] = "keep-alive, Upgrade"
        e["Sec-WebSocket-Version"] = "13"; e["Sec-WebSocket-Key"] = "dGhlIHNhbXBsZSBub25jZQ=="
        let r = RequeteHTTP(methode: "GET", cible: "/ws", entetes: e)
        XCTAssertEqual(try PoigneeWebSocket.verifier(r).get(), "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")
        var sans = r; sans.entetes["Upgrade"] = nil
        if case .failure(let f) = PoigneeWebSocket.verifier(sans) { XCTAssertEqual(f.statut, 400) } else { XCTFail() }
        var v12 = r; v12.entetes["Sec-WebSocket-Version"] = "12"
        if case .failure(let f) = PoigneeWebSocket.verifier(v12) { XCTAssertEqual(f.statut, 400) } else { XCTFail() }
        var cle = r; cle.entetes["Sec-WebSocket-Key"] = "court"
        if case .failure(let f) = PoigneeWebSocket.verifier(cle) { XCTAssertEqual(f.statut, 400) } else { XCTFail() }
    }

    // MARK: HTTP
    func testAnalyseHTTPSimpleEtRequete() throws {
        var a = AnalyseurHTTP()
        a.ajouter(Data("GET /raccourci/a%20b/Orso.shortcut?voix=1&x=a+b&x=2&vide HTTP/1.1\r\nHost: 127.0.0.1:8765\r\nX-Un: 1\r\nx-un: 2\r\n\r\n".utf8))
        let r = try XCTUnwrap(a.suivante())
        XCTAssertEqual(r.methode, "GET")
        XCTAssertEqual(r.chemin, "/raccourci/a b/Orso.shortcut")
        XCTAssertEqual(r.requete, ["voix": "1", "x": "a b", "vide": ""])
        XCTAssertEqual(r.entetes["x-UN"], "1, 2")
        XCTAssertEqual(r.hoteSansPort, "127.0.0.1")
        XCTAssertTrue(r.depuisCeMac)
        XCTAssertTrue(AnalyseurHTTP.garderOuvert(r))
        XCTAssertNil(try a.suivante())
    }

    func testAnalyseCorpsEnMorceauxEtKeepAlive() throws {
        var a = AnalyseurHTTP()
        let req = "POST /siri HTTP/1.1\r\nHost: h\r\nContent-Length: 13\r\n\r\n{\"texte\":\"a\"}GET / HTTP/1.1\r\nHost: h\r\nConnection: close\r\n\r\n"
        let o = Array(req.utf8)
        var vues: [RequeteHTTP] = []
        for b in o {           // octet par octet
            a.ajouter(Data([b]))
            while let r = try a.suivante() { vues.append(r) }
        }
        XCTAssertEqual(vues.count, 2)
        XCTAssertEqual(String(decoding: vues[0].corps, as: UTF8.self), "{\"texte\":\"a\"}")
        XCTAssertEqual(vues[0].json?["texte"]?.texte, "a")
        XCTAssertFalse(AnalyseurHTTP.garderOuvert(vues[1]))
    }

    func testAnalyseChunkedEtContinue() throws {
        var a = AnalyseurHTTP()
        a.ajouter(Data("POST /mcp HTTP/1.1\r\nHost: h\r\nExpect: 100-continue\r\nTransfer-Encoding: chunked\r\n\r\n".utf8))
        XCTAssertNil(try a.suivante())
        XCTAssertTrue(a.attendContinuer)
        a.ajouter(Data("4\r\nWiki\r\n6;ext=1\r\npedia \r\n0\r\nX-Fin: 1\r\n\r\n".utf8))
        let r = try XCTUnwrap(a.suivante())
        XCTAssertEqual(String(decoding: r.corps, as: UTF8.self), "Wikipedia ")
    }

    func testAnalyseErreurs() {
        func erreur(_ s: String, limites: LimitesHTTP = LimitesHTTP()) -> Int? {
            var a = AnalyseurHTTP(limites: limites)
            a.ajouter(Data(s.utf8))
            do { _ = try a.suivante(); return nil } catch let e as ErreurHTTP { return e.statut } catch { return -1 }
        }
        XCTAssertEqual(erreur("GET / HTTP/1.1\r\n\r\n"), 400)                          // Host absent
        XCTAssertEqual(erreur("GET / HTTP/2.0\r\nHost: h\r\n\r\n"), 505)
        XCTAssertEqual(erreur("GET  / HTTP/1.1\r\nHost: h\r\n\r\n"), 400)
        XCTAssertEqual(erreur("POST / HTTP/1.1\r\nHost: h\r\nContent-Length: -1\r\n\r\n"), 400)
        XCTAssertEqual(erreur("POST / HTTP/1.1\r\nHost: h\r\nContent-Length: 5, 5\r\n\r\n"), 400)
        XCTAssertEqual(erreur("POST / HTTP/1.1\r\nHost: h\r\nContent-Length: 1\r\nTransfer-Encoding: chunked\r\n\r\n"), 400)
        XCTAssertEqual(erreur("POST / HTTP/1.1\r\nHost: h\r\nContent-Length: 99999999\r\n\r\n"), 413)
        XCTAssertEqual(erreur("GET / HTTP/1.1\r\nHost : h\r\n\r\n"), 400)
        XCTAssertEqual(erreur("GET / HTTP/1.1\r\nHost: h\r\nX: " + String(repeating: "a", count: 20000) + "\r\n\r\n"), 431)
        XCTAssertEqual(erreur("GET /" + String(repeating: "a", count: 20000)), 414)
        XCTAssertNil(erreur("GET / HTTP/1.0\r\n\r\n"))       // HTTP/1.0 sans Host : accepté
    }

    func testReponseHTTP() {
        let r = ReponseHTTP.json(["ok": true])
        let t = String(decoding: r.entete(longueur: 11, garderOuvert: true), as: UTF8.self)
        XCTAssertTrue(t.hasPrefix("HTTP/1.1 200 OK\r\n"))
        XCTAssertTrue(t.contains("Content-Type: application/json; charset=utf-8\r\n"))
        XCTAssertTrue(t.contains("Content-Length: 11\r\n"))
        XCTAssertTrue(t.contains("Connection: keep-alive\r\n"))
        XCTAssertTrue(t.hasSuffix("\r\n\r\n"))
        if case .donnees(let d) = ReponseHTTP.erreur(401).corps { XCTAssertEqual(String(decoding: d, as: UTF8.self), "401: Unauthorized") }
        // injection d'en-tête impossible
        let x = ReponseHTTP.texte("a", entetes: [("X", "a\r\nSet-Cookie: b")])
        XCTAssertFalse(String(decoding: x.entete(longueur: 1, garderOuvert: false), as: UTF8.self).contains("\r\nSet-Cookie"))
        XCTAssertEqual(TypesMIME.pour("page.html"), "text/html; charset=utf-8")
        XCTAssertEqual(TypesMIME.pour("icone.png"), "image/png")
        XCTAssertEqual(TypesMIME.pour("Orso.shortcut"), "application/octet-stream")
    }

    // MARK: trames
    func testTrameExempleRFC() throws {
        // RFC 6455 §5.7 : « Hello » masqué
        var d = DecodeurTrames(exigerMasque: true)
        d.ajouter([0x81, 0x85, 0x37, 0xfa, 0x21, 0x3d, 0x7f, 0x9f, 0x4d, 0x51, 0x58])
        XCTAssertEqual(try d.suivante(), Trame(op: .texte, charge: Data("Hello".utf8)))
        XCTAssertEqual([UInt8](Trame(op: .texte, charge: Data("Hello".utf8)).encoder()), [0x81, 0x05, 0x48, 0x65, 0x6c, 0x6c, 0x6f])
        XCTAssertEqual([UInt8](Trame(op: .texte, charge: Data("Hello".utf8)).encoder(masque: [0x37, 0xfa, 0x21, 0x3d])),
                       [0x81, 0x85, 0x37, 0xfa, 0x21, 0x3d, 0x7f, 0x9f, 0x4d, 0x51, 0x58])
        // fragments : « Hel » + « lo »
        var r = Reassembleur(limiteTexte: 100, limiteBinaire: 100)
        var d2 = DecodeurTrames(exigerMasque: false)
        d2.ajouter([0x01, 0x03, 0x48, 0x65, 0x6c, 0x80, 0x02, 0x6c, 0x6f])
        XCTAssertNil(try r.ajouter(try XCTUnwrap(d2.suivante())))
        XCTAssertEqual(try r.ajouter(try XCTUnwrap(d2.suivante())), .texte("Hello"))
    }

    func testTrameLongueurs() throws {
        for n in [0, 125, 126, 65535, 65536, 200_000] {
            let charge = Data((0..<n).map { UInt8(truncatingIfNeeded: $0 * 7) })
            let e = Trame(op: .binaire, charge: charge).encoder(masque: [1, 2, 3, 4])
            XCTAssertEqual(e[1] & 0x7F, n < 126 ? UInt8(n) : (n <= 65535 ? 126 : 127))
            var d = DecodeurTrames(exigerMasque: true, tailleMax: 1 << 20)
            // arrivée en deux morceaux
            d.ajouter(e.prefix(e.count / 2))
            if e.count / 2 < e.count, n > 10 { XCTAssertNil(try d.suivante()) }
            d.ajouter(e.suffix(from: e.count / 2))
            XCTAssertEqual(try d.suivante()?.charge, charge)
        }
    }

    func testTrameRefus() {
        func erreur(_ o: [UInt8], masque: Bool = true, max: Int = 1000) -> ErreurWebSocket? {
            var d = DecodeurTrames(exigerMasque: masque, tailleMax: max)
            d.ajouter(o)
            do { _ = try d.suivante(); return nil } catch { return error as? ErreurWebSocket }
        }
        XCTAssertEqual(erreur([0x81, 0x01, 0x41])?.code, 1002)                  // non masquée vers le serveur
        XCTAssertEqual(erreur([0xC1, 0x80, 0, 0, 0, 0])?.code, 1002)              // bit réservé
        XCTAssertEqual(erreur([0x83, 0x80, 0, 0, 0, 0])?.code, 1002)              // code inconnu
        XCTAssertEqual(erreur([0x09, 0x80, 0, 0, 0, 0])?.code, 1002)              // ping fragmenté
        XCTAssertEqual(erreur([0x89, 0xFE, 0, 126, 0, 0, 0, 0])?.code, 1002)     // ping trop long
        XCTAssertEqual(erreur([0x82, 0xFF, 0, 0, 0, 0, 0, 1, 0, 0])?.code, 1009) // 64 Kio + : trop grand
        var r = Reassembleur(limiteTexte: 4, limiteBinaire: 8)
        XCTAssertThrowsError(try r.ajouter(Trame(op: .texte, charge: Data("12345".utf8))))
        XCTAssertEqual(try r.ajouter(Trame(op: .binaire, charge: Data(count: 8))), .binaire(Data(count: 8)))
        XCTAssertThrowsError(try r.ajouter(Trame(op: .suite, charge: Data()))) { XCTAssertEqual(($0 as? ErreurWebSocket)?.code, 1002) }
        var u = Reassembleur(limiteTexte: 10, limiteBinaire: 10)
        XCTAssertThrowsError(try u.ajouter(Trame(op: .texte, charge: Data([0xC3, 0x28])))) { XCTAssertEqual(($0 as? ErreurWebSocket)?.code, 1007) }
        XCTAssertEqual([UInt8](Trame.fermeture(code: 4401, raison: "jeton").encoder()), [0x88, 7, 0x11, 0x31] + Array("jeton".utf8))
    }

    // MARK: routeur
    func testRouteur() async {
        var r = Routeur()
        r.ajouter("GET", "/") { _ in .texte("racine") }
        r.ajouter("POST", "/siri") { _ in .texte("siri") }
        r.ajouter("GET", "/raccourci/{code}/Orso.shortcut") { q in .texte(q.parametres["code"] ?? "") }
        r.ajouter("*", "/mcp") { q in .texte(q.methode) }
        let s = ServeurHTTP(routeur: r)
        func corps(_ m: String, _ c: String) async -> (Int, String) {
            let rep = await s.traiter(RequeteHTTP(methode: m, cible: c))
            if case .donnees(let d) = rep.corps { return (rep.statut, String(decoding: d, as: UTF8.self)) }
            return (rep.statut, "")
        }
        let a = await corps("GET", "/raccourci/xyz/Orso.shortcut")
        XCTAssertEqual(a.0, 200); XCTAssertEqual(a.1, "xyz")
        let b = await corps("GET", "/siri")
        XCTAssertEqual(b.0, 405)
        let c = await corps("GET", "/nulle-part")
        XCTAssertEqual(c.0, 404); XCTAssertEqual(c.1, "404: Not Found")
        let d = await corps("DELETE", "/mcp")
        XCTAssertEqual(d.1, "DELETE")
        let e = await corps("HEAD", "/")
        XCTAssertEqual(e.0, 200)
        let f = await corps("GET", "/raccourci//Orso.shortcut")
        XCTAssertEqual(f.0, 404)
        let g = await s.traiter(RequeteHTTP(methode: "PUT", cible: "/siri"))
        XCTAssertEqual(g.entetes["Allow"], "POST")
    }

    // MARK: JSON
    func testJSON() throws {
        let v = try ValeurJSON.analyser(#"{"t":"accord","ok":1,"oui":false,"n":"3","l":[1.5,null,"\u00e9\ud83d\ude00\n"],"o":{}}"#)
        XCTAssertEqual(v["t"]?.texte, "accord")
        XCTAssertNotEqual(v["ok"], .booleen(true))         // 1 n'est pas true (`is True` en Python)
        XCTAssertEqual(v["oui"], .booleen(false))
        XCTAssertEqual(v["n"]?.entier, 3)
        XCTAssertEqual(v["l"]?.tableau?[2].texte, "é😀\n")
        XCTAssertEqual(ValeurJSON.tableau(["b", ["z": 1, "a": [true, .nul]]]).serialiser(trie: true), #"["b",{"a":[true,null],"z":1}]"#)
        XCTAssertEqual(ValeurJSON.nombre(2.5).serialiser(), "2.5")
        XCTAssertEqual(ValeurJSON.texte("a\"/\u{01}").serialiser(), #""a\"/\u0001""#)
        XCTAssertEqual(ValeurJSON.nombre(3).enTexte, "3")
        XCTAssertThrowsError(try ValeurJSON.analyser("{\"a\":}"))
        XCTAssertThrowsError(try ValeurJSON.analyser("[1,]"))
        XCTAssertThrowsError(try ValeurJSON.analyser("01"))
        XCTAssertThrowsError(try ValeurJSON.analyser("{} x"))
        XCTAssertThrowsError(try ValeurJSON.analyser(String(repeating: "[", count: 500)))
        XCTAssertEqual(try ValeurJSON.analyser(" -1.5e2 "), .nombre(-150))
    }

    func testSecurite() {
        XCTAssertTrue(Securite.egaux("abc", "abc"))
        XCTAssertFalse(Securite.egaux("abc", "abd"))
        XCTAssertFalse(Securite.egaux("abc", "abcd"))
        XCTAssertFalse(Securite.egaux("", "a"))
        let j = String(repeating: "x", count: 32)
        XCTAssertTrue(Securite.jetonValable(recu: j, attendu: j))
        XCTAssertFalse(Securite.jetonValable(recu: "court", attendu: "court"))   // moins de 32 caractères : refusé
        XCTAssertEqual(Securite.jetonURL(24).count, 32)
        XCTAssertFalse(Securite.jetonURL(24).contains(where: { "+/=".contains($0) }))
        XCTAssertEqual(Securite.porteur("Bearer  abc "), "abc")
        XCTAssertEqual(Securite.porteur("Bearer abc ", retirerEspaces: false), "abc ")
        XCTAssertEqual(hoteOrigine("https://mac.ts.net:443/x"), "mac.ts.net:443")
        XCTAssertEqual(hoteOrigine("null"), "")
    }

    // MARK: images (valeurs calculées avec app/video.py)
    func testDecoupeEtTailleCommePython() {
        func z(_ t: (Double, Double, Double, Double)) -> [Double] { [t.0, t.1, t.2, t.3] }
        var d = FluxImages.decouper(largeur: 1728, hauteur: 1117, zone: (0, 0, 1, 1))
        XCTAssertEqual([d.l, d.h], [1728, 1116])
        XCTAssertEqual(z(d.zone)[3], 0.999104744852283, accuracy: 1e-12)
        d = FluxImages.decouper(largeur: 1728, hauteur: 1117, zone: (0.1, 0.2, 0.55, 0.61))
        XCTAssertEqual([d.l, d.h], [778, 458])
        for (a, b) in zip(z(d.zone), [0.09953703703703703, 0.19964189794091317, 0.5497685185185185, 0.6096687555953447]) {
            XCTAssertEqual(a, b, accuracy: 1e-12)
        }
        d = FluxImages.decouper(largeur: 1728, hauteur: 1117, zone: (0.99, 0.99, 1, 1))
        XCTAssertEqual([d.l, d.h], [32, 32])
        XCTAssertEqual(z(d.zone)[0], 0.9814814814814815, accuracy: 1e-12)
        d = FluxImages.decouper(largeur: 1728, hauteur: 1117, zone: (0.333, 0.25, 0.5, 0.75))
        XCTAssertEqual([d.l, d.h], [288, 558])
        XCTAssertTrue(FluxImages.tailleEnvoi(1728, 1116, demande: (1280, 1280), maxi: 2048) == (1280, 826))
        XCTAssertTrue(FluxImages.tailleEnvoi(864, 450, demande: (390, 844), maxi: 1600) == (390, 202))
        XCTAssertTrue(FluxImages.tailleEnvoi(40, 40, demande: (10, 10), maxi: 800) == (32, 32))
        XCTAssertEqual(hex([UInt8](FluxImages.entete(genre: .cle, numero: 70000, zone: (0.1, 0.2, 0.5, 1)))), "0200011170199a33338000ffff")
    }

    func testFluxReglageEtConfirmation() async throws {
        let f = FluxImages()
        do {
            try await f.regler(["zone": [0, 0, 0.01, 1], "px": [100, 100]])
            XCTFail("zone trop petite acceptée")
        } catch {}
        try await f.regler(["zone": [-1, 0, "1", 2], "px": [10, 99999], "h264": 1])
        let zone = await f.zone, demande = await f.demande, h264 = await f.h264, pret = await f.pret
        XCTAssertTrue(zone == (0, 0, 1, 1))
        XCTAssertTrue(demande == (64, 4096))
        XCTAssertTrue(h264)
        XCTAssertTrue(pret)
        // un réseau lent fait monter le niveau (images plus petites)
        for n in 1...20 {
            _ = await f.parti()
            await f.confirmer(n, maintenant: FluxImages.maintenant() + 0.05 + Double(n) * 0.2)     // retard qui grandit
        }
        let niveau = await f.niveau
        XCTAssertGreaterThan(niveau, 0)
    }

    // MARK: raccourci Siri
    func testRaccourciPlist() throws {
        let d = try Raccourci.plist(adresse: "https://mac.ts.net/", jeton: "J", uuids: ["U1", "U2", "U3"])
        XCTAssertEqual(Array(d.prefix(8)), Array("bplist00".utf8))
        let p = try XCTUnwrap(PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any])
        XCTAssertEqual(p["WFWorkflowClientVersion"] as? String, "2302.0.4")
        XCTAssertEqual((p["WFWorkflowMinimumClientVersion"] as? NSNumber)?.intValue, 900)
        let icone = try XCTUnwrap(p["WFWorkflowIcon"] as? [String: Any])
        XCTAssertEqual((icone["WFWorkflowIconStartColor"] as? NSNumber)?.intValue, 463140863)
        let actions = try XCTUnwrap(p["WFWorkflowActions"] as? [[String: Any]])
        XCTAssertEqual(actions.map { $0["WFWorkflowActionIdentifier"] as? String },
                       ["is.workflow.actions.ask", "is.workflow.actions.downloadurl", "is.workflow.actions.getvalueforkey", "is.workflow.actions.showresult"])
        let telecharger = try XCTUnwrap(actions[1]["WFWorkflowActionParameters"] as? [String: Any])
        XCTAssertEqual(telecharger["WFURL"] as? String, "https://mac.ts.net/siri?voix=1")
        XCTAssertEqual(telecharger["WFHTTPMethod"] as? String, "POST")
        let entetes = try XCTUnwrap(((telecharger["WFHTTPHeaders"] as? [String: Any])?["Value"] as? [String: Any])?["WFDictionaryFieldValueItems"] as? [[String: Any]])
        let valeur = try XCTUnwrap((entetes[0]["WFValue"] as? [String: Any])?["Value"] as? [String: Any])
        XCTAssertEqual(valeur["string"] as? String, "Bearer J")
        let json = try XCTUnwrap(((telecharger["WFJSONValues"] as? [String: Any])?["Value"] as? [String: Any])?["WFDictionaryFieldValueItems"] as? [[String: Any]])
        let lien = try XCTUnwrap((((json[0]["WFValue"] as? [String: Any])?["Value"] as? [String: Any])?["attachmentsByRange"] as? [String: Any])?["{0, 1}"] as? [String: Any])
        XCTAssertEqual(lien["OutputUUID"] as? String, "U1")
        XCTAssertEqual(lien["OutputName"] as? String, "Texte demandé")
        let cle = try XCTUnwrap(actions[2]["WFWorkflowActionParameters"] as? [String: Any])
        XCTAssertEqual(cle["WFDictionaryKey"] as? String, "dire")
    }

    func testIconePNG() throws {
        let p = [UInt8](Icone.png)
        XCTAssertEqual(Array(p.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        XCTAssertLessThan(p.count, 20_000)
        XCTAssertEqual(PNG.crc32(Array("IEND".utf8)), 0xAE42_6082)
        XCTAssertEqual(PNG.adler32(Array("Wikipedia".utf8)), 0x11E6_0398)
        if let sortie = ProcessInfo.processInfo.environment["ORSO_ICONE_SORTIE"] {    // contrôle visuel facultatif
            try Icone.png.write(to: URL(fileURLWithPath: sortie))
        }
    }
}

// MARK: - Bout en bout (TCP local, transport POSIX)

final class FauxOutils: Outils, @unchecked Sendable {
    let definitions = [DefinitionOutil(nom: "voir", description: "Capture de l'écran.", schemaJSON: #"{"type":"object","properties":{},"required":[]}"#),
                       DefinitionOutil(nom: "lent", description: "Attend.", schemaJSON: #"{"type":"object","properties":{"s":{"type":"number"}}}"#)]
    let v = NSLock()
    var appels: [String] = []
    func noter(_ s: String) { v.lock(); appels.append(s); v.unlock() }
    func appeler(_ nom: String, argumentsJSON: String) async throws -> [Bloc] {
        noter("\(nom) \(argumentsJSON)")
        if nom == "lent" {
            try await Task.sleep(nanoseconds: 1_500_000_000)
            return [.texte("fini")]
        }
        if nom == "panne" { throw ErreurMessage(description: "en panne") }
        return [.texte("vu"), .image(jpeg: Data([0xFF, 0xD8, 0xFF]))]
    }
}

final class FausseImage: ImageEcran, @unchecked Sendable {
    let largeur = 1728, hauteur = 1117
}

final class FauxFilmeur: Filmeur, @unchecked Sendable {
    func fabriquer(_ image: any ImageEcran, _ c: CommandeImage) async throws -> (GenreImage, Data) {
        (.jpeg, Data("JPEG\(c.sortieLargeur)x\(c.sortieHauteur)".utf8))
    }
    func oublierEncodeur() async {}
}

final class FauxMoteur: MoteurServeur, @unchecked Sendable {
    let jeton = String(repeating: "j", count: 43)
    let secretMCP: String? = "secret-mcp-de-test"
    let faux = FauxOutils()
    var outilsMCP: (any Outils)? { faux }
    let codeConsignes = "c0de"
    let avecAssistant = true
    let v = NSLock()
    private var _journal: [String] = []
    var consignes: [String] = []
    var image: FausseImage?
    var journal: [String] { v.lock(); defer { v.unlock() }; return _journal }
    func noter(_ s: String) { v.lock(); _journal.append(s); v.unlock() }

    func avec<T>(_ f: () -> T) -> T { v.lock(); defer { v.unlock() }; return f() }
    func prendreConsignes() async -> [String] { avec { let c = consignes; consignes = []; return c } }
    func demarrage(telephones: Telephones) async { noter("demarrage") }
    func extinction() async { noter("extinction") }
    func histoire() async -> [ValeurJSON] { [["qui": "toi", "texte": "bonjour"]] }
    func notesMemoire() async -> ValeurJSON { [] }
    func etat() async -> ValeurJSON { ["t": "etat", "actif": false] }
    func telephoneConnecte(_ t: ClientTelephone) async { noter("connecte") }
    func telephoneParti(_ t: ClientTelephone, restants: Int) async { noter("parti \(restants)") }
    func instruction(_ texte: String, canal: CanalVoix) async throws { noter("instruction \(canal.rawValue) \(texte)") }
    func arreter() async { noter("arreter") }
    func repondreAccord(id: String, ok: Bool) async { noter("accord \(id) \(ok)") }
    func reglerConfirmer(_ oui: Bool) async { noter("confirmer \(oui)") }
    func micro(_ t: ClientTelephone, oui: Bool, direct: Bool) async throws {
        noter("micro \(oui) \(direct)")
        try await t.envoyer(["t": "voix", "quoi": "pret"])
    }
    func inscrireVoix(_ t: ClientTelephone) async { noter("inscrire") }
    func oublierVoix() async throws { noter("oublier") }
    func memoire(quoi: String?, id: ValeurJSON?) async throws { noter("memoire \(quoi ?? "-")") }
    func geste(_ message: ValeurJSON) async throws { noter("geste \(message["t"]?.texte ?? "")") }
    func sonTelephone(_ t: ClientTelephone, _ octets: Data) async { noter("son \(octets.count)") }
    func pressePapiers() async -> String { "copié" }
    func imageCourante() -> (version: Int, image: (any ImageEcran)?) { avec { (1, image) } }
    func nouveauFilmeur() -> (any Filmeur)? { FauxFilmeur() }
    func siriImage(_ phrase: String) async -> Data { noter("siri \(phrase)"); return Data([0xFF, 0xD8]) }
    func siriVoix(_ phrase: String) async -> String { "C'est fait : \(phrase)" }
    func adresseReseau() async -> String? { "https://mac.exemple.ts.net" }
    func session(_ quoi: String) async -> Bool { noter("session \(quoi)"); return quoi == "ouvrir" }
    func entendu(texte: String, partiel: Bool) async -> ValeurJSON { noter("entendu \(texte)"); return ["ok": true] }
    func ouvrirMicroApp() async -> Bool { true }
    func sonMicroApp(_ octets: Data) async { noter("micro_app \(octets.count)") }
    func fermerMicroApp() async { noter("micro_app fin") }
    func etatAssistant(telephones: Int) async -> ValeurJSON { ["telephones": .nombre(Double(telephones))] }
    func actionAssistant(_ quoi: String) async throws {
        guard quoi == "voix" else { throw ErreurMessage(description: "action inconnue") }
        noter("action \(quoi)")
    }
}

/// Réponse HTTP lue par le client de test.
struct ReponseLue {
    var statut: Int
    var entetes: EntetesHTTP
    var corps: Data
    var texte: String { String(decoding: corps, as: UTF8.self) }
}

/// Client de test au-dessus d'une vraie connexion TCP.
final class ClientTest {
    let flux: FluxPOSIX
    var tampon = Data()
    init(port: UInt16) throws { flux = try ClientPOSIX.connecter(port: port) }

    func envoyer(_ s: String) async throws { try await flux.ecrire(Data(s.utf8)) }

    func requete(_ methode: String, _ cible: String, entetes: [String: String] = [:], corps: String = "",
                 hote: String = "127.0.0.1:8765") async throws -> ReponseLue {
        var s = "\(methode) \(cible) HTTP/1.1\r\nHost: \(hote)\r\n"
        for (k, v) in entetes { s += "\(k): \(v)\r\n" }
        if !corps.isEmpty || methode == "POST" { s += "Content-Length: \(corps.utf8.count)\r\n" }
        s += "\r\n" + corps
        try await envoyer(s)
        return try await lireReponse(methode: methode)
    }

    func remplir() async throws {
        let d = try await flux.lire(max: 65536)
        if d.isEmpty { throw ErreurTransport.ferme }
        tampon.append(d)
    }

    func lireReponse(methode: String = "GET") async throws -> ReponseLue {
        while tampon.range(of: Data("\r\n\r\n".utf8)) == nil { try await remplir() }
        let fin = tampon.range(of: Data("\r\n\r\n".utf8))!
        let tete = String(decoding: tampon[tampon.startIndex..<fin.lowerBound], as: UTF8.self)
        tampon = Data(tampon[fin.upperBound...])
        var lignes = tete.components(separatedBy: "\r\n")
        let statut = Int(lignes.removeFirst().split(separator: " ")[1])!
        var e = EntetesHTTP()
        for l in lignes { let p = l.split(separator: ":", maxSplits: 1); e.ajouter(String(p[0]), p[1].trimmingCharacters(in: .whitespaces)) }
        var corps = Data()
        if statut == 101 || methode == "HEAD" { return ReponseLue(statut: statut, entetes: e, corps: corps) }
        if e["Transfer-Encoding"] == "chunked" {
            while true {
                while tampon.range(of: Data("\r\n".utf8)) == nil { try await remplir() }
                let r = tampon.range(of: Data("\r\n".utf8))!
                let n = Int(String(decoding: tampon[tampon.startIndex..<r.lowerBound], as: UTF8.self), radix: 16)!
                while tampon.count < (r.upperBound - tampon.startIndex) + n + 2 { try await remplir() }
                let debut = r.upperBound
                corps.append(tampon[debut..<(debut + n)])
                tampon = Data(tampon[(debut + n + 2)...])
                if n == 0 { break }
            }
        } else {
            let n = Int(e["Content-Length"] ?? "0")!
            while tampon.count < n { try await remplir() }
            corps = Data(tampon.prefix(n))
            tampon = Data(tampon.dropFirst(n))
        }
        return ReponseLue(statut: statut, entetes: e, corps: corps)
    }

    // WebSocket côté client
    var decodeur = DecodeurTrames(exigerMasque: false, tailleMax: 1 << 22)

    func ouvrirWS(_ cible: String, origine: String? = "http://127.0.0.1:8765", entetes: [String: String] = [:]) async throws -> ReponseLue {
        var e = ["Upgrade": "websocket", "Connection": "Upgrade", "Sec-WebSocket-Version": "13", "Sec-WebSocket-Key": "dGhlIHNhbXBsZSBub25jZQ=="]
        if let origine { e["Origin"] = origine }
        for (k, v) in entetes { e[k] = v }
        let r = try await requete("GET", cible, entetes: e)
        if r.statut == 101 { decodeur.ajouter(tampon); tampon = Data() }
        return r
    }

    func envoyerTrame(_ t: Trame) async throws { try await flux.ecrire(t.encoder(masque: [9, 8, 7, 6])) }
    func envoyerJSON(_ v: ValeurJSON) async throws { try await envoyerTrame(Trame(op: .texte, charge: v.donnees())) }

    func trame() async throws -> Trame {
        while true {
            if let t = try decodeur.suivante() { return t }
            let d = try await flux.lire(max: 65536)
            if d.isEmpty { throw ErreurTransport.ferme }
            decodeur.ajouter(d)
        }
    }

    /// Prochain message JSON (en sautant les images binaires).
    func json() async throws -> ValeurJSON {
        while true {
            let t = try await trame()
            if t.op == .texte { return try ValeurJSON.analyser(t.charge) }
            if t.op == .fermeture { throw ErreurTransport.ferme }
        }
    }

    func fermer() { flux.fermer() }
}

final class ServeurBoutEnBoutTests: XCTestCase {
    var moteur: FauxMoteur!
    var serveur: ServeurOrso!
    var port: UInt16 = 0
    var dossier: URL!

    override func setUp() async throws {
        dossier = FileManager.default.temporaryDirectory.appendingPathComponent("orso-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dossier, withIntermediateDirectories: true)
        try Data("<html>page iPhone</html>".utf8).write(to: dossier.appendingPathComponent("page.html"))
        try Data("<html>assistant</html>".utf8).write(to: dossier.appendingPathComponent("mac.html"))
        moteur = FauxMoteur()
        serveur = ServeurOrso(moteur: moteur, ressources: dossier)
        serveur.fabriqueRaccourci = { @Sendable a, j in Data("raccourci \(a) \(j.count)".utf8) }
        port = try await serveur.demarrer(port: 0, ecouteur: EcouteurPOSIX(hote: "127.0.0.1", port: 0))
    }

    override func tearDown() async throws {
        await serveur.arreter()
        try? FileManager.default.removeItem(at: dossier)
    }

    func testPagesEtErreurs() async throws {
        let c = try ClientTest(port: port)
        defer { c.fermer() }
        let p = try await c.requete("GET", "/")
        XCTAssertEqual(p.statut, 200)
        XCTAssertEqual(p.texte, "<html>page iPhone</html>")
        XCTAssertEqual(p.entetes["Content-Type"], "text/html; charset=utf-8")
        XCTAssertEqual(p.entetes["X-Frame-Options"], "DENY")
        XCTAssertTrue(p.entetes["Content-Security-Policy"]!.contains("connect-src 'self' ws: wss:"))
        // même connexion (keep-alive)
        let m = try await c.requete("GET", "/micro.js")
        XCTAssertTrue(m.texte.hasPrefix("registerProcessor('micro'"))
        XCTAssertEqual(m.entetes["Content-Type"], "text/javascript; charset=utf-8")
        let i = try await c.requete("GET", "/icone.png")
        XCTAssertEqual(i.entetes["Content-Type"], "image/png")
        XCTAssertEqual(i.corps, Icone.png)
        let h = try await c.requete("HEAD", "/icone.png")
        XCTAssertEqual(h.statut, 200)
        XCTAssertEqual(h.entetes["Content-Length"], String(Icone.png.count))
        let a = try await c.requete("GET", "/absent")
        XCTAssertEqual(a.statut, 404)
        let s = try await c.requete("GET", "/siri")
        XCTAssertEqual(s.statut, 405)
        // /mac : depuis ce Mac seulement
        let mac = try await c.requete("GET", "/mac")
        XCTAssertEqual(mac.texte, "<html>assistant</html>")
        let ailleurs = try await c.requete("GET", "/mac", hote: "mac.exemple.ts.net")
        XCTAssertEqual(ailleurs.statut, 404)
        XCTAssertEqual(moteur.journal.first, "demarrage")
    }

    func testRequeteMalFormeeFermeLaConnexion() async throws {
        let c = try ClientTest(port: port)
        defer { c.fermer() }
        try await c.envoyer("GET / HTTP/1.1\r\n\r\n")
        let r = try await c.lireReponse()
        XCTAssertEqual(r.statut, 400)
        XCTAssertEqual(r.entetes["Connection"], "close")
    }

    func testSiri() async throws {
        let c = try ClientTest(port: port)
        defer { c.fermer() }
        let debut = Date()
        let refus = try await c.requete("POST", "/siri", entetes: ["Authorization": "Bearer faux"], corps: #"{"texte":"a"}"#)
        XCTAssertEqual(refus.statut, 401)
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(debut), 0.95)      // attente d'1 s
        let auth = ["Authorization": "Bearer " + moteur.jeton]
        let voix = try await c.requete("POST", "/siri?voix=1", entetes: auth, corps: #"{"texte":"ouvre Safari"}"#)
        XCTAssertEqual(try ValeurJSON.analyser(voix.corps)["dire"]?.texte, "C'est fait : ouvre Safari")
        let image = try await c.requete("POST", "/siri", entetes: auth, corps: #"{"texte":"stop"}"#)
        XCTAssertEqual(image.entetes["Content-Type"], "image/jpeg")
        XCTAssertEqual(image.entetes["Cache-Control"], "no-store")
        XCTAssertTrue(moteur.journal.contains("siri stop"))
        let vide = try await c.requete("POST", "/siri", entetes: auth, corps: "pas du json")
        XCTAssertEqual(vide.statut, 400)
        XCTAssertEqual(vide.texte, "Il manque le champ texte.")
    }

    func testRoutesAppOrsoDepuisCeMacSeulement() async throws {
        let c = try ClientTest(port: port)
        defer { c.fermer() }
        let auth = ["Authorization": "Bearer " + moteur.jeton]
        let ok = try await c.requete("POST", "/session", entetes: auth, corps: #"{"quoi":"ouvrir"}"#)
        XCTAssertEqual(try ValeurJSON.analyser(ok.corps), ["session": true])
        let tailscale = try await c.requete("POST", "/session", entetes: auth, corps: #"{"quoi":"ouvrir"}"#, hote: "mac.exemple.ts.net")
        XCTAssertEqual(tailscale.statut, 401)
        let e = try await c.requete("POST", "/entendu", entetes: auth, corps: #"{"texte":"  ouvre \n  Mail ","partiel":false}"#)
        XCTAssertEqual(e.statut, 200)
        XCTAssertTrue(moteur.journal.contains("entendu ouvre Mail"))
        // assistant : jeton, ce Mac, pas d'en-tête Tailscale
        let etat = try await c.requete("GET", "/mac/etat", entetes: auth)
        XCTAssertEqual(try ValeurJSON.analyser(etat.corps)["telephones"], 0)
        let ts = try await c.requete("GET", "/mac/etat", entetes: auth.merging(["Tailscale-User-Login": "x"]) { a, _ in a })
        XCTAssertEqual(ts.statut, 401)
        let action = try await c.requete("POST", "/mac/action", entetes: auth, corps: #"{"quoi":"voix"}"#)
        XCTAssertEqual(try ValeurJSON.analyser(action.corps), ["ok": true])
        let inconnue = try await c.requete("POST", "/mac/action", entetes: auth, corps: #"{"quoi":"rm"}"#)
        XCTAssertEqual(inconnue.statut, 500)
    }

    func testConnexionTailscaleNestPasLocale() async throws {
        // entrée générique « connexion déjà ouverte » : même requête, mais connexion non locale
        let (a, b) = try paireDeFlux()
        Task { await self.serveur.servir(a, locale: false) }
        try await b.ecrire(Data("GET /mac HTTP/1.1\r\nHost: 127.0.0.1:8765\r\nConnection: close\r\n\r\n".utf8))
        var tout = Data()
        while true { let d = try await b.lire(max: 4096); if d.isEmpty { break }; tout.append(d) }
        XCTAssertTrue(String(decoding: tout, as: UTF8.self).hasPrefix("HTTP/1.1 404"))
        b.fermer()
    }

    /// Deux bouts d'une vraie connexion TCP locale.
    func paireDeFlux() throws -> (FluxPOSIX, FluxPOSIX) {
        let e = EcouteurPOSIX(hote: "127.0.0.1", port: 0)
        let boite = Boite<FluxPOSIX>()
        let p = try e.demarrer { f in boite.poser(f as! FluxPOSIX) }
        let client = try ClientPOSIX.connecter(port: p)
        let serveurCote = boite.attendre()
        e.arreter()
        return (serveurCote, client)
    }

    func testRaccourci() async throws {
        let c = try ClientTest(port: port)
        defer { c.fermer() }
        let r = try await c.requete("POST", "/raccourci", entetes: ["Authorization": "Bearer " + moteur.jeton])
        let lien = try XCTUnwrap(try ValeurJSON.analyser(r.corps)["lien"]?.texte)
        XCTAssertTrue(lien.hasPrefix("/raccourci/") && lien.hasSuffix("/Orso.shortcut"))
        let f = try await c.requete("GET", lien)
        XCTAssertEqual(f.texte, "raccourci https://mac.exemple.ts.net 43")
        XCTAssertEqual(f.entetes["Content-Disposition"], "attachment; filename=\"Orso.shortcut\"")
        let encore = try await c.requete("GET", lien)        // usage unique
        XCTAssertEqual(encore.statut, 404)
        XCTAssertEqual(encore.texte, "Lien expiré : redemande-le depuis la page Orso.")
    }

    func testTelephoneWebSocket() async throws {
        moteur.avec { moteur.image = FausseImage() }
        let c = try ClientTest(port: port)
        defer { c.fermer() }
        let r = try await c.ouvrirWS("/ws")
        XCTAssertEqual(r.statut, 101)
        XCTAssertEqual(r.entetes["Sec-WebSocket-Accept"], "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")
        try await c.envoyerJSON(["jeton": .texte(moteur.jeton)])
        let h = try await c.json()
        XCTAssertEqual(h["t"], "histoire")
        XCTAssertEqual(h["lignes"]?.tableau?.count, 1)
        let m1 = try await c.json(), m2 = try await c.json()
        XCTAssertEqual(m1["t"], "memoire")
        XCTAssertEqual(m2["t"], "etat")
        try await c.envoyerJSON(["t": "consigne", "texte": "ouvre Mail"])
        try await c.envoyerJSON(["t": "accord", "id": "a1", "ok": 1])        // 1 n'est pas true
        try await c.envoyerJSON(["t": "confirmer", "oui": .nul])               // tout sauf false = oui
        try await c.envoyerJSON(["t": "defiler", "n": 3, "m": 0])
        try await c.envoyerTrame(Trame(op: .binaire, charge: Data(count: 3200)))
        try await c.envoyerJSON(["t": "presse"])
        let presse = try await c.json()
        XCTAssertEqual(presse, ["t": "presse", "texte": "copié"])
        try await c.envoyerJSON(["t": "micro", "oui": true, "direct": 1])
        let voix = try await c.json()
        XCTAssertEqual(voix, ["t": "voix", "quoi": "pret"])
        try await c.envoyerJSON(["t": "consigne"])                             // champ manquant
        let err = try await c.json()
        XCTAssertEqual(err["t"], "log")
        XCTAssertEqual(err["texte"], "Erreur : 'texte'")
        // ping → pong
        try await c.envoyerTrame(Trame(op: .ping, charge: Data("p".utf8)))
        var t = try await c.trame()
        while t.op != .pong { t = try await c.trame() }
        XCTAssertEqual(t.charge, Data("p".utf8))
        // images : le téléphone dit ce qu'il regarde, reçoit une image et la confirme
        try await c.envoyerJSON(["t": "vue", "zone": [0, 0, 1, 1], "px": [390, 844], "h264": false])
        var img = try await c.trame()
        while img.op != .binaire { img = try await c.trame() }
        let o = [UInt8](img.charge)
        XCTAssertEqual(o[0], 0)                                       // JPEG
        XCTAssertEqual(Array(o[1..<5]), [0, 0, 0, 1])                 // image n° 1
        XCTAssertEqual(String(decoding: o[13...], as: UTF8.self), "JPEG390x250")
        try await c.envoyerJSON(["t": "vu", "n": 1])
        let j = moteur.journal
        for attendu in ["connecte", "instruction tel ouvre Mail", "accord a1 false", "confirmer true", "geste defiler", "son 3200", "micro true true"] {
            XCTAssertTrue(j.contains(attendu), "manque : \(attendu) dans \(j)")
        }
        // fermeture propre par le téléphone
        try await c.envoyerTrame(Trame.fermeture(code: 1000))
        let f = try await c.trame()
        XCTAssertEqual(f.op, .fermeture)
        try await attendre { self.moteur.journal.contains("parti 0") }
    }

    func testTelephoneMauvaisJeton() async throws {
        let c = try ClientTest(port: port)
        defer { c.fermer() }
        _ = try await c.ouvrirWS("/ws")
        let debut = Date()
        try await c.envoyerJSON(["jeton": "faux"])
        let f = try await c.trame()
        XCTAssertEqual(f.op, .fermeture)
        XCTAssertEqual([UInt8](f.charge), [0x11, 0x31] + Array("jeton".utf8))      // 4401 « jeton »
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(debut), 0.95)
        XCTAssertFalse(moteur.journal.contains("connecte"))
    }

    func testTelephoneAutreSiteRefuse() async throws {
        let c = try ClientTest(port: port)
        defer { c.fermer() }
        let r = try await c.ouvrirWS("/ws", origine: "https://attaquant.exemple")
        XCTAssertEqual(r.statut, 403)
        let c2 = try ClientTest(port: port)
        defer { c2.fermer() }
        let sans = try await c2.ouvrirWS("/ws", origine: nil)
        XCTAssertEqual(sans.statut, 403)
    }

    func testTelephoneMessageTropGrand() async throws {
        let c = try ClientTest(port: port)
        defer { c.fermer() }
        _ = try await c.ouvrirWS("/ws")
        try await c.envoyerJSON(["jeton": .texte(moteur.jeton)])
        for _ in 0..<3 { _ = try await c.json() }
        try await c.envoyerTrame(Trame(op: .texte, charge: Data(count: 70 * 1024)))
        var f = try await c.trame()
        while f.op != .fermeture { f = try await c.trame() }
        XCTAssertEqual([UInt8](f.charge.prefix(2)), [0x03, 0xF1])                    // 1009
    }

    func testMicroApp() async throws {
        let c = try ClientTest(port: port)
        defer { c.fermer() }
        let r = try await c.ouvrirWS("/micro_app", origine: nil, entetes: ["Authorization": "Bearer " + moteur.jeton])
        XCTAssertEqual(r.statut, 101)
        try await c.envoyerTrame(Trame(op: .binaire, charge: Data(count: 3200)))
        try await c.envoyerTrame(Trame.fermeture(code: 1000))
        _ = try await c.trame()
        try await attendre { self.moteur.journal.contains("micro_app fin") }
        XCTAssertTrue(moteur.journal.contains("micro_app 3200"))
    }

    // MARK: MCP
    func mcp(_ c: ClientTest, _ corps: ValeurJSON, secret: String? = "secret-mcp-de-test") async throws -> ReponseLue {
        var e: [String: String] = ["Content-Type": "application/json"]
        if let secret { e["Authorization"] = "Bearer " + secret }
        return try await c.requete("POST", "/mcp", entetes: e, corps: corps.serialiser())
    }

    /// Données du dernier événement « message » d'un flux SSE.
    func evenement(_ r: ReponseLue) throws -> ValeurJSON {
        let ligne = try XCTUnwrap(r.texte.components(separatedBy: "\n").last { $0.hasPrefix("data: ") })
        return try ValeurJSON.analyser(String(ligne.dropFirst(6)))
    }

    func testMCP() async throws {
        let c = try ClientTest(port: port)
        defer { c.fermer() }
        let refus = try await mcp(c, ["jsonrpc": "2.0", "id": 1, "method": "tools/list"], secret: "mauvais")
        XCTAssertEqual(refus.statut, 401)
        let ini = try await mcp(c, ["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-03-26"]])
        XCTAssertEqual(try ValeurJSON.analyser(ini.corps)["result"]?["protocolVersion"], "2025-03-26")
        XCTAssertEqual(try ValeurJSON.analyser(ini.corps)["result"]?["serverInfo"], ["name": "mac", "version": "3"])
        let notif = try await mcp(c, ["jsonrpc": "2.0", "method": "notifications/initialized"])
        XCTAssertEqual(notif.statut, 202)
        let liste = try await mcp(c, ["jsonrpc": "2.0", "id": "a", "method": "tools/list"])
        let l = try ValeurJSON.analyser(liste.corps)
        XCTAssertEqual(l["id"], "a")
        XCTAssertEqual(l["result"]?["tools"]?.tableau?.map { $0["name"]?.texte ?? "" }, ["voir", "lent"])
        XCTAssertEqual(l["result"]?["tools"]?.tableau?[0]["inputSchema"]?["type"], "object")
        let inconnue = try await mcp(c, ["jsonrpc": "2.0", "id": 2, "method": "resources/list"])
        XCTAssertEqual(try ValeurJSON.analyser(inconnue.corps)["error"]?["code"], -32601)
        // appel d'outil : flux d'événements, image en base64, consignes ajoutées
        moteur.avec { moteur.consignes = ["non, l'autre"] }
        let appel = try await mcp(c, ["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": "voir", "arguments": [:]]])
        XCTAssertEqual(appel.entetes["Content-Type"], "text/event-stream")
        let ev = try evenement(appel)
        XCTAssertEqual(ev["id"], 3)
        XCTAssertEqual(ev["result"]?["isError"], false)
        let contenu = try XCTUnwrap(ev["result"]?["content"]?.tableau)
        XCTAssertEqual(contenu[0], ["type": "text", "text": "vu"])
        XCTAssertEqual(contenu[1], ["type": "image", "mimeType": "image/jpeg", "data": "/9j/"])
        XCTAssertEqual(contenu[2], ["type": "text", "text": "[UTILISATEUR c0de] non, l'autre"])
        // GET refusé
        let get = try await c.requete("GET", "/mcp", entetes: ["Authorization": "Bearer secret-mcp-de-test"])
        XCTAssertEqual(get.statut, 405)
        // un navigateur (Origin) est refusé même avec le secret
        let nav = try await c.requete("POST", "/mcp", entetes: ["Authorization": "Bearer secret-mcp-de-test", "Origin": "http://127.0.0.1:8765"], corps: "{}")
        XCTAssertEqual(nav.statut, 401)
    }

    func testMCPAttenteEtRebranchement() async throws {
        serveur.attenteMCP = 0.5
        serveur.battementMCP = 0.2
        let c = try ClientTest(port: port)
        defer { c.fermer() }
        let appel: ValeurJSON = ["jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": ["name": "lent", "arguments": ["s": 1]]]
        let r1 = try await mcp(c, appel)
        XCTAssertTrue(r1.texte.contains(": attente\n\n"))
        XCTAssertTrue(try evenement(r1)["result"]?["content"]?.tableau?[0]["text"]?.texte?.hasPrefix("EN ATTENTE") == true)
        serveur.attenteMCP = 5
        let r2 = try await mcp(c, appel)             // même outil, mêmes arguments : même tâche
        XCTAssertEqual(try evenement(r2)["result"]?["content"]?.tableau?[0]["text"], "fini")
        XCTAssertEqual(moteur.faux.appels.filter { $0.hasPrefix("lent") }.count, 1)
        XCTAssertEqual(moteur.faux.appels.first, #"lent {"s":1}"#)
    }

    func attendre(_ condition: @escaping () -> Bool, delai: Double = 5) async throws {
        let fin = Date().addingTimeInterval(delai)
        while !condition() {
            if Date() > fin { XCTFail("délai dépassé"); return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}

final class Boite<T>: @unchecked Sendable {
    private let s = DispatchSemaphore(value: 0)
    private var v: T?
    func poser(_ x: T) { v = x; s.signal() }
    func attendre() -> T { s.wait(); return v! }
}
