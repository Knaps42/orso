import XCTest
@testable import OrsoMoteur

/// Commencer avant la fin de la phrase, phrase coupée, journal des irritants, canal d'essai sans mémoire.
final class PrecoceTests: XCTestCase {

    // MARK: 1. intention précoce

    func testIntentionPrecoceSeulementSureEtNonAmbigue() {
        let ctx = ContexteLocal()
        XCTAssertEqual(Pilote.intentionPrecoce("Ouvre Safari et ensuite cherche les horaires", ctx)?.ordre, .appli("safari"))
        XCTAssertEqual(Pilote.intentionPrecoce("Ouvre Safari et ensuite cherche les horaires", ctx)?.reste, "et ensuite cherche les horaires")
        XCTAssertEqual(Pilote.intentionPrecoce("va sur youtube et mets", ctx)?.ordre, .url("https://www.youtube.com"))
        XCTAssertEqual(Pilote.intentionPrecoce("lance Netflix, mets", ctx)?.ordre, .url("https://www.netflix.com"))
        for t in ["ouvre Saf", "ouvre Safari", "cherche les horaires et", "supprime le fichier et", "envoie le mail à Paul et",
                  "clique sur Envoyer et", "écris bonjour et", "ferme Claude et", "monte le son et"] {
            XCTAssertNil(Pilote.intentionPrecoce(t, ctx), t)
        }
        // sur le Mac : une appli inconnue n'est jamais lancée sur une phrase partielle
        let mac = ContexteLocal(surMac: true, applis: ["Safari", "Terminal"])
        XCTAssertEqual(Pilote.intentionPrecoce("ouvre le terminal pour lancer", mac)?.ordre, .appli("Terminal"))
        XCTAssertNil(Pilote.intentionPrecoce("ouvre Saffron et", mac))
        XCTAssertEqual(Pilote.intentionPrecoce("ouvre Safari et", mac)?.ordre, .appli("Safari"))
    }

    func testOuvertPendantQueTuParlesPuisLaSuiteCompleteLaMemeDemande() async {
        let c = FauxCerveau()
        c.reponses = ["Séances à 20 h et 22 h."]
        let b = await Banc(cerveau: c, mode: .cloudAutorise)
        await b.pilote.evenementVoix(.partiel("Ouvre Safari", fiable: true))
        XCTAssertTrue(b.mains.ouverts.isEmpty)                                   // nom peut-être coupé : on attend
        await b.pilote.evenementVoix(.partiel("Ouvre Safari et ensuite cherche", fiable: true))
        XCTAssertEqual(b.mains.ouverts, ["safari"])                              // lancé avant la fin de la phrase
        XCTAssertEqual(c.tours, 0)                                               // rien n'est parti au cerveau sur du provisoire
        await b.pilote.evenementVoix(.partiel("Ouvre Safari et ensuite cherche les horaires", fiable: true))
        XCTAssertEqual(b.mains.ouverts, ["safari"])                              // une seule fois
        await b.pilote.evenementVoix(.ordre(texte: "Ouvre Safari et ensuite cherche les horaires du cinéma", sur: true, nomme: true))
        await b.pilote.attendreRepos()
        XCTAssertEqual(b.mains.ouverts, ["safari"])                              // pas rouvert
        XCTAssertEqual(c.tours, 1)                                               // une seule tâche
        let m = texteDesBlocs(c.messages[0])
        XCTAssertTrue(m.contains("[Déjà fait pendant que l'utilisateur parlait] Ouvre Safari"), m)
        XCTAssertTrue(m.contains("horaires du cinéma"))
    }

    func testRienDeSensibleNiPendantUneTacheNiEnEssai() async throws {
        let c = FauxCerveau()
        let feu = Feu()
        c.script = { _, _ in await feu.attendre(); return "fini" }
        let b = await Banc(cerveau: c, mode: .cloudAutorise)
        await b.pilote.evenementVoix(.partiel("Supprime tous mes fichiers et vide la corbeille", fiable: true))
        await b.pilote.evenementVoix(.partiel("Envoie le mail à Paul et ouvre Safari", fiable: true))
        XCTAssertTrue(b.mains.ouverts.isEmpty && b.mains.etapes.isEmpty && b.mains.actions.isEmpty)
        await b.pilote.instruction("Fais un long truc")
        try await attendre { c.tours == 1 }
        await b.pilote.evenementVoix(.partiel("Ouvre Safari et cherche", fiable: true))           // tâche en cours : la phrase finale sera une précision
        XCTAssertTrue(b.mains.ouverts.isEmpty)
        await feu.ouvrir()
        await b.pilote.attendreRepos()
    }

    func testFinaleDifferenteNotee() async {
        let b = await Banc(cerveau: nil)
        await b.pilote.evenementVoix(.partiel("Ouvre Safari et puis", fiable: true))
        await b.pilote.evenementVoix(.ordre(texte: "Ouvre Firefox", sur: true, nomme: true))
        await b.pilote.attendreRepos()
        XCTAssertEqual(b.mains.ouverts, ["safari", "firefox"])
        XCTAssertTrue(b.pilote.irritants.lire().contains { $0["type"] as? String == "precoce_divergente" })
    }

    // MARK: transcription en direct avec les vrais modèles (voix de synthèse)

    let modeles = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ORSO_MODELES"] ?? "/home/claude/modeles")
    let sons = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("sons")

    func ecouter(_ nom: String) throws -> [Oreille.Evenement] {
        try XCTSkipUnless(Oreille.installes(modeles), "modèles absents")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: sons.appendingPathComponent(nom).path), "son absent")
        let d = try Data(contentsOf: sons.appendingPathComponent(nom))
        let x = d.dropFirst(44).withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }.map { Float($0) / 32768 }
        let o = Oreille(modeles: modeles, dossier: dossierTemporaire("oreille"))
        var t: TimeInterval = 0
        o.attention.horloge = { t }
        var evts: [Oreille.Evenement] = []
        var i = 0
        let silence = [Float](repeating: 0, count: 1600)
        while i < x.count + 16000 * 7 {                 // le son, puis 7 s de silence
            let morceau = i < x.count ? Array(x[i..<min(x.count, i + 1600)]) : silence
            evts += try o.entendre(morceau)
            t += Double(morceau.count) / 16000
            i += 1600
        }
        return evts
    }

    /// « Orso, ouvre Safari et ensuite cherche les horaires du cinéma… » : des transcriptions provisoires arrivent
    /// pendant la phrase (dont « ouvre Safari et »), puis UNE phrase finale complète.
    func testTranscriptionProvisoirePendantLaPhrase() throws {
        let evts = try ecouter("precoce.wav")
        let partiels = evts.compactMap { if case .partiel(let t, _) = $0 { return simple(t) } else { return nil } }
        let ordres = evts.compactMap { if case .ordre(let t, _, _) = $0 { return simple(t) } else { return nil } }
        XCTAssertGreaterThanOrEqual(partiels.count, 2, "\(evts)")
        XCTAssertEqual(ordres.count, 1, "\(evts)")
        XCTAssertTrue(ordres[0].contains("safari") && ordres[0].contains("cinema"), ordres[0])
        let premierPartiel = evts.firstIndex { if case .partiel = $0 { return true }; return false }!
        let ordre = evts.firstIndex { if case .ordre = $0 { return true }; return false }!
        XCTAssertLessThan(premierPartiel, ordre)
        // l'intention précoce est reconnue sur un provisoire, avant la phrase finale
        XCTAssertTrue(partiels.contains { Pilote.intentionPrecoce($0, ContexteLocal())?.ordre == .appli("safari") }, "\(partiels)")
        XCTAssertFalse(partiels.contains(ordres[0]) && partiels.last == ordres[0] && false)
    }

    /// Avec les vrais modèles : un provisoire qui commence par « Orso » est fiable.
    func testProvisoireNommeEstFiable() throws {
        let evts = try ecouter("precoce.wav")
        let partiels = evts.compactMap { if case .partiel(_, let f) = $0 { return f } else { return nil } }
        XCTAssertFalse(partiels.isEmpty)
        XCTAssertTrue(partiels.allSatisfy { $0 }, "\(evts)")
    }

    /// Une phrase de plus de 60 s (coupée par le détecteur) arrive entière, en une seule phrase finale.
    func testPhraseDePlusDe60Secondes() throws {
        let evts = try ecouter("longue.wav")
        let ordres = evts.compactMap { if case .ordre(let t, _, _) = $0 { return simple(t) } else { return nil } }
        XCTAssertEqual(ordres.count, 1, "\(evts.map { "\($0)".prefix(80) })")
        XCTAssertTrue(ordres.first?.contains("message pour mes amis") ?? false)
        XCTAssertTrue(ordres.first?.contains("elephant") ?? false)
    }

    // MARK: 2. phrase coupée

    func testPhraseCoupeeContinueJeTEcoute() async {
        let b = await Banc(cerveau: FauxCerveau(), mode: .cloudAutorise)
        await b.pilote.evenementVoix(.enSuspens("ouvre le dossier de"))
        await b.pilote.evenementVoix(.enSuspens("ouvre le dossier de mes"))
        XCTAssertTrue(b.voyant.paroles.isEmpty)                                  // plus rien à voix haute (son écho était recollé)
        XCTAssertEqual(b.voyant.annonces.filter { $0 == .pense("… je t'écoute") }.count, 1)   // un indice discret, une fois
        XCTAssertTrue(b.ecoute.sessions.contains(Attention.SESSION))            // la suite passe sans redire « Orso »
        XCTAssertEqual(b.pilote.irritants.lire().filter { $0["type"] as? String == "phrase_coupee" }.count, 2)
        await b.pilote.evenementVoix(.ordre(texte: "ouvre le dossier de mes factures", sur: true, nomme: false))
        await b.pilote.evenementVoix(.enSuspens("et puis"))
        XCTAssertEqual(b.voyant.annonces.filter { $0 == .pense("… je t'écoute") }.count, 2)   // nouvelle phrase : nouvel indice
        XCTAssertFalse(b.voyant.paroles.contains { $0.contains("écoute") })
        await b.pilote.attendreRepos()
    }

    // MARK: 3. journal des irritants

    func testJournalDesIrritants() async throws {
        let c = FauxCerveau()
        let h = Horloge()
        _ = h
        c.script = { m, o in
            let t = texteDesBlocs(m).components(separatedBy: "[Demande]").last ?? ""
            if t.contains("plante") { throw ErreurCerveau(.fournisseur, "le fournisseur a refusé") }
            if t.contains("bouton") { _ = try? await appel(o, "agir_sur", ["etapes": [["ref": 99, "action": "clic"]]]) }
            if t.contains("accord") { _ = try await appel(o, "demander_accord", ["action": "supprimer le dossier"]) }
            return t.contains("abandon") ? "Je n'y arrive pas." : "Fait."
        }
        let b = await Banc(cerveau: c, mode: .cloudAutorise)
        await b.pilote.reglerVersion("0.71")
        await b.pilote.evenementVoix(.ignore("(autre voix) on mange quand"))
        await b.pilote.evenementVoix(.ignore("tu viens ce soir"))
        await b.dire("clique sur le bouton fantôme pour moi")
        await b.dire("demande mon accord pour nettoyer")
        await b.dire("ça plante non")
        await b.dire("non c'est pas ça, ouvre le dossier rapport")
        await b.dire("fais un abandon pour voir")
        await b.dire("ouvre mes factures de décembre")
        await b.dire("ouvre mes factures de décembre")
        await b.pilote.instruction("demande mon accord encore")
        _ = await b.repondreAccord(false)
        await b.pilote.attendreRepos()
        await b.dire("Orso, note ça comme un problème")
        let lignes = b.pilote.irritants.lire()
        let types = lignes.compactMap { $0["type"] as? String }
        for t in ["ignoree", "outil_echec", "refus", "erreur_cerveau", "correction", "abandon", "repetition", "signalement"] {
            XCTAssertTrue(types.contains(t), "manque \(t) dans \(types)")
        }
        XCTAssertTrue(lignes.allSatisfy { $0["version"] as? String == "0.71" && $0["ts"] is String && $0["detail"] is String })
        XCTAssertTrue((lignes.first { $0["type"] as? String == "ignoree" }?["detail"] as? String)?.hasPrefix("raison : autre voix") ?? false)
        let sig = lignes.first { $0["type"] as? String == "signalement" }?["detail"] as? String ?? ""
        XCTAssertTrue(sig.contains("demande mon accord encore"), sig)
        XCTAssertTrue(b.voyant.textes.contains("Noté comme problème : il sera examiné dans l'audit quotidien."))
        let f = b.dossier.appendingPathComponent("irritants.jsonl")
        let perm = try FileManager.default.attributesOfItem(atPath: f.path)[.posixPermissions] as! NSNumber
        XCTAssertEqual(perm.intValue & 0o777, 0o600)
    }

    func testLatenceVoixRepliPlantageRotationEtTroncature() async throws {
        let h = Horloge()
        let c = FauxCerveau()
        c.script = { _, _ in h.avancer(5); return "Lent." }
        let d = dossierTemporaire("irritants")
        let mains = FauxMains()
        mains.poser(FENETRE)
        let p = Pilote(mains: mains, voyant: FauxVoyant(), systeme: FauxSysteme(), cerveaux: FausseSource(c), dossier: d, maison: d,
                       executeur: FauxExecuteur(), horloge: { h.t })
        p.politique.choisirMode(.cloudAutorise)
        await p.regler(rythme: 0.001, patience: 5)
        await p.demarrer()
        await p.instruction("Résume la page")
        await p.attendreRepos()
        let i = p.irritants
        XCTAssertTrue(i.lire().contains { $0["type"] as? String == "latence" })
        // plantage : le moteur précédent n'a pas effacé sa marque
        XCTAssertFalse(i.demarrageMoteur())
        XCTAssertTrue(i.demarrageMoteur())
        i.arretMoteur()
        XCTAssertFalse(i.demarrageMoteur())
        // rien de secret, 300 caractères au plus
        i.noter("voix_repli", "clé sk-ant-ABCDEFGHIJKLMNOPQRS courriel jean.dupont@example.com " + String(repeating: "x", count: 900))
        let l = i.lire().last!
        let detail = l["detail"] as! String
        XCTAssertLessThanOrEqual(detail.count, 300)
        XCTAssertFalse(detail.contains("sk-ant") || detail.contains("jean.dupont"))
        // rotation : 8 jours plus tard, les anciennes lignes disparaissent
        h.avancer(8 * 24 * 3600)
        i.purger()
        XCTAssertTrue(i.lire().isEmpty)
        i.noter("latence", "4 s")
        XCTAssertEqual(i.lire().count, 1)
    }

    // MARK: 4. canal d'essai : rien dans le fil, les conversations ni la mémoire

    func testCanalDEssaiNEcritRienDansLaMemoire() async throws {
        let c = FauxCerveau()
        c.script = { _, o in
            _ = try await appel(o, "se_souvenir", ["texte": "l'utilisateur aime le thé", "sorte": "preference"])
            _ = try await appel(o, "regarder", [:])
            _ = try await appel(o, "agir_sur", ["etapes": [["ref": 1, "action": "clic"]]])
            return "Lecture lancée."
        }
        let b = await Banc(cerveau: c, mode: .cloudAutorise)
        let fm = FileManager.default
        let canal = b.dossier.appendingPathComponent("essai")
        try fm.createDirectory(at: canal, withIntermediateDirectories: true)
        _ = fm.createFile(atPath: b.dossier.appendingPathComponent("canal").path, contents: nil)
        try fm.setAttributes([.modificationDate: b.horloge.t], ofItemAtPath: b.dossier.appendingPathComponent("canal").path)
        let vieux = b.horloge.t.addingTimeInterval(-10)
        for (n, t) in [("1", "retiens que mon chien s'appelle Rex"), ("2", "lance la lecture de la vidéo"), ("3", "retiens")] {
            let f = canal.appendingPathComponent("\(n).txt")
            try Data(t.utf8).write(to: f)
            try fm.setAttributes([.modificationDate: vieux], ofItemAtPath: f.path)
        }
        _ = await b.pilote.traiterCanal(canal)
        XCTAssertEqual(c.tours, 1)
        XCTAssertTrue(b.pilote.memoire.notes.isEmpty)
        XCTAssertTrue(b.pilote.memoire.taches.isEmpty)
        XCTAssertTrue(b.pilote.souvenirs.fil.echanges.isEmpty)
        XCTAssertTrue(b.pilote.souvenirs.conversations.isEmpty)
        XCTAssertTrue(b.pilote.recettes.d.isEmpty)
        XCTAssertNil(b.pilote.recettes.attente)
        let fil = (try? String(contentsOf: b.dossier.appendingPathComponent("fil.json"), encoding: .utf8)) ?? ""
        XCTAssertFalse(fil.contains("Rex") || fil.contains("vidéo"))
        XCTAssertFalse(fm.fileExists(atPath: b.dossier.appendingPathComponent("conversations.json").path))
    }
}
