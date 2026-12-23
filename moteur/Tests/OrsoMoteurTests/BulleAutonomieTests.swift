import XCTest
@testable import OrsoMoteur

/// Plaintes de la nuit du 22 au 23/12 (version 0.83) : bulle qui reste affichée, Orso qui « ne voit pas » sa bulle,
/// propositions « dis retiens » / « à valider », manque d'autonomie, phrase coupée qui ne lançait rien.
final class BulleAutonomieTests: XCTestCase {

    // MARK: durée d'affichage

    func testDureeDAffichageProportionnelleALaLongueur() {
        XCTAssertEqual(BulleAffichee.duree(caracteres: 0), 4, accuracy: 0.001)
        XCTAssertEqual(BulleAffichee.duree(caracteres: 100), 10, accuracy: 0.001)       // 4 s + 60 ms × 100
        XCTAssertEqual(BulleAffichee.duree(caracteres: 500), 34, accuracy: 0.001)
        XCTAssertEqual(BulleAffichee.duree(caracteres: 2000), 45, accuracy: 0.001)      // plafond
        XCTAssertEqual(BulleAffichee.duree(caracteres: -3), 4, accuracy: 0.001)
        var avant = 0.0
        for n in stride(from: 0, through: 1200, by: 50) {
            let d = BulleAffichee.duree(caracteres: n)
            XCTAssertGreaterThanOrEqual(d, avant)
            XCTAssertLessThanOrEqual(d, 45)
            avant = d
        }
    }

    // MARK: le cerveau connaît l'état de SA bulle

    func testResumeDeLaBulle() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let vide = BulleAffichee().resume(maintenant: t0)
        XCTAssertTrue(vide.hasPrefix("[Ta bulle]"))
        XCTAssertTrue(vide.contains("Rien n'est affiché"))
        let b = BulleAffichee(textes: ["Le film commence à 21 h."], depuis: t0, gardee: false)
        let r = b.resume(maintenant: t0.addingTimeInterval(12))
        XCTAssertTrue(r.contains("depuis 12 s"), r)
        XCTAssertTrue(r.contains("1 carte (24 caractères)"), r)
        XCTAssertFalse(r.contains("Le film"), r)                                // le texte seulement si c'est SA réponse
        XCTAssertTrue(r.contains("s'effacera seule"), r)
        let sienne = b.resume(maintenant: t0, aLui: { $0 == "Le film commence à 21 h." })
        XCTAssertTrue(sienne.contains("« Le film commence à 21 h. »"), sienne)
        let g = BulleAffichee(textes: [String(repeating: "a", count: 900)], depuis: t0, gardee: true).resume(maintenant: t0.addingTimeInterval(130),
                                                                                                         aLui: { _ in true })
        XCTAssertTrue(g.contains("depuis 2 min") && g.contains("gardée à l'écran"), g)
        XCTAssertLessThan(g.count, 420)                                        // texte borné
    }

    func testLeCerveauRecoitCeQueMontraitSaBulleAvantLaPhrase() async {
        let c = FauxCerveau()
        c.reponses = ["Elle s'efface seule dans quelques secondes."]
        let b = await Banc(cerveau: c, mode: .cloudAutorise)
        b.voyant.bulle = BulleAffichee(textes: ["Le film commence à 21 h."], depuis: b.horloge.t.addingTimeInterval(-20))
        await b.dire("pourquoi la bulle reste affichée")
        XCTAssertEqual(c.tours, 1)
        let m = texteDesBlocs(c.messages[0])
        XCTAssertTrue(m.contains("[Ta bulle] Affichée depuis 20 s"), m)
        XCTAssertFalse(m.contains("Le film commence à 21 h."), m)               // pas affiché par ce cerveau : l'état seulement
    }

    func testSansBulleRienNestAjoute() async {
        let c = FauxCerveau()
        c.reponses = ["Ok."]
        let b = await Banc(cerveau: c, mode: .cloudAutorise)
        await b.dire("quelle heure est-il à Tokyo")
        XCTAssertFalse(texteDesBlocs(c.messages[0]).contains("[Ta bulle]"))
    }

    func testCacheLaBulleSansIANiNouvelleCarte() async {
        let c = FauxCerveau()
        let b = await Banc(cerveau: c, mode: .cloudAutorise)
        b.voyant.bulle = BulleAffichee(textes: ["Une longue réponse"], depuis: b.horloge.t)
        for phrase in ["cache la bulle", "Orso, tu peux cacher la bulle", "enlève ta bulle"] {
            await b.dire(phrase)
        }
        XCTAssertEqual(b.voyant.cachees, 3)
        XCTAssertEqual(c.tours, 0)                        // sans IA
        XCTAssertFalse(b.voyant.annonces.contains(.toi("cache la bulle")))
        XCTAssertFalse(b.voyant.annonces.contains(.toi("enlève ta bulle")))
    }

    // MARK: consignes : autonomie, bulle, phrase coupée

    func testConsignesAutonomieEtBulle() {
        let t = Consignes.texte(mode: "cloud autorisé", cerveau: "Claude")
        XCTAssertTrue(t.contains("Sois autonome"))
        XCTAssertTrue(t.contains("tu choisis toi-même un film"))
        XCTAssertTrue(t.contains("Ne dis jamais que tu ne vois pas ta bulle"))
        XCTAssertTrue(t.contains("[Ta bulle]"))
        XCTAssertTrue(t.contains("fais déjà la partie claire"))
        XCTAssertFalse(t.contains("Ne choisis pas à la place de l'utilisateur"))
        XCTAssertFalse(t.contains("propose-la avec `se_souvenir`"))
        let s = Consignes.outils.first { $0.nom == "se_souvenir" }!
        XCTAssertTrue(s.description.contains("appliquée tout de suite"))
    }

    // MARK: préférences de comportement appliquées directement

    func testClassementSensible() {
        for t in ["Ne me propose pas d'options, agis directement", "Réponds plus court", "Ouvre toujours Netflix dans Safari",
                  "Pour Netflix, cliquer sur Lecture puis plein écran", "Il préfère le mode sombre transparent", "Fais attention aux fautes"] {
            XCTAssertFalse(Memoire.sensible(t), t)
        }
        for t in ["Il a une copine qui s'appelle Léa", "Il est malade en ce moment", "Son salaire est de 2000 euros",
                  "Il habite rue des Lilas", "Sa mère vient le voir", "Il vote à gauche", "Il prend un médicament le soir"] {
            XCTAssertTrue(Memoire.sensible(t), t)
        }
    }

    func testPreferenceDeComportementAppliqueeSansValidation() async {
        // la phrase est elle-même une consigne durable sur Orso (« ne … plus ») : enregistrée d'office avec SES mots, sans IA
        // (23/12) ; sans marqueur d'habitude (« ne me propose pas… »), elle vaut pour la tâche : elle part au cerveau (relecture)
        let c0 = FauxCerveau()
        let b0 = await Banc(cerveau: c0, mode: .cloudAutorise)
        await b0.dire("ne me propose pas d'options, agis directement, sois autonome")
        XCTAssertTrue(b0.pilote.memoire.notes.isEmpty)
        XCTAssertEqual(c0.tours, 1)
        let c = FauxCerveau()
        let b = await Banc(cerveau: c, mode: .cloudAutorise)
        await b.dire("ne me propose plus d'options, agis directement, sois autonome")
        var n = b.pilote.memoire.notes
        XCTAssertEqual(n.map(\.texte), ["ne me propose plus d'options, agis directement, sois autonome"])
        XCTAssertEqual(n.first?.valide, true)                       // appliquée tout de suite
        XCTAssertNil(n.first?.auto)                                 // dite par l'utilisateur lui-même
        XCTAssertEqual(c.tours, 0)
        XCTAssertTrue(b.voyant.annonces.contains(.reponse("C'est noté.")), "\(b.voyant.textes)")
        XCTAssertFalse(b.voyant.textes.contains { $0.contains("à valider") || $0.contains("je valide") || $0.contains("Souvenir proposé") })
        XCTAssertTrue(b.pilote.memoire.contexte("netflix").contains("agis directement"))

        // une consigne que seul le cerveau reconnaît : `se_souvenir` avec ses mots, appliquée tout de suite
        let c2 = FauxCerveau()
        let retour = Boite2()
        c2.script = { _, o in
            retour.poser(try await appel(o, "se_souvenir", ["texte": "Quand tu ouvres Netflix, prends Safari", "sorte": "preference"]))
            return "C'est noté."
        }
        let b2 = await Banc(cerveau: c2, mode: .cloudAutorise)
        await b2.dire("quand tu ouvres Netflix, prends Safari")
        n = b2.pilote.memoire.notes
        XCTAssertEqual(n.count, 1)
        XCTAssertEqual(n.first?.valide, true)
        XCTAssertEqual(n.first?.auto, true)                         // proposée par le cerveau (anti-fuite)
        XCTAssertTrue(b2.voyant.textes.contains("C'est noté."), "\(b2.voyant.textes)")
        XCTAssertTrue(retour.valeur?.contains("appliqué") ?? false)
        // validée ensuite par l'utilisateur depuis la page Mémoire : elle devient une vraie note de l'utilisateur
        b2.pilote.memoire.valider(n[0].id)
        XCTAssertNil(b2.pilote.memoire.notes.first?.auto)
    }

    func testSouvenirSensibleResteAValider() async {
        let c = FauxCerveau()
        c.script = { _, o in
            _ = try await appel(o, "se_souvenir", ["texte": "Il a une copine qui s'appelle Léa", "sorte": "preference"])
            return "Ok."
        }
        let b = await Banc(cerveau: c, mode: .cloudAutorise)
        await b.dire("tu sais quoi, j'ai rencontré quelqu'un")
        XCTAssertEqual(b.pilote.memoire.notes.first?.valide, false)
        XCTAssertTrue(b.voyant.textes.contains { $0.contains("à valider dans Mémoire") })
        XCTAssertFalse(b.voyant.textes.contains("C'est noté."))
        XCTAssertFalse(b.pilote.memoire.contexte("copine").contains("Léa"))
    }

    func testNoteAutoGardeeEnJSONEtRelue() throws {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("orso-mem-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let m = Memoire(d)
        try m.ajouter("Réponds plus court", valide: true, auto: true)
        try m.ajouter("Je préfère Firefox")                                    // dite par l'utilisateur
        let relue = Memoire(d)
        XCTAssertEqual(relue.notes.map(\.auto), [true, nil])
        let json = try String(contentsOf: d.appendingPathComponent("memoire.json"), encoding: .utf8)
        XCTAssertEqual(json.components(separatedBy: "\"auto\"").count, 2)     // absent des notes ordinaires (format Python)
    }

    // MARK: phrase coupée : la partie claire est déjà faite

    func testAllerSurUnSiteEstCompris() {
        XCTAssertEqual(comprendre("aller sur netflix", ContexteLocal()), .url("https://www.netflix.com"))
        XCTAssertEqual(Pilote.intentionPrecoce("Est-ce que tu peux aller sur Netflix et me trouver euh", ContexteLocal())?.ordre,
                       .url("https://www.netflix.com"))
    }

    func testPhraseCoupeeOuvreDejaNetflixPuisLaSuiteComplete() async {
        let c = FauxCerveau()
        c.reponses = ["Je t'ai lancé Heat."]
        let b = await Banc(cerveau: c, mode: .cloudAutorise)
        await b.pilote.evenementVoix(.enSuspens("Est-ce que tu peux aller sur Netflix et me trouver euh"))
        XCTAssertEqual(b.mains.ouverts, ["https://www.netflix.com"])          // fait sans attendre la suite
        XCTAssertEqual(c.tours, 0)
        await b.pilote.evenementVoix(.ordre(texte: "Est-ce que tu peux aller sur Netflix et me trouver euh un film d'action",
                                            sur: true, nomme: true))
        await b.pilote.attendreRepos()
        XCTAssertEqual(b.mains.ouverts, ["https://www.netflix.com"])          // pas rouvert
        XCTAssertEqual(c.tours, 1)
        let m = texteDesBlocs(c.messages[0])
        XCTAssertTrue(m.contains("[Déjà fait"), m)
        XCTAssertTrue(m.contains("film d'action"), m)
    }

    func testPhraseCoupeeSansLiaisonOuvreAussi() async {
        let b = await Banc(cerveau: FauxCerveau(), mode: .cloudAutorise)
        await b.pilote.evenementVoix(.enSuspens("Est-ce que tu peux aller sur YouTube euh"))
        XCTAssertEqual(b.mains.ouverts, ["https://www.youtube.com"])
    }

    func testPhraseCoupeeSensibleNeLanceRien() async {
        let b = await Banc(cerveau: FauxCerveau(), mode: .cloudAutorise)
        await b.pilote.evenementVoix(.enSuspens("Supprime le fichier et euh"))
        await b.pilote.evenementVoix(.enSuspens("Envoie un message à"))
        XCTAssertTrue(b.mains.ouverts.isEmpty && b.mains.etapes.isEmpty && b.mains.actions.isEmpty)
    }
}
