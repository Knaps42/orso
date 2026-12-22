import XCTest
import Foundation
@testable import OrsoMoteur

/// Cerveau qui échoue toujours avec une erreur donnée (avant d'avoir rien fait).
actor CerveauEnPanne: Cerveau {
    nonisolated let identifiant: String
    nonisolated let nomAffiche: String
    nonisolated let fournisseurDistant: String?
    nonisolated let prend_images = false
    let erreur: ErreurCerveau
    var dispo = true
    var tours = 0, fermetures = 0
    init(_ id: String, distant: String? = nil, erreur: ErreurCerveau = ErreurCerveau(.nonConnecte, "pas connecté")) {
        identifiant = id; nomAffiche = id; fournisseurDistant = distant; self.erreur = erreur
    }
    func disponible() async -> Bool { dispo }
    func tour(_ message: [Bloc], outils: Outils, surTexte: @escaping @Sendable (String) -> Void) async throws -> String { tours += 1; throw erreur }
    func preciser(_ texte: String) async {}
    func interrompre() async {}
    func fermer() async { fermetures += 1 }
    func changer(dispo d: Bool) { dispo = d }
}

final class CerveauxChoixTests: XCTestCase {

    func testCommandesVocalesDeChoix() {
        XCTAssertEqual(CommandeCerveau.analyser("Utilise ChatGPT"), .choisir(.chatgpt))
        XCTAssertEqual(CommandeCerveau.analyser("Orso, passe à Gemini"), .choisir(.gemini))
        XCTAssertEqual(CommandeCerveau.analyser("prends Claude maintenant"), .choisir(.claude))
        XCTAssertEqual(CommandeCerveau.analyser("utilise le modèle local"), .choisir(.local))
        XCTAssertEqual(CommandeCerveau.analyser("utilise l'IA d'Apple"), .choisir(.apple))
        XCTAssertEqual(CommandeCerveau.analyser("bascule sur Mistral"), .choisir(.mistral))
        XCTAssertEqual(CommandeCerveau.analyser("utilise l'IA locale s'il te plaît"), .choisir(.local))
        XCTAssertEqual(CommandeCerveau.analyser("choisis le choix automatique"), .automatique)
        XCTAssertEqual(CommandeCerveau.analyser("Quelle IA utilises-tu"), .lequel)
        // pas des choix de cerveau
        XCTAssertNil(CommandeCerveau.analyser("utilise Safari pour chercher la météo"))
        XCTAssertNil(CommandeCerveau.analyser("passe à la page suivante"))
        XCTAssertNil(CommandeCerveau.analyser("utilise google pour chercher un hôtel"))
        XCTAssertEqual(FamilleCerveau.de("codex"), .chatgpt)
        XCTAssertEqual(FamilleCerveau.de("antigravity"), .gemini)
        XCTAssertEqual(FamilleCerveau.de("iphone-apple"), .apple)
        XCTAssertEqual(FamilleCerveau.de("ollama:qwen2.5:7b"), .local)
    }

    func testChoixVocalPersisteEtPasseEnPremier() async throws {
        let local = FauxCerveauRouteur("ollama:qwen")
        let codex = FauxCerveauRouteur("codex", distant: "openai")
        let enregistre = BoiteCerveaux<[String?]>([])
        let pol = FaussePolitique(decisions: ["openai": .autoriser])
        let r = RouteurCerveaux([EntreeRouteur(local, cout: .gratuit), EntreeRouteur(codex, cout: .abonnement)], politique: pol,
                                surChoix: { id in enregistre.modifier { $0.append(id) } })
        let avant = try await r.choisir(BesoinTache())
        XCTAssertEqual(avant.cerveau.identifiant, "ollama:qwen")
        let phrase = await r.commandeCerveau("utilise ChatGPT")
        XCTAssertEqual(phrase, "C'est noté : j'utilise codex.")
        XCTAssertEqual(enregistre.valeur, ["codex"])
        let apres = try await r.choisir(BesoinTache())
        XCTAssertEqual(apres.cerveau.identifiant, "codex")
        let lequel = await r.commandeCerveau("quelle IA utilises-tu")
        XCTAssertTrue(lequel?.contains("codex, choisi par toi") ?? false)
        let absent = await r.commandeCerveau("passe à Gemini")
        XCTAssertTrue(absent?.hasPrefix("Je n'ai pas Gemini sur ce Mac") ?? false, absent ?? "")
        let auto = await r.commandeCerveau("choix automatique")
        XCTAssertTrue(auto?.contains("je choisis moi-même") ?? false)
        XCTAssertEqual(enregistre.valeur, ["codex", nil])
        let rien = await r.commandeCerveau("ouvre Safari")
        XCTAssertNil(rien)
        // menu : liste et choix
        let liste = await r.liste()
        XCTAssertEqual(liste.map(\.id), ["ollama:qwen", "codex"])
        XCTAssertTrue(liste.allSatisfy(\.disponible))
        XCTAssertEqual(liste[0].destinataire, "reste sur le Mac")
        XCTAssertEqual(liste[1].destinataire, "envoyé à OpenAI")
    }

    func testChoixRefuseParLaPolitiqueEstDitEtJamaisSonde() async throws {
        let local = FauxCerveauRouteur("ollama:qwen")
        let claude = FauxCerveauRouteur("claude-code", distant: "anthropic")
        let annonces = BoiteCerveaux<[String]>([])
        let r = RouteurCerveaux([EntreeRouteur(local, cout: .gratuit), EntreeRouteur(claude, cout: .abonnement)],
                                annoncer: { a in annonces.modifier { $0.append(a) } }, choisi: "claude-code")
        let phrase = await r.choisirCerveau("claude-code")
        XCTAssertTrue(phrase.contains("Local strict"), phrase)
        let c = try await r.choisir(BesoinTache())
        XCTAssertEqual(c.cerveau.identifiant, "ollama:qwen")
        _ = try await r.choisir(BesoinTache())
        XCTAssertEqual(annonces.valeur.count, 1, "dit une seule fois : \(annonces.valeur)")
        XCTAssertTrue(annonces.valeur[0].hasPrefix("claude-code n'est pas utilisable"))
        let sondes = await claude.sondages
        XCTAssertEqual(sondes, 0)
        let ligne = await r.liste().first { $0.id == "claude-code" }
        XCTAssertEqual(ligne?.disponible, false)
        XCTAssertTrue(ligne?.raison.hasPrefix("Confidentialité") ?? false)
    }

    func testRepliAutomatiqueSiLeChoisiEchoueAvantDAgir() async throws {
        let panne = CerveauEnPanne("claude-code")
        let secours = FauxCerveau("ollama:qwen", distant: nil)
        let annonces = BoiteCerveaux<[String]>([])
        let r = RouteurCerveaux([EntreeRouteur(panne, cout: .abonnement), EntreeRouteur(secours, cout: .gratuit)],
                                annoncer: { a in annonces.modifier { $0.append(a) } }, choisi: "claude-code")
        let c = try await r.choisir(BesoinTache()).cerveau
        XCTAssertEqual(c.identifiant, "claude-code")
        let r1 = try await c.tour([.texte("salut")], outils: FauxOutilsCerveaux(), surTexte: { _ in })
        XCTAssertEqual(r1, "C'est fait.")
        XCTAssertEqual(c.identifiant, "ollama:qwen", "le remplaçant reste pour la suite de la conversation")
        let r2 = try await c.tour([.texte("encore")], outils: FauxOutilsCerveaux(), surTexte: { _ in })
        XCTAssertEqual(r2, "C'est fait.")
        XCTAssertEqual(annonces.valeur.count, 1, "repli dit une fois")
        XCTAssertTrue(annonces.valeur[0].contains("je passe à ollama:qwen"))
        let tours = await panne.tours
        XCTAssertEqual(tours, 1)
        XCTAssertEqual(secours.tours, 2)
    }

    func testPasDeRepliApresUneActionNiVersUnDistantNonAutorise() async throws {
        // le premier a déjà agi (un outil appelé) : on ne refait pas la tâche ailleurs
        let agit = FauxCerveau("claude-code", distant: nil)
        agit.script = { _, outils in
            _ = try await outils.appeler("regarder", argumentsJSON: "{}")
            throw ErreurCerveau(.indisponible, "coupé")
        }
        let secours = FauxCerveau("ollama:qwen", distant: nil)
        let r = RouteurCerveaux([EntreeRouteur(agit, cout: .gratuit), EntreeRouteur(secours, cout: .gratuit)], choisi: "claude-code")
        let c = try await r.choisir(BesoinTache()).cerveau
        do { _ = try await c.tour([.texte("x")], outils: FauxOutilsCerveaux(), surTexte: { _ in }); XCTFail() } catch {}
        XCTAssertEqual(secours.tours, 0)
        // un remplaçant distant qui demanderait un accord n'est jamais pris en silence
        let panne = CerveauEnPanne("ollama:a")
        let distant = FauxCerveau("codex", distant: "openai")
        let r2 = RouteurCerveaux([EntreeRouteur(panne, cout: .gratuit), EntreeRouteur(distant, cout: .abonnement)],
                                 politique: FaussePolitique(decisions: ["openai": .confirmer("accord requis")]))
        let c2 = try await r2.choisir(BesoinTache()).cerveau
        do { _ = try await c2.tour([.texte("x")], outils: FauxOutilsCerveaux(), surTexte: { _ in }); XCTFail() }
        catch let e as ErreurCerveau { XCTAssertEqual(e.sorte, .nonConnecte) }
        XCTAssertEqual(distant.tours, 0)
        // une erreur de confidentialité ne déclenche pas de repli
        let refus = CerveauEnPanne("ollama:b", erreur: ErreurCerveau(.confidentialite, "non"))
        let s3 = FauxCerveau("ollama:c", distant: nil)
        let c3 = try await RouteurCerveaux([EntreeRouteur(refus, cout: .gratuit), EntreeRouteur(s3, cout: .gratuit)]).choisir(BesoinTache()).cerveau
        do { _ = try await c3.tour([.texte("x")], outils: FauxOutilsCerveaux(), surTexte: { _ in }); XCTFail() } catch {}
        XCTAssertEqual(s3.tours, 0)
    }

    func testTacheCourteVaAuPetitModeleLocal() async throws {
        let ollama = FauxCerveauRouteur("ollama:qwen")
        let apple = FauxCerveauRouteur("iphone-apple")
        let r = RouteurCerveaux([EntreeRouteur(ollama, cout: .gratuit, vitesse: .moyenne),
                                 EntreeRouteur(apple, cout: .gratuit, vitesse: .lente, tachesLongues: false)])
        let court = try await r.choisir(BesoinTache(courte: true))
        XCTAssertEqual(court.cerveau.identifiant, "iphone-apple")
        let long = try await r.choisir(BesoinTache(courte: false))
        XCTAssertEqual(long.cerveau.identifiant, "ollama:qwen")
        let t = await r.texteLocal("Reformule : bonjour")
        XCTAssertEqual(t, "ok iphone-apple")
    }

    // MARK: IA d'Apple par l'iPhone

    func testRelaisIPhoneDeBoutEnBout() async throws {
        let relais = RelaisIPhone()
        // faux iPhone : à chaque « ia », il lit la demande puis rend une réponse (comme le raccourci OrsoIA)
        await relais.regler(prevenir: {
            Task {
                try? await Task.sleep(nanoseconds: 20_000_000)
                if let d = await relais.prendre() { await relais.repondre(id: d.id, texte: "Réponse à : " + d.texte) }
            }
            return 1
        }, prets: { 1 })
        let c = CerveauIPhone(relais: relais)
        XCTAssertNil(c.fournisseurDistant, "sur l'appareil : rien ne part chez Apple")
        let ok = await c.disponible()
        XCTAssertTrue(ok)
        let r = try await c.tour([.texte("quelle heure ?")], outils: FauxOutilsCerveaux(), surTexte: { _ in })
        XCTAssertTrue(r.hasPrefix("Réponse à :"))
        XCTAssertTrue(r.contains("quelle heure ?"))
        let attente = await relais.enAttente
        XCTAssertEqual(attente, 0)
        XCTAssertEqual(CerveauIPhone(relais: relais, modele: .cloud).fournisseurDistant, "apple-pcc")
        // pas d'iPhone : erreur claire, rien en attente
        let seul = RelaisIPhone()
        await seul.regler(prevenir: { 0 }, prets: { 0 })
        let c2 = CerveauIPhone(relais: seul)
        let d2 = await c2.disponible()
        XCTAssertFalse(d2)
        do { _ = try await c2.tour([.texte("x")], outils: FauxOutilsCerveaux(), surTexte: { _ in }); XCTFail() }
        catch let e as ErreurCerveau { XCTAssertEqual(e.sorte, .indisponible) }
        // iPhone muet : délai dépassé, demande retirée
        let muet = RelaisIPhone()
        await muet.regler(prevenir: { 1 }, prets: { 1 })
        do { _ = try await muet.demander("x", delai: 0.1); XCTFail() } catch {}
        let reste = await muet.enAttente
        XCTAssertEqual(reste, 0)
        let faux = await muet.repondre(id: "inconnu", texte: "y")
        XCTAssertFalse(faux)
    }

    func testRaccourciOrsoIA() throws {
        let d = Raccourci.dictionnaireIA(adresse: "http://mac.exemple.ts.net:8765/", jeton: JETON, modele: .appareil)
        let actions = d["WFWorkflowActions"] as! [[String: Any]]
        XCTAssertEqual(actions.map { $0["WFWorkflowActionIdentifier"] as! String },
                       ["is.workflow.actions.downloadurl", "is.workflow.actions.getvalueforkey", "is.workflow.actions.getvalueforkey",
                        "is.workflow.actions.askllm", "is.workflow.actions.downloadurl"])
        let p0 = actions[0]["WFWorkflowActionParameters"] as! [String: Any]
        XCTAssertEqual(p0["WFURL"] as? String, "http://mac.exemple.ts.net:8765/ia/demande")
        let llm = actions[3]["WFWorkflowActionParameters"] as! [String: Any]
        XCTAssertEqual(llm["WFLLMModel"] as? String, "Apple Intelligence on Device")
        let p4 = actions[4]["WFWorkflowActionParameters"] as! [String: Any]
        XCTAssertEqual(p4["WFURL"] as? String, "http://mac.exemple.ts.net:8765/ia/reponse")
        XCTAssertEqual(p4["WFHTTPMethod"] as? String, "POST")
        XCTAssertFalse((p0["WFURL"] as! String).contains(JETON), "jeton jamais dans l'URL")
        _ = try Raccourci.plistIA(adresse: "http://a", jeton: JETON, modele: .cloud)
        XCTAssertEqual(ModeleIPhone.cloud.valeurRaccourci, "Apple Intelligence")
    }

    func testReglagesChoisiEnregistreSansToucherAuReste() throws {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("orso-choix-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        try Data(#"{"ordre":["claude-code"],"plafond_usd":5,"iphone_modele":"cloud"}"#.utf8).write(to: d.appendingPathComponent("cerveaux.json"))
        ReglagesCerveaux.enregistrerChoix("codex", dossier: d)
        var r = ReglagesCerveaux.lire(d)
        XCTAssertEqual(r.choisi, "codex"); XCTAssertEqual(r.ordre ?? [], ["claude-code"]); XCTAssertEqual(r.plafond_usd, 5)
        XCTAssertEqual(r.iphone_modele, .cloud)
        ReglagesCerveaux.enregistrerChoix(nil, dossier: d)
        r = ReglagesCerveaux.lire(d)
        XCTAssertNil(r.choisi)
        let attr = try FileManager.default.attributesOfItem(atPath: d.appendingPathComponent("cerveaux.json").path)
        XCTAssertEqual((attr[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    func testClesPresentesSansActivationMontreesMaisJamaisUtilisees() async {
        let lignes = AssemblageCerveaux.clesSansActivation(coffre: CoffreMemoire(["mistral": CLE, "openai": ""]), reglages: ReglagesCerveaux())
        XCTAssertEqual(lignes.map(\.id), ["mistral:"])
        XCTAssertFalse(lignes[0].disponible)
        let r = RouteurCerveaux([], inactifs: lignes)
        let phrase = await r.commandeCerveau("utilise Mistral")
        XCTAssertTrue(phrase?.contains("API payante non activée") ?? false, phrase ?? "")
        XCTAssertFalse(lignes.contains { $0.raison.contains(CLE) })
    }
}

/// Le serveur réel : page iPhone (WebSocket) + routes du raccourci « OrsoIA ».
final class IPhoneIAServeurTests: XCTestCase {
    func testIPhonePretDemandeEtReponseParLeServeur() async throws {
        let dossier = FileManager.default.temporaryDirectory.appendingPathComponent("orso-ia-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dossier, withIntermediateDirectories: true)
        try Data("<html>p</html>".utf8).write(to: dossier.appendingPathComponent("page.html"))
        let moteur = FauxMoteur()
        let serveur = ServeurOrso(moteur: moteur, ressources: dossier)
        serveur.fabriqueRaccourciIA = { @Sendable a, j, m in Data("orsoia \(a) \(j.count) \(m.rawValue)".utf8) }
        let relais = RelaisIPhone()
        serveur.relaisIA = relais
        let telephones = serveur.telephones
        await relais.regler(prevenir: { await telephones.lancerIA() }, prets: { await telephones.prets })
        let port = try await serveur.demarrer(port: 0, ecouteur: EcouteurPOSIX(hote: "127.0.0.1", port: 0))
        defer { Task { await serveur.arreter() } }

        // le raccourci se télécharge une fois
        let h = try ClientTest(port: port)
        defer { h.fermer() }
        let r = try await h.requete("POST", "/raccourci-ia", entetes: ["Authorization": "Bearer " + moteur.jeton])
        let lien = try XCTUnwrap(try ValeurJSON.analyser(r.corps)["lien"]?.texte)
        XCTAssertTrue(lien.hasSuffix("/OrsoIA.shortcut"))
        let f = try await h.requete("GET", lien)
        XCTAssertEqual(f.texte, "orsoia https://mac.exemple.ts.net 43 appareil")
        XCTAssertEqual(f.entetes["Content-Disposition"], "attachment; filename=\"OrsoIA.shortcut\"")
        let sansJeton = try await h.requete("GET", "/ia/demande")
        XCTAssertEqual(sansJeton.statut, 401)

        // la page iPhone se connecte et se déclare prête
        let tel = try ClientTest(port: port)
        defer { tel.fermer() }
        _ = try await tel.ouvrirWS("/ws")
        try await tel.envoyerJSON(["jeton": .texte(moteur.jeton)])
        _ = try await tel.json(); _ = try await tel.json(); _ = try await tel.json()
        let avant = await relais.iPhonesPrets()
        XCTAssertEqual(avant, 0)
        try await tel.envoyerJSON(["t": "ia_pret"])
        for _ in 0..<100 where await relais.iPhonesPrets() == 0 { try await Task.sleep(nanoseconds: 10_000_000) }
        let prets = await relais.iPhonesPrets()
        XCTAssertEqual(prets, 1)

        // le Mac demande ; la page reçoit {"t":"ia"} sans le texte ; le « raccourci » lit et répond
        let cerveau = CerveauIPhone(relais: relais)
        let tache = Task { try await cerveau.tour([.texte("Combien font 2 et 2 ?")], outils: FauxOutilsCerveaux(), surTexte: { _ in }) }
        var m = try await tel.json()
        while m["t"] != "ia" { m = try await tel.json() }
        XCTAssertEqual(m, ["t": "ia"], "aucun contenu de la demande vers la page")
        let raccourci = try ClientTest(port: port)
        defer { raccourci.fermer() }
        let dem = try ValeurJSON.analyser(try await raccourci.requete("GET", "/ia/demande", entetes: ["Authorization": "Bearer " + moteur.jeton]).corps)
        XCTAssertTrue(dem["texte"]?.texte?.contains("Combien font 2 et 2 ?") ?? false)
        let id = try XCTUnwrap(dem["id"]?.texte)
        let corps = ValeurJSON.objet(["id": .texte(id), "texte": "4."]).serialiser()
        let rep = try await raccourci.requete("POST", "/ia/reponse", entetes: ["Authorization": "Bearer " + moteur.jeton,
                                                                               "Content-Type": "application/json"], corps: corps)
        XCTAssertEqual(try ValeurJSON.analyser(rep.corps)["ok"], .booleen(true))
        let reponse = try await tache.value
        XCTAssertEqual(reponse, "4.")
        let vide = try ValeurJSON.analyser(try await raccourci.requete("GET", "/ia/demande", entetes: ["Authorization": "Bearer " + moteur.jeton]).corps)
        XCTAssertEqual(vide["id"]?.texte, "")
    }

    /// « Utilise ChatGPT » dit au Pilote : commande locale, choix enregistré, la tâche suivante part chez Codex.
    func testCommandeVocaleDansLePilote() async throws {
        let d = dossierTemporaire("choix-voix")
        let mains = FauxMains()
        mains.poser(FENETRE)
        let voyant = FauxVoyant()
        let source = SourceDifferee()
        let pilote = Pilote(mains: mains, voyant: voyant, systeme: FauxSysteme(), cerveaux: source, dossier: d, maison: d,
                            executeur: FauxExecuteur())
        pilote.politique.choisirMode(.cloudAutorise)
        pilote.politique.fournisseurs["openai"] = ReglageFournisseur(classes: [.d1, .d2])
        let politique = PolitiqueAgent()
        politique.pilote = pilote
        let local = FauxCerveau("ollama:qwen", distant: nil), codex = FauxCerveau("codex", distant: "openai")
        source.source = AssemblageCerveaux.routeur([EntreeRouteur(local, cout: .gratuit), EntreeRouteur(codex, cout: .abonnement)],
                                                    reglages: ReglagesCerveaux(), politique: politique,
                                                    surChoix: { id in ReglagesCerveaux.enregistrerChoix(id, dossier: d) })
        await pilote.regler(rythme: 0.001, patience: 5)
        await pilote.demarrer()
        await pilote.instruction("Utilise ChatGPT")
        await pilote.attendreRepos()
        XCTAssertTrue(voyant.textes.contains { $0.contains("j'utilise codex") }, "\(voyant.textes)")
        XCTAssertEqual(local.tours + codex.tours, 0, "commande locale : aucune IA appelée")
        XCTAssertEqual(ReglagesCerveaux.lire(d).choisi, "codex")
        await pilote.instruction("Résume la page ouverte")
        await pilote.attendreRepos()
        XCTAssertEqual(codex.tours, 1)
        XCTAssertEqual(local.tours, 0)
    }
}

final class RepliAnnonceUneFoisTests: XCTestCase {
    func testRepliNonRepeteEtVerificationMuette() async throws {
        final class Boite: @unchecked Sendable { var dits: [String] = [] }
        let b = Boite()
        let r = RouteurCerveaux([EntreeRouteur(CerveauEnPanne("ollama:x"), cout: .gratuit),
                                 EntreeRouteur(FauxCerveau("claude-code"), cout: .abonnement)],
                                politique: FaussePolitique(decisions: ["anthropic": .autoriser]), annoncer: { b.dits.append($0) })
        await (r.entrees[0].cerveau as! CerveauEnPanne).changer(dispo: false)
        for _ in 0..<5 { _ = await r.cerveauPour(tache: "") }         // vérifications d'état (toutes les secondes)
        XCTAssertEqual(b.dits.count, 0)
        for _ in 0..<5 { _ = await r.cerveauPour(tache: "ouvre Safari") }
        XCTAssertLessThanOrEqual(b.dits.count, 1)
    }
}
