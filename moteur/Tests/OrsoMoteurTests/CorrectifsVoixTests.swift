import XCTest
@testable import OrsoMoteur

/// Correctifs de la relecture indépendante (22/12) : écho d'Orso, phrase coupée, accord, provisoires,
/// session, « stop » prioritaire, vie privée du journal des irritants.
final class CorrectifsVoixTests: XCTestCase {

    // MARK: 1. écho

    func testEchoRegles() {
        let h = Horloge()
        let e = EchoOrso(horloge: { h.t })
        e.noter("Il fait dix-huit degrés à Paris aujourd'hui, avec du soleil.")
        XCTAssertTrue(e.estEcho("il fait dix-huit degrés à Paris aujourd'hui"))
        XCTAssertTrue(e.estEcho("Il fait dix-huit degrés"))
        XCTAssertFalse(e.estEcho("quel temps fait-il à Lyon demain"))
        XCTAssertFalse(e.estEcho("oui"))
        XCTAssertFalse(e.estEcho("stop"))                                   // un mot : jamais un écho
        e.noter("Tu veux que j'ouvre Safari ou Chrome ?")
        XCTAssertFalse(e.estEcho("ouvre Safari"))                           // ta réponse reprend ses mots : c'est une demande
        e.noter("C'est ouvert.")
        XCTAssertTrue(e.estEcho("c'est ouvert"))
        e.noter("Je peux supprimer le dossier ?")
        XCTAssertTrue(e.estEcho("supprimer le dossier"))
        XCTAssertTrue(e.estEcho("je peux supprimer le dossier"))
        XCTAssertFalse(e.estEcho("oui supprime le dossier"))
        h.avancer(31)                                                        // au-delà de 30 s : plus un écho
        XCTAssertFalse(e.estEcho("je peux supprimer le dossier"))
    }

    /// Orso dit une réponse, le micro la renvoie : aucune nouvelle tâche, aucune précision, rien redit.
    func testOrsoDitUneReponseLeMicroLaRenvoieAucuneTache() async {
        let c = FauxCerveau()
        c.reponses = ["Il fait dix-huit degrés à Paris aujourd'hui, avec du soleil."]
        let b = await Banc(cerveau: c, mode: .cloudAutorise)
        await b.pilote.evenementVoix(.ordre(texte: "quel temps fait-il à Paris", sur: true, nomme: true))
        await b.pilote.attendreRepos()
        XCTAssertEqual(c.tours, 1)
        XCTAssertEqual(b.voyant.paroles.count, 1)                            // réponse dite à voix haute
        let dites = b.voyant.paroles.count
        let echo = "il fait dix-huit degrés à Paris aujourd'hui avec du soleil"
        await b.pilote.evenementVoix(.partiel(echo, fiable: true))
        await b.pilote.evenementVoix(.enSuspens("il fait dix-huit degrés à Paris et"))
        await b.pilote.evenementVoix(.ordre(texte: echo, sur: false, nomme: false))
        await b.pilote.attendreRepos()
        XCTAssertEqual(c.tours, 1)                                           // aucune nouvelle tâche
        XCTAssertTrue(c.precisions.isEmpty)
        XCTAssertEqual(b.voyant.paroles.count, dites)
        XCTAssertFalse(b.voyant.textes.contains(echo))                       // pas affiché comme ta phrase
        let echos = b.pilote.irritants.lire().filter { $0["type"] as? String == "echo" }
        XCTAssertEqual(echos.count, 3)
        XCTAssertFalse(echos.contains { ($0["detail"] as? String)?.contains("soleil") ?? true })
        // 31 s plus tard, la même phrase est de toi
        b.horloge.avancer(31)
        await b.pilote.evenementVoix(.ordre(texte: echo, sur: true, nomme: false))
        await b.pilote.attendreRepos()
        XCTAssertEqual(c.tours, 2)
    }

    /// Pendant une tâche : l'écho n'est pas pris pour une précision.
    func testEchoPendantUneTacheNEstPasUnePrecision() async throws {
        let c = FauxCerveau()
        let feu = Feu()
        c.script = { _, o in
            _ = try await appel(o, "demander_accord", ["action": "supprimer le dossier Brouillons"])
            await feu.attendre()
            return "Fini."
        }
        let b = await Banc(cerveau: c, mode: .cloudAutorise)
        await b.pilote.evenementVoix(.ordre(texte: "range mes brouillons", sur: true, nomme: true))
        try await attendre { await b.pilote.accordEnAttente != nil }
        XCTAssertTrue(b.voyant.paroles.contains("Je peux supprimer le dossier Brouillons ?"))
        // le micro renvoie la question : ni refus, ni précision
        await b.pilote.evenementVoix(.ordre(texte: "je peux supprimer le dossier brouillons", sur: false, nomme: false))
        let toujours = await b.pilote.accordEnAttente
        XCTAssertNotNil(toujours)
        XCTAssertTrue(c.precisions.isEmpty)
        _ = await b.repondreAccord(true)
        await feu.ouvrir()
        await b.pilote.attendreRepos()
        XCTAssertFalse(b.pilote.irritants.lire().contains { $0["type"] as? String == "refus" })
    }

    /// Micro sans traitement vocal : ignoré tant qu'Orso parle et 0,8 s après (mesuré sur le son), sauf « stop ».
    func testSourdineMicroSansTraitement() {
        var s = SourdineMicro()
        XCTAssertTrue(s.laisser(.ordre(texte: "ouvre Safari", sur: true, nomme: true), maintenant: 5))   // Orso n'a jamais parlé
        s.observer(parle: true, maintenant: 10)
        s.observer(parle: false, maintenant: 10.3)
        XCTAssertFalse(s.laisser(.ordre(texte: "il fait beau", sur: false, nomme: false), maintenant: 10.1))
        XCTAssertFalse(s.laisser(.partiel("il fait", fiable: true), maintenant: 10.5))
        XCTAssertFalse(s.laisser(.enSuspens("il fait beau et"), maintenant: 11.0))
        XCTAssertTrue(s.laisser(.stop, maintenant: 10.1))                    // « stop » passe toujours
        XCTAssertFalse(s.laisser(.ordre(texte: "x y", sur: true, nomme: true), maintenant: 11.35))   // 0,6 s (fin de phrase) + 0,8 s
        XCTAssertTrue(s.laisser(.ordre(texte: "ouvre Safari", sur: true, nomme: true), maintenant: 11.5))
    }

    /// L'oreille jette l'écho AVANT de recoller une phrase en suspens (qui garde son texte et attend sa vraie suite).
    func testOreilleJetteLEchoAvantLeRecollage() throws {
        let modeles = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ORSO_MODELES"] ?? "/home/claude/modeles")
        let sons = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("sons")
        try XCTSkipUnless(Oreille.installes(modeles), "modèles absents")
        let f = sons.appendingPathComponent("conversation.wav")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: f.path), "son absent")
        let d = try Data(contentsOf: f)
        let x = d.dropFirst(44).withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }.map { Float($0) / 32768 }
        let o = Oreille(modeles: modeles, dossier: dossierTemporaire("echo"))
        var t: TimeInterval = 0
        o.attention.horloge = { t }
        o.attention.ouvrirSession()
        o.estEcho = { _ in true }                   // tout ce qui est entendu est l'écho d'Orso
        o.partielsActifs = true
        o.enAttente = ("ouvre le dossier de", 0, true, true, true)
        var evts: [Oreille.Evenement] = []
        var i = 0
        let silence = [Float](repeating: 0, count: 1600)
        while i < x.count + 16000 * 2 {
            let morceau = i < x.count ? Array(x[i..<min(x.count, i + 1600)]) : silence
            evts += try o.entendre(morceau)
            t += Double(morceau.count) / 16000
            i += 1600
            if o.enAttente != nil { o.enAttente!.quand = t }        // la phrase en suspens reste en attente
        }
        XCTAssertFalse(evts.contains { if case .ordre = $0 { return true }; if case .partiel = $0 { return true }; return false }, "\(evts)")
        XCTAssertTrue(evts.contains { if case .ignore(let s) = $0 { return s.hasPrefix("(écho) ") }; return false }, "\(evts)")
        XCTAssertEqual(o.enAttente?.texte, "ouvre le dossier de")             // rien n'a été recollé
    }

    // MARK: 3. accord

    func testAccordPhraseNiOuiNiNonRedemandeUneFoisSansRefuser() async throws {
        let c = FauxCerveau()
        let resultat = Resultat()
        c.script = { _, o in
            let r = try await appel(o, "demander_accord", ["action": "vider la corbeille"])
            await resultat.mettre(r)
            return "Fini."
        }
        let b = await Banc(cerveau: c, mode: .cloudAutorise)
        await b.pilote.evenementVoix(.ordre(texte: "fais le ménage", sur: true, nomme: true))
        try await attendre { await b.pilote.accordEnAttente != nil }
        await b.pilote.evenementVoix(.ordre(texte: "euh c'est quoi déjà la corbeille", sur: true, nomme: false))
        let encore = await b.pilote.accordEnAttente
        XCTAssertNotNil(encore)                                              // pas un refus
        XCTAssertTrue(b.voyant.paroles.contains("Oui ou non ?"))             // redemandé, court
        XCTAssertTrue(c.precisions.isEmpty)
        await b.pilote.evenementVoix(.ordre(texte: "oui", sur: true, nomme: false))
        await b.pilote.attendreRepos()
        let r = await resultat.valeur
        XCTAssertFalse(r.lowercased().contains("refus"), r)
        XCTAssertTrue(b.pilote.irritants.lire().contains { $0["type"] as? String == "accord_relance" })
    }

    func testAccordDeuxiemePhraseNiOuiNiNonDevientUnePrecision() async throws {
        let c = FauxCerveau()
        let feu = Feu()
        c.script = { _, o in
            _ = try await appel(o, "demander_accord", ["action": "vider la corbeille"])
            await feu.attendre()
            return "Fini."
        }
        let b = await Banc(cerveau: c, mode: .cloudAutorise)
        await b.pilote.evenementVoix(.ordre(texte: "fais le ménage", sur: true, nomme: true))
        try await attendre { await b.pilote.accordEnAttente != nil }
        await b.pilote.evenementVoix(.ordre(texte: "attends voir", sur: true, nomme: false))      // « attends » : un non
        let apresNon = await b.pilote.accordEnAttente
        XCTAssertNil(apresNon)
        await feu.ouvrir()
        await b.pilote.attendreRepos()
        // nouvel accord : une relance, puis la 2ᵉ phrase vaut correction (comme avant)
        let feu2 = Feu()
        c.script = { _, o in
            _ = try await appel(o, "demander_accord", ["action": "vider la corbeille"])
            await feu2.attendre()
            return "Fini."
        }
        await b.pilote.evenementVoix(.ordre(texte: "refais le ménage", sur: true, nomme: true))
        try await attendre { await b.pilote.accordEnAttente != nil }
        await b.pilote.evenementVoix(.ordre(texte: "et les téléchargements aussi", sur: true, nomme: false))
        let apres1 = await b.pilote.accordEnAttente
        XCTAssertNotNil(apres1)
        await b.pilote.evenementVoix(.ordre(texte: "plutôt les téléchargements", sur: true, nomme: false))
        let apres2 = await b.pilote.accordEnAttente
        XCTAssertNil(apres2)
        XCTAssertTrue(c.precisions.contains("plutôt les téléchargements"))
        await feu2.ouvrir()
        await b.pilote.attendreRepos()
    }

    func testQuestionDAccordMuetteApresTaisToi() async throws {
        let c = FauxCerveau()
        c.script = { _, o in _ = try await appel(o, "demander_accord", ["action": "vider la corbeille"]); return "Fini." }
        let b = await Banc(cerveau: c, mode: .cloudAutorise)
        await b.pilote.evenementVoix(.ordre(texte: "tais-toi", sur: true, nomme: true))
        await b.pilote.evenementVoix(.ordre(texte: "fais le ménage", sur: true, nomme: true))
        try await attendre { await b.pilote.accordEnAttente != nil }
        await b.pilote.evenementVoix(.ordre(texte: "c'est quoi déjà", sur: true, nomme: false))
        XCTAssertTrue(b.voyant.paroles.isEmpty, "\(b.voyant.paroles)")      // ni la question ni la relance à voix haute
        XCTAssertTrue(b.voyant.textes.contains { $0.contains("vider la corbeille") })   // la question reste dans la bulle
        _ = await b.repondreAccord(false)
        await b.pilote.attendreRepos()
        try? FileManager.default.removeItem(at: b.dossier.appendingPathComponent("voix_coupee"))
    }

    // MARK: 4. provisoires

    func testProvisoireNonFiableNeLanceRien() async {
        let b = await Banc(cerveau: nil)
        await b.pilote.evenementVoix(.partiel("Ouvre Safari et ensuite cherche", fiable: false))   // voix de fond, sans le nom
        XCTAssertTrue(b.mains.ouverts.isEmpty)
        await b.pilote.evenementVoix(.partiel("Ouvre Safari et ensuite cherche", fiable: true))
        XCTAssertEqual(b.mains.ouverts, ["safari"])
    }

    func testProvisoireNeRetientPasLesActionsEtEstVideSurIgnoreStopEtRetourAnticipe() async {
        let b = await Banc(cerveau: nil)
        await b.pilote.evenementVoix(.partiel("Ouvre Safari et puis", fiable: true))
        let p = await b.pilote.paroleLe
        XCTAssertEqual(p, .distantPast)                                      // un provisoire ne compte pas comme « tu parles »
        XCTAssertEqual(b.mains.ouverts, ["safari"])
        await b.pilote.evenementVoix(.ignore("ouvre safari et puis"))
        var reste = await b.pilote.precoce
        XCTAssertNil(reste)
        await b.pilote.evenementVoix(.partiel("Ouvre Finder et puis", fiable: true))
        await b.pilote.evenementVoix(.stop)
        reste = await b.pilote.precoce
        XCTAssertNil(reste)
        // retour anticipé (réglage de la voix) : le lancé ne se raccroche pas à la phrase suivante
        await b.pilote.evenementVoix(.partiel("Ouvre Music et puis", fiable: true))
        await b.pilote.instruction("parle-moi", parVoix: true)
        reste = await b.pilote.precoce
        XCTAssertNil(reste)
        await b.pilote.evenementVoix(.ordre(texte: "Ouvre Music", sur: true, nomme: true))
        await b.pilote.attendreRepos()
        XCTAssertEqual(b.mains.ouverts.filter { $0 == "music" }.count, 2)    // rouvert : rien n'était plus « déjà fait »
    }

    // MARK: 5. session

    func testSessionProlongeeSeulementParTaVoixOuLeNom() {
        var t: TimeInterval = 0
        let a = Attention()
        a.horloge = { t }
        a.ouvrirSession()
        t = 800                                                              // il reste 100 s
        // empreinte apprise, voix non reconnue, sans le nom : passe (conversation ouverte) mais ne prolonge pas
        XCTAssertTrue(a.analyser("et la météo de demain", voixSure: false, voixConnue: true).pourMoi)
        XCTAssertEqual(a.finSession, 900)
        XCTAssertTrue(a.analyser("ouvre Netflix", voixSure: false, voixConnue: true).pourMoi)
        XCTAssertEqual(a.finSession, 900)
        // ta voix reconnue : prolonge
        _ = a.analyser("et la météo de demain", voixSure: true, voixConnue: true)
        XCTAssertEqual(a.finSession, 800 + Attention.SESSION)
        // nommé : prolonge
        t = 1600
        _ = a.analyser("Orso, et après-demain", voixSure: false, voixConnue: true)
        XCTAssertEqual(a.finSession, 1600 + Attention.SESSION)
        // aucune empreinte encore apprise : comme avant, toute phrase prolonge
        t = 2400
        _ = a.analyser("et la météo de demain", voixSure: false, voixConnue: false)
        XCTAssertEqual(a.finSession, 2400 + Attention.SESSION)
        // hors conversation, sans le nom (23/12) : une voix inconnue (télé) ne lance plus rien, même « ouvre Netflix » ;
        // avant l'inscription, la phrase est seulement notée ; ta voix reconnue, elle, passe et ouvre la conversation
        let b = Attention()
        var u: TimeInterval = 0
        b.horloge = { u }
        XCTAssertFalse(b.analyser("ouvre Netflix", voixSure: false, voixConnue: true).pourMoi)
        XCTAssertFalse(b.enSession)
        u = 1
        let avant = b.analyser("ouvre Netflix", voixSure: false, voixConnue: false)
        XCTAssertFalse(avant.pourMoi)
        XCTAssertTrue(avant.sansNomAvantVoix)
        XCTAssertFalse(b.enSession)
        XCTAssertTrue(b.analyser("ouvre Netflix", voixSure: true, voixConnue: true).pourMoi)
        XCTAssertTrue(b.enSession)
    }

    // MARK: 6. « stop » prioritaire

    func testStopImmediatMemeQuandUnePhraseEstEnTraitement() async throws {
        let dossier = dossierTemporaire("stop")
        let mains = FauxMains()
        mains.poser(FENETRE)
        let lente = SourceLente()
        let voyant = VoyantTelephones(bulle: FauxVoyant())
        let pilote = Pilote(mains: mains, voyant: voyant, systeme: FauxSysteme(), cerveaux: lente,
                            dossier: dossier, maison: dossier, executeur: FauxExecuteur())
        pilote.politique.choisirMode(.cloudAutorise)
        await pilote.regler(rythme: 0.001, patience: 5)
        await pilote.demarrer()
        let p = PasserelleServeur(pilote: pilote, voyant: voyant, jeton: String(repeating: "j", count: 40))
        let boucle = Task { await p.boucleEvenements() }
        await p.distribuer([.ordre(texte: "raconte-moi une longue histoire", sur: true, nomme: true)], micro: .mac)
        try await attendre { lente.demandes >= 1 }                          // le Pilote est pris dans cette phrase
        await p.distribuer([.ordre(texte: "et une autre après", sur: true, nomme: false)], micro: .mac)
        let debut = Date()
        await p.distribuer([.stop], micro: .mac)
        XCTAssertLessThan(Date().timeIntervalSince(debut), 1)
        XCTAssertEqual(mains.arrets, 1)                                      // arrêté tout de suite
        lente.feu.ouvrir()
        try await Task.sleep(nanoseconds: 200_000_000)
        await pilote.attendreRepos()
        XCTAssertEqual(lente.demandes, 1)                                    // la phrase d'après n'a jamais été traitée
        XCTAssertEqual(lente.cerveau.tours, 0)                               // ni l'une ni l'autre n'est partie au cerveau
        boucle.cancel()
    }

    // MARK: 7. vie privée du journal des irritants

    func testIrritantsVieePrivee() async throws {
        let c = FauxCerveau()
        c.reponses = ["Je n'y arrive pas : ton solde est de 1234 euros."]
        let b = await Banc(cerveau: c, mode: .cloudAutorise)
        await b.pilote.evenementVoix(.ignore("(autre voix) on mange chez Paul ce soir"))
        await b.pilote.evenementVoix(.ignore("tu viens au cinéma"))
        await b.dire("range mes fichiers de banque")
        let lignes = b.pilote.irritants.lire()
        let ignorees = lignes.filter { $0["type"] as? String == "ignoree" }.compactMap { $0["detail"] as? String }
        XCTAssertEqual(ignorees, ["raison : autre voix — 26 caractères", "raison : pas adressée à Orso — 18 caractères"])
        let abandon = lignes.filter { $0["type"] as? String == "abandon" }.compactMap { $0["detail"] as? String }
        XCTAssertFalse(abandon.isEmpty)
        XCTAssertFalse(abandon.contains { $0.contains("1234") || $0.contains("solde") }, "\(abandon)")
        // diagnostic actif : le texte est gardé
        _ = FileManager.default.createFile(atPath: b.dossier.appendingPathComponent("diagnostic").path, contents: nil)
        try FileManager.default.setAttributes([.modificationDate: b.horloge.t], ofItemAtPath: b.dossier.appendingPathComponent("diagnostic").path)
        await b.pilote.evenementVoix(.ignore("tu viens au cinéma"))
        XCTAssertTrue((b.pilote.irritants.lire().last?["detail"] as? String)?.hasSuffix("tu viens au cinéma") ?? false)
        // caviardage à l'oral
        b.pilote.irritants.noter("signalement", "mon mot de passe est Soleil42 et le code c'est 4821, mon pin est 0000")
        let d = b.pilote.irritants.lire().last?["detail"] as? String ?? ""
        XCTAssertFalse(d.contains("Soleil42") || d.contains("4821") || d.contains("0000"), d)
        XCTAssertTrue(d.contains("[masqué]"))
        // « oublie tout » efface aussi le journal
        await b.dire("oublie tout")
        XCTAssertFalse(FileManager.default.fileExists(atPath: b.dossier.appendingPathComponent("irritants.jsonl").path))
        XCTAssertTrue(b.pilote.irritants.lire().isEmpty)
    }
}

actor Resultat {
    var valeur = ""
    func mettre(_ v: String) { valeur = v }
}

/// Un routeur qui met longtemps à répondre (le Pilote reste pris dans la phrase).
final class SourceLente: SourceCerveaux, @unchecked Sendable {
    let cerveau = FauxCerveau()
    let feu = FeuSimple()
    private let v = NSLock()
    private var _demandes = 0
    var demandes: Int { v.withLock { _demandes } }
    func cerveauPour(tache: String) async -> Cerveau? {
        v.withLock { _demandes += 1 }
        await feu.attendre()
        return cerveau
    }
}

final class FeuSimple: @unchecked Sendable {
    private let v = NSLock()
    private var ouvert = false
    func ouvrir() { v.withLock { ouvert = true } }
    func attendre() async {
        while !v.withLock({ ouvert }) { try? await Task.sleep(nanoseconds: 5_000_000) }
    }
}
