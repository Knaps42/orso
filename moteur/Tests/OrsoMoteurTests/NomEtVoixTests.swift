import XCTest
@testable import OrsoMoteur

// Constats du 23/12 sur le Mac (v0.83) : voix jamais inscrite (le nom mal transcrit bloquait l'apprentissage),
// « as », « os », « Ours », « Or saute »… pour « Orso », télé souvent allumée.

// MARK: 1. le nom et ses variantes

final class NomVariantesTests: XCTestCase {
    func avis(_ t: String, _ a: Attention = Attention(nom: "Orso")) -> Attention.Avis { a.analyser(t) }

    func testVariantesSuiviesDUneDemande() {
        let cas = ["Or so, ouvre Safari": "ouvre Safari", "Orsa, ouvre Safari.": "ouvre Safari", "Orsaud ouvre Safari": "ouvre Safari",
                   "Ours, ouvre Safari.": "ouvre Safari", "Ourso, mets de la musique": "mets de la musique",
                   "Or saute, quelle heure est-il ?": "quelle heure est-il", "Hors-so, lance la calculette": "lance la calculette",
                   "Orso ouvre Safari": "ouvre Safari", "Os, ouvre Safari": "ouvre Safari", "As, ouvre Safari.": "ouvre Safari",
                   "Os, tu peux ouvrir Safari ?": "tu peux ouvrir Safari", "Dis Ours, cherche la météo": "cherche la météo",
                   "Orsotte, ferme la fenêtre": "ferme la fenêtre"]
        for (t, phrase) in cas {
            let r = avis(t)
            XCTAssertTrue(r.pourMoi, t)
            XCTAssertTrue(r.nomme, t)
            XCTAssertEqual(r.phrase, phrase, t)
        }
    }

    func testVarianteSureSansFormuleDeDemande() {
        // une variante sûre (même squelette que « Orso ») passe comme le nom, même sans verbe de commande
        XCTAssertEqual(avis("Or so, la météo de demain").phrase, "la météo de demain")
        XCTAssertEqual(avis("Orsa, la météo de demain").phrase, "la météo de demain")
        XCTAssertEqual(avis("Or ça, quelle heure est-il ?").phrase, "quelle heure est-il")     // vu avec Parakeet
    }

    func testMotIsoleOuvreLaConversation() {
        for t in ["As.", "Os ?", "Orso", "Ours", "Or so ?", "Orsa"] {
            let a = Attention(nom: "Orso")
            let r = a.analyser(t)
            XCTAssertTrue(r.pourMoi, t)
            XCTAssertEqual(r.phrase, "", t)                 // → « oui ? » discret
            XCTAssertTrue(a.enSession, t)
        }
    }

    func testVariantesFaiblesSansDemandeRefusees() {
        for t in ["Ours polaire au pôle Nord", "Os de poulet grillé", "As tu vu le match hier", "As-tu vu le match ?",
                  "Hors de question qu'on y aille", "Ours est un animal"] {
            XCTAssertFalse(avis(t).pourMoi, t)
        }
        // « as tu… » c'est le verbe avoir : ni un nom, ni un nom raté
        XCTAssertFalse(avis("As tu vu le match hier").nomProche)
        XCTAssertFalse(prononciation("Orsay") == "orso" || squeletteLarge("Orsay") == "orso")
    }

    func testEnConversationUneVarianteFaibleNeCoupePasLaPhrase() {
        let a = Attention(nom: "Orso")
        a.ouvrirSession()
        XCTAssertEqual(a.analyser("As tu vu ça").phrase, "As tu vu ça")
        XCTAssertEqual(a.analyser("Ours, ouvre Safari").phrase, "ouvre Safari")
    }

    func testSquelettes() {
        for m in ["Ours", "Ourso", "orsaute", "Orsotte", "orso", "Orsault", "horsso"] { XCTAssertEqual(squeletteLarge(m), "orso", m) }
        for m in ["Orsay", "or", "os", "ordinateur", "orange"] { XCTAssertNotEqual(squeletteLarge(m), "orso", m) }
        XCTAssertEqual(distance("orzo", "orso"), 1)
    }

    /// Point 4 : une phrase qui commence presque par le nom mais refusée est signalée (journal des irritants).
    func testNomProcheMaisRefuse() {
        for t in ["Orzo, la météo de demain", "Ours polaire", "Arso, quelle heure", "Os de poulet"] {
            let r = avis(t)
            XCTAssertFalse(r.pourMoi, t)
            XCTAssertTrue(r.nomProche, t)
        }
        XCTAssertFalse(avis("Hier il a plu sur Paris").nomProche)
        XCTAssertFalse(avis("As you can see the market is going down today").nomProche)     // anglais de la télé : trop long
    }

    func testNomFortOuFaible() {
        let a = Attention(nom: "Orso")
        XCTAssertTrue(a.nomFort("Or so, ouvre Safari"))
        XCTAssertFalse(a.nomFort("Ours, ouvre Safari"))
        XCTAssertFalse(a.nomFort("As, ouvre Safari"))
    }
}

// MARK: 2-3. conversation de confiance, écoute sans le nom

final class EcouteSansNomTests: XCTestCase {
    func testConfiance() {
        let a = Attention(nom: "Orso")
        _ = a.analyser("Orso, ouvre Safari")
        XCTAssertTrue(a.sessionDeConfiance)
        a.fermerSession()
        _ = a.analyser("Os.")                              // nom faible seul : conversation ouverte, pas de confiance
        XCTAssertTrue(a.enSession)
        XCTAssertFalse(a.sessionDeConfiance)
        _ = a.analyser("Orso, et le son")                  // le nom sûr la rend de confiance
        XCTAssertTrue(a.sessionDeConfiance)
        let b = Attention(nom: "Orso")
        _ = b.analyser("Tu peux ouvrir mes mails ?", voixSure: true, voixConnue: true)
        XCTAssertTrue(b.enSession)
        XCTAssertFalse(b.sessionDeConfiance)               // ouverte par la voix seule : n'apprend rien de plus
        b.ouvrirSession(confiance: true)                   // raccourci ⌘⌘
        XCTAssertTrue(b.sessionDeConfiance)
        var t: TimeInterval = 0
        let c = Attention(nom: "Orso"); c.horloge = { t }
        c.ouvrirSession(confiance: true)
        t = 1000
        c.ouvrirSession()                                  // nouvelle conversation, ouverte autrement
        XCTAssertFalse(c.sessionDeConfiance)
    }

    func testRaccourciOuvreUneConversationDeConfiance() async throws {
        let dossier = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dossier, withIntermediateDirectories: true)
        let o = Oreille(modeles: dossier, dossier: dossier)
        let b = await Banc(cerveau: nil)
        let p = PasserelleServeur(pilote: b.pilote, voyant: VoyantTelephones(bulle: b.voyant), jeton: "x", oreille: o)
        let ouverte = await p.session("basculer")
        XCTAssertTrue(ouverte)
        XCTAssertTrue(o.attention.sessionDeConfiance)
    }

    func testVoixInscriteSansNom() {
        // ta voix reconnue : toute phrase qui s'adresse à un assistant passe, sans le nom
        for t in ["Tu peux ouvrir mes mails ?", "Quelle heure est-il", "Mets le son plus fort", "Ouvre Netflix", "Pourquoi le ciel est bleu ?"] {
            XCTAssertTrue(Attention(nom: "Orso").analyser(t, voixSure: true, voixConnue: true).pourMoi, t)
        }
        // la télé (voix connue mais pas la tienne) reste ignorée, sans note « voix pas apprise »
        for t in ["Tu peux ouvrir mes mails ?", "Ouvre Netflix", "Hier il a plu"] {
            let r = Attention(nom: "Orso").analyser(t, voixSure: false, voixConnue: true)
            XCTAssertFalse(r.pourMoi, t)
            XCTAssertFalse(r.sansNomAvantVoix, t)
        }
        // ta voix, mais une phrase qui ne parle pas à un assistant : ignorée
        XCTAssertFalse(Attention(nom: "Orso").analyser("Hier j'ai mangé des pâtes", voixSure: true, voixConnue: true).pourMoi)
    }

    func testAvantInscriptionRienNeSeLanceMaisCestNote() {
        let r = Attention(nom: "Orso").analyser("Ouvre Netflix", voixSure: false, voixConnue: false)
        XCTAssertFalse(r.pourMoi)
        XCTAssertTrue(r.sansNomAvantVoix)
        XCTAssertFalse(Attention(nom: "Orso").analyser("Il a plu hier", voixSure: false, voixConnue: false).sansNomAvantVoix)
    }

    func testPasMoi() {
        for t in ["c'est pas moi", "Non, c'est pas moi.", "je parlais pas à toi", "Non je te parlais pas", "c'était la télé",
                  "Orso, c'est pas à toi", "pas à toi", "ce n'était pas moi"] {
            XCTAssertTrue(pasMoi(t), t)
        }
        for t in ["c'est moi qui l'ai dit", "pas mal", "ouvre la télé"] { XCTAssertFalse(pasMoi(t), t) }
    }
}

// MARK: 2. apprentissage de la voix (empreintes de synthèse, sans modèles)

final class ApprentissageVoixTests: XCTestCase {
    var dossier: URL!
    var t: TimeInterval = 0

    override func setUp() {
        dossier = FileManager.default.temporaryDirectory.appendingPathComponent("orso-voix-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: dossier, withIntermediateDirectories: true)
        t = 0
    }

    func oreille() -> Oreille {
        let o = Oreille(modeles: dossier, dossier: dossier)
        o.attention.horloge = { [unowned self] in self.t }
        return o
    }

    /// Une « voix » : un vecteur de base et de petites variations (comme d'une phrase à l'autre).
    func voix(_ graine: Int, _ i: Int) -> [Float] {
        var g = UInt64(graine * 7919 + 13)
        func alea() -> Float { g = g &* 6364136223846793005 &+ 1442695040888963407; return Float(Int64(bitPattern: g >> 11) % 2000) / 1000 - 1 }
        let base = (0..<192).map { _ in alea() }
        var h = UInt64(i * 104729 + graine)
        let bruit = (0..<192).map { _ -> Float in h = h &* 6364136223846793005 &+ 1; return Float(Int64(bitPattern: h >> 11) % 2000) / 1000 - 1 }
        return normaliser(zip(base, bruit).map { $0 + 0.35 * $1 })
    }

    func testQuatrePhrasesCoherentesSuffisent() throws {
        let o = oreille()
        XCTAssertEqual(o.apprendre(voix(1, 1)), [])
        XCTAssertEqual(o.apprendre(voix(2, 1)), [])               // une phrase de télé glissée au milieu
        XCTAssertEqual(o.apprendre(voix(1, 2)), [])
        XCTAssertEqual(o.apprendre(voix(1, 3)), [])
        XCTAssertNil(o.profil)
        XCTAssertEqual(o.apprendre(voix(1, 4)), [.voixApprise])  // la 4ᵉ de la même voix : inscrite
        let p = try XCTUnwrap(o.profil)
        XCTAssertGreaterThan(ressemblance(p, voix(1, 9)), Oreille.SEUIL)
        XCTAssertLessThan(ressemblance(p, voix(2, 9)), Oreille.SEUIL)
        let f = dossier.appendingPathComponent("voix_mac.json")
        let perm = try FileManager.default.attributesOfItem(atPath: f.path)[.posixPermissions] as? Int
        XCTAssertEqual(perm, 0o600)
        XCTAssertTrue(oreille().voixConnue)                         // relue au redémarrage
    }

    func testPhrasesRetenuesSurviventAuRedemarrage() throws {
        let o = oreille()
        _ = o.apprendre(voix(1, 1)); _ = o.apprendre(voix(1, 2))
        let perm = try FileManager.default.attributesOfItem(atPath: dossier.appendingPathComponent("voix_mac.json").path)[.posixPermissions] as? Int
        XCTAssertEqual(perm, 0o600)
        let o2 = oreille()
        XCTAssertFalse(o2.voixConnue)
        XCTAssertEqual(o2.appris.count, 2)
        _ = o2.apprendre(voix(1, 3))
        XCTAssertEqual(o2.apprendre(voix(1, 4)), [.voixApprise])
    }

    func testMiseAJourProgressive() throws {
        let o = oreille()
        for i in 1...4 { _ = o.apprendre(voix(1, i)) }
        let avant = try XCTUnwrap(o.profil)
        XCTAssertEqual(o.apprendre(voix(1, 5)), [])
        let apres = try XCTUnwrap(o.profil)
        XCTAssertNotEqual(avant, apres)
        XCTAssertGreaterThan(ressemblance(avant, apres), 0.97)     // elle suit ta voix doucement
    }

    func ouvrirParLeNom(_ o: Oreille) { _ = o.attention.analyser("Orso, ouvre Safari") }

    func candidate(_ o: Oreille, _ texte: String, _ v: [Float], duree: Double = 2, nomme: Bool = false, raccourci: Bool = false) {
        o.noterCandidate([], v, texte: texte, duree: duree, nomme: nomme, s: simple(texte), question: texte.hasSuffix("?"), maintenant: t,
                         raccourci: raccourci)
    }

    func testSeulesLesPhrasesUtilesEtNonDementiesSontApprises() {
        let o = oreille()
        ouvrirParLeNom(o)
        candidate(o, "ouvre Safari", voix(1, 1), nomme: true)
        candidate(o, "mets le son plus fort", voix(1, 2))
        o.voixUtile("ouvre Safari")                                // a donné une action
        t = 10
        XCTAssertEqual(o.validerApprentissage(), [])
        XCTAssertTrue(o.appris.isEmpty)                            // délai de validation pas encore passé
        t = 25
        _ = o.validerApprentissage()
        XCTAssertEqual(o.appris.count, 1)                          // seule la phrase utile
        // « c'est pas moi » avant la fin du délai : jamais apprise
        candidate(o, "cherche la météo", voix(1, 3))
        o.voixUtile("cherche la météo")
        t = 30
        o.rejeterVoix()
        t = 60
        _ = o.validerApprentissage()
        XCTAssertEqual(o.appris.count, 1)
    }

    func testConditionsDApprentissage() {
        let o = oreille()
        // conversation pas ouverte par toi (aucune) : rien
        candidate(o, "ouvre Safari", voix(1, 1), nomme: true)
        XCTAssertTrue(o.candidates.isEmpty)
        ouvrirParLeNom(o)
        candidate(o, "ouvre Safari", voix(1, 1), duree: 1.0, nomme: true)        // trop courte
        XCTAssertTrue(o.candidates.isEmpty)
        candidate(o, "hier il a plu sur Paris", voix(1, 1))                      // ne s'adresse pas à Orso
        XCTAssertTrue(o.candidates.isEmpty)
        o.orsoParleT = t - 1                                                     // Orso parlait pendant la phrase
        candidate(o, "ouvre Safari", voix(1, 1), nomme: true)
        XCTAssertTrue(o.candidates.isEmpty)
        o.orsoParleT = -.infinity
        o.tiersRecents = [t - 5, t - 3]                                          // télé dominante
        candidate(o, "ouvre Safari", voix(1, 1), nomme: true)
        XCTAssertTrue(o.candidates.isEmpty)
        o.tiersRecents = []
        candidate(o, "c'est pas moi", voix(1, 1), nomme: true)
        XCTAssertTrue(o.candidates.isEmpty)
        candidate(o, "ouvre Safari", voix(1, 1), duree: 1.2, nomme: true)
        XCTAssertEqual(o.candidates.count, 1)
        // ⌘⌘ : conversation de confiance aussi ; avant l'inscription, seule sa première phrase compte (sans le nom)
        o.attention.fermerSession()
        o.attention.raccourci()
        candidate(o, "quelle heure est-il ?", voix(1, 2), raccourci: true)
        XCTAssertEqual(o.candidates.count, 2)
        candidate(o, "et demain ?", voix(1, 3))                                  // la suivante, sans le nom : non
        XCTAssertEqual(o.candidates.count, 2)
        // voix déjà inscrite : une autre voix ne la fait jamais évoluer
        for i in 1...4 { _ = o.apprendre(voix(1, i)) }
        XCTAssertTrue(o.voixConnue)
        XCTAssertTrue(o.candidates.isEmpty)                                      // inscrite : on repart de zéro
        candidate(o, "ouvre mes mails", voix(2, 1))
        XCTAssertTrue(o.candidates.isEmpty)
        candidate(o, "ouvre mes mails", voix(1, 7))
        XCTAssertEqual(o.candidates.count, 1)
    }

    func testApprendsMaVoix() throws {
        let o = oreille()
        XCTAssertTrue(o.demarrerInscription())
        XCTAssertEqual(o.phraseInscription([], voix(1, 1), texte: "Oui.", duree: 0.4, maintenant: t), [])      // trop courte
        XCTAssertEqual(o.phraseInscription([], voix(1, 1), texte: "Quelle heure est-il", duree: 1.0, maintenant: t), [.inscription(reste: 2)])
        XCTAssertEqual(o.phraseInscription([], voix(1, 2), texte: "Ouvre mes mails", duree: 1.0, maintenant: t), [.inscription(reste: 1)])
        XCTAssertEqual(o.phraseInscription([], voix(1, 3), texte: "Bonjour c'est moi", duree: 1.0, maintenant: t), [.voixApprise])
        XCTAssertTrue(o.voixConnue)
        XCTAssertFalse(o.inscriptionEnCours)
        XCTAssertNil(o.phraseInscription([], voix(1, 4), texte: "Ouvre Safari", duree: 1.0, maintenant: t))   // terminé
        // voix mélangées : recommence ; « stop » annule
        try FileManager.default.removeItem(at: dossier.appendingPathComponent("voix_mac.json"))
        let o2 = oreille()
        o2.demarrerInscription()
        _ = o2.phraseInscription([], voix(1, 1), texte: "Quelle heure est-il", duree: 1.0, maintenant: t)
        _ = o2.phraseInscription([], voix(2, 1), texte: "Ouvre mes mails", duree: 1.0, maintenant: t)
        XCTAssertEqual(o2.phraseInscription([], voix(3, 1), texte: "Bonjour", duree: 1.0, maintenant: t), [.inscriptionRatee])
        XCTAssertFalse(o2.voixConnue)
        XCTAssertTrue(o2.inscriptionEnCours)
        XCTAssertEqual(o2.phraseInscription([], voix(1, 1), texte: "Stop.", duree: 1.0, maintenant: t), [.stop])
        XCTAssertFalse(o2.inscriptionEnCours)
        // expirée au bout de 2 min
        o2.demarrerInscription()
        t = 200
        XCTAssertNil(o2.phraseInscription([], voix(1, 1), texte: "Quelle heure est-il", duree: 1.0, maintenant: t))
    }
}

// MARK: Pilote : utile, « c'est pas moi », « apprends ma voix », irritants

final class PiloteNomEtVoixTests: XCTestCase {
    func testPhraseQuiDonneUneActionEstSignaleeUtile() async {
        let b = await Banc(cerveau: nil)
        await b.pilote.evenementVoix(.ordre(texte: "Ouvre Safari", sur: false, nomme: true))
        await b.pilote.attendreRepos()
        XCTAssertEqual(b.ecoute.utiles, ["Ouvre Safari"])
        XCTAssertEqual(b.mains.ouverts, ["safari"])
    }

    func testCestPasMoi() async {
        let b = await Banc(cerveau: nil)
        await b.pilote.evenementVoix(.ordre(texte: "Non, c'est pas moi", sur: false, nomme: false))
        XCTAssertEqual(b.ecoute.rejets, 1)
        XCTAssertTrue(b.voyant.textes.contains { $0.contains("ce n'était pas pour moi") })
        XCTAssertTrue(b.pilote.irritants.lire().contains { $0["type"] as? String == "pas_pour_moi" })
    }

    func testApprendsMaVoixDemandeTroisPhrases() async {
        let b = await Banc(cerveau: nil)
        await b.pilote.evenementVoix(.ordre(texte: "apprends ma voix", sur: false, nomme: true))
        XCTAssertEqual(b.ecoute.inscriptions, 1)
        XCTAssertTrue(b.voyant.textes.contains { $0.contains("trois phrases courtes") })
        await b.pilote.evenementVoix(.inscription(reste: 2))
        XCTAssertTrue(b.voyant.annonces.contains(.pense("Encore 2 phrases…")))
        await b.pilote.evenementVoix(.voixApprise)
        XCTAssertTrue(b.voyant.textes.contains { $0.contains("sans dire « Orso »") })
        XCTAssertTrue(b.voyant.paroles.isEmpty)                    // consignes dans la bulle : rien à voix haute (pas d'écho appris)
    }

    func testNomMalComprisNoteDansLesIrritants() async {
        let b = await Banc(cerveau: nil)
        await b.pilote.evenementVoix(.ignore("(nom mal compris) Orzo la météo"))
        await b.pilote.evenementVoix(.ignore("(voix pas apprise) Ouvre Netflix"))
        let l = b.pilote.irritants.lire()
        XCTAssertTrue(l.contains { $0["type"] as? String == "nom_mal_compris" })
        XCTAssertTrue(l.contains { ($0["detail"] as? String ?? "").contains("voix pas encore apprise") })
        XCTAssertFalse(l.contains { ($0["detail"] as? String ?? "").contains("Netflix") })     // pas le texte d'un tiers (hors diagnostic)
    }
}

// MARK: vrai son (voix de synthèse : « toi » = Piper Tom, « la télé » = Piper Siwis)

final class NomEtVoixSonTests: XCTestCase {
    let modeles = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ORSO_MODELES"] ?? "/home/claude/modeles")
    let sons = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("sons/nom_voix")
    var t: TimeInterval = 0

    func lire(_ nom: String) throws -> [Float] {
        let d = try Data(contentsOf: sons.appendingPathComponent(nom + ".wav"))
        return d.dropFirst(44).withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }.map { Float($0) / 32768 }
    }

    func oreille() throws -> Oreille {
        try XCTSkipUnless(Oreille.installes(modeles), "modèles absents")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: sons.appendingPathComponent("moi_nom.wav").path), "sons absents")
        let dossier = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dossier, withIntermediateDirectories: true)
        let o = Oreille(modeles: modeles, dossier: dossier)
        t = 0
        o.attention.horloge = { [unowned self] in self.t }
        return o
    }

    /// Fait entendre une phrase puis 2,5 s de silence (morceaux de 0,1 s, comme le micro).
    func entendre(_ o: Oreille, _ nom: String, utile: Bool = true) throws -> [Oreille.Evenement] {
        let x = try lire(nom) + [Float](repeating: 0, count: 40000)   // 2,5 s : la fin de parole est à 0,85 s + retard du détecteur
        var evts: [Oreille.Evenement] = []
        var i = 0
        while i < x.count {
            let j = min(x.count, i + 1600)
            evts += try o.entendre(Array(x[i..<j]))
            t += Double(j - i) / 16000
            i = j
        }
        // le Pilote confirme que la phrase a donné une action ou une réponse
        if utile { for case .ordre(let texte, _, _) in evts { o.voixUtile(texte) } }
        return evts
    }

    /// Laisse passer le délai de validation (« c'est pas moi » n'est pas venu).
    func attendre(_ o: Oreille, _ s: TimeInterval = Oreille.DELAI_VALIDATION + 1) throws -> [Oreille.Evenement] {
        t += s
        return try o.entendre([Float](repeating: 0, count: 1600))
    }

    func ordres(_ e: [Oreille.Evenement]) -> [String] {
        e.compactMap { if case .ordre(let t, _, _) = $0 { return simple(t) } else { return nil } }
    }

    func testVariantesDuNomEntendues() throws {
        let o = try oreille()
        // transcriptions réelles de Parakeet : « Ours, ouvre Safari », « Or saute, met de la musique », « Or ça, quelle heure… »
        for (nom, attendu) in [("moi_ours", "safari"), ("moi_orsaute", "musique"), ("moi_orsa", "heure")] {
            o.attention.fermerSession()
            let e = try entendre(o, nom)
            XCTAssertTrue(ordres(e).first?.contains(attendu) ?? false, "\(nom) : \(e)")
            XCTAssertTrue(e.contains { if case .ordre(_, _, true) = $0 { return true }; return false }, "\(nom) : nommée")
        }
        o.attention.fermerSession()
        let e = try entendre(o, "moi_seul")
        XCTAssertTrue(e.contains(.presence), "\(e)")                  // « Orso ? » seul : « oui ? »
    }

    /// Le défaut du 23/12 : voix jamais inscrite. Ici : 4 phrases utiles dans une conversation ouverte par le nom suffisent,
    /// puis tu parles sans le nom et la télé reste ignorée.
    func testVoixApprisePuisEcouteSansNom() throws {
        let o = try oreille()
        var e = try entendre(o, "moi_nom")
        XCTAssertTrue(ordres(e).first?.contains("safari") ?? false, "\(e)")
        for n in ["moi_2", "moi_3", "moi_4"] {
            // avant l'inscription, une phrase sans le nom ne compte que juste après ⌘⌘ (jamais une vidéo en conversation)
            o.attention.raccourci()
            e = try entendre(o, n)
            XCTAssertEqual(ordres(e).count, 1, "\(n) : \(e)")
        }
        XCTAssertFalse(o.voixConnue)
        e = try attendre(o)
        XCTAssertTrue(e.contains(.voixApprise), "\(e) appris=\(o.appris.count) candidates=\(o.candidates.count)")
        XCTAssertTrue(o.voixConnue)
        let perm = try FileManager.default.attributesOfItem(atPath: o.fichierVoix.path)[.posixPermissions] as? Int
        XCTAssertEqual(perm, 0o600)
        // conversation finie : écoute permanente sans le nom
        o.attention.fermerSession()
        e = try entendre(o, "moi_5")
        XCTAssertEqual(ordres(e).count, 1, "ta voix, sans le nom : \(e)")
        XCTAssertTrue(e.contains { if case .ordre(_, true, false) = $0 { return true }; return false }, "\(e)")
        o.attention.fermerSession()
        e = try entendre(o, "tele_1")                                 // la même phrase, dite par la télé
        XCTAssertTrue(ordres(e).isEmpty, "\(e)")
        XCTAssertTrue(e.contains { if case .ignore(let x) = $0 { return x.hasPrefix("(autre voix)") }; return false }, "\(e)")
    }

    func testAvantInscriptionSansNomRienNeSeLance() throws {
        let o = try oreille()
        let e = try entendre(o, "moi_5")
        XCTAssertTrue(ordres(e).isEmpty, "\(e)")
        XCTAssertTrue(e.contains { if case .ignore(let x) = $0 { return x.hasPrefix("(voix pas apprise)") }; return false }, "\(e)")
    }

    func testCestPasMoiEmpecheLApprentissage() throws {
        let o = try oreille()
        for n in ["moi_nom", "moi_2", "moi_3", "moi_4"] { o.attention.raccourci(); _ = try entendre(o, n) }
        _ = try entendre(o, "moi_pasmoi", utile: false)
        let e = try attendre(o)
        XCTAssertFalse(e.contains(.voixApprise), "\(e)")
        XCTAssertFalse(o.voixConnue)
        XCTAssertTrue(o.appris.isEmpty)
    }

    func testTeleDominanteRienNEstAppris() throws {
        let o = try oreille()
        _ = try entendre(o, "tele_2")
        _ = try entendre(o, "tele_3")                                 // la télé parle : 2 phrases de tiers
        _ = try entendre(o, "moi_nom")
        _ = try attendre(o)
        XCTAssertTrue(o.appris.isEmpty)
        // la télé s'est tue (plus de 30 s) : tes phrases comptent de nouveau
        t += 40
        o.attention.raccourci()
        _ = try entendre(o, "moi_2")
        _ = try attendre(o)
        XCTAssertEqual(o.appris.count, 1)
    }

    func testApprendsMaVoixTroisPhrasesCourtes() throws {
        let o = try oreille()
        o.demarrerInscription()
        var tous: [Oreille.Evenement] = []
        for n in ["moi_court1", "moi_court2", "moi_court3"] { tous += try entendre(o, n, utile: false) }
        XCTAssertEqual(tous.filter { if case .inscription = $0 { return true }; return false }, [.inscription(reste: 2), .inscription(reste: 1)])
        XCTAssertTrue(tous.contains(.voixApprise), "\(tous)")
        XCTAssertTrue(ordres(tous).isEmpty)                         // rien n'est lancé pendant l'inscription
        XCTAssertTrue(o.voixConnue)
        o.attention.fermerSession()
        XCTAssertEqual(ordres(try entendre(o, "moi_5")).count, 1)    // inscrite tout de suite : sans le nom, ça passe
    }
}
