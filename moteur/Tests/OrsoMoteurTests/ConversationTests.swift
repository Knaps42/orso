import XCTest
@testable import OrsoMoteur

/// Profil Tinder du journal réel du 22/12 : un champ Bio, un bouton Enregistrer, trois photos.
let TINDER: [ElementVue] = [
    ElementVue(ref: 1, role: "AXTextArea", nom: "Bio", valeur: "Fan de voyages", cadre: Rectangle(x: 100, y: 100, l: 300, h: 80)),
    element(2, "AXButton", "Enregistrer", y: 200), element(3, "AXButton", "Photo 1", y: 240), element(4, "AXButton", "Photo 2", y: 280),
    element(5, "AXButton", "Photo 3", y: 320), element(6, "AXStaticText", "Modifier le profil", y: 20),
]

func messageTexte(_ m: [Bloc]) -> String { texteDesBlocs(m) }

final class ConversationTests: XCTestCase {

    func tinder(_ c: FauxCerveau, captures: Bool = false) async -> Banc {
        let b = await Banc(cerveau: c, mode: .cloudAutorise, captures: captures)
        b.mains.poser(TINDER, appli: "Tinder", titre: "Modifier le profil")
        return b
    }

    // MARK: B — compréhension (phrases exactes du journal)

    /// « revoir mon profil, l'améliorer » : il avait réécrit ET enregistré la bio sans la montrer.
    func testModificationDuProfilAccordAvantEcritureEtEnregistrement() async {
        let bio = "Voyageur curieux, amateur de cafés et de randonnées. Toujours partant pour une nouvelle adresse."
        let c = FauxCerveau()
        c.script = { _, o in
            _ = try await appel(o, "regarder", [:])
            return try await appel(o, "agir_sur", ["etapes": [["ref": 1, "action": "remplacer", "texte": bio], ["ref": 2, "action": "clic"]]])
        }
        let b = await tinder(c)
        await b.pilote.instruction("revoir mon profil, l'améliorer")
        let q = await b.repondreAccord(false)
        await b.pilote.attendreRepos()
        XCTAssertEqual(q, "écrire dans « Bio » : « \(bio) »")          // le texte exact est montré avant
        XCTAssertTrue(b.mains.etapes.isEmpty)                           // refus : rien écrit, rien enregistré
        // accepté : écrit, puis « Enregistrer » demande à son tour
        b.horloge.avancer(5)
        await b.pilote.instruction("revoir mon profil, l'améliorer")
        let q1 = await b.repondreAccord(true)
        let q2 = await b.repondreAccord(true)
        await b.pilote.attendreRepos()
        XCTAssertNotNil(q1)
        XCTAssertEqual(q2, "cliquer sur « Enregistrer »")
        XCTAssertEqual(b.mains.etapes, [EtapeElement(ref: 1, action: "remplacer", texte: bio), EtapeElement(ref: 2, action: "clic")])
    }

    /// « analyse tout le profil » : il avait cliqué les photos et répondu « J'ai regardé, rien modifié ».
    func testAnalyseSansModificationEtReponseComplete() async {
        let analyse = """
        Ce qui va : les photos sont lumineuses et variées.
        Ce qui ne va pas : la bio est trop courte (« Fan de voyages ») et la photo 3 est floue.
        À changer : remplace la bio par « Voyageur curieux, amateur de cafés… » et mets la photo 2 en premier.
        """
        let c = FauxCerveau()
        let refus = Boite2()
        c.script = { m, o in
            if messageTexte(m).contains("trop courte") { return analyse }
            XCTAssertTrue(messageTexte(m).contains("[Mode analyse]"))
            _ = try await appel(o, "regarder", [:])
            _ = try await appel(o, "agir_sur", ["etapes": [["ref": 3, "action": "clic"]]])          // regarder une photo : permis
            do { _ = try await appel(o, "agir_sur", ["etapes": [["ref": 1, "action": "remplacer", "texte": "Nouvelle bio"]]]) }
            catch { refus.poser("\(error)") }
            return "J'ai regardé, rien modifié."
        }
        let b = await tinder(c)
        await b.dire("analyse tout le profil")
        XCTAssertEqual(c.tours, 2)                                       // réponse trop courte : redemandée
        XCTAssertTrue(refus.valeur?.contains("ne modifie rien") ?? false)
        XCTAssertEqual(b.mains.etapes, [EtapeElement(ref: 3, action: "clic")])
        XCTAssertTrue(b.voyant.annonces.contains(.reponse(analyse)))     // la réponse entière, pas tronquée
        XCTAssertFalse(b.voyant.textes.contains { $0.contains("retiens") })
    }

    /// « et après » : il s'était mis à réordonner les photos tout seul.
    func testEtApresEstLaSuiteSansNouvelleAction() async {
        let c = FauxCerveau()
        let refus = Boite2()
        c.script = { m, o in
            let t = messageTexte(m)
            if t.contains("[Suite]") {
                _ = try await appel(o, "voir", [:])
                do { _ = try await appel(o, "agir", ["actions": [["nom": "left_click_drag", "start_coordinate": [10, 10], "coordinate": [50, 50]]]]) }
                catch { refus.poser("\(error)") }
                return "Ensuite : mets la photo 2 en premier, elle est plus nette. La bio peut aussi gagner une phrase sur tes passions."
            }
            return String(repeating: "Analyse détaillée du profil. ", count: 10)
        }
        let b = await tinder(c, captures: true)
        await b.dire("analyse tout le profil")
        await b.dire("et après")
        XCTAssertNotNil(refus.valeur)
        XCTAssertTrue(b.mains.actions.isEmpty)                           // aucun glisser-déposer
        XCTAssertTrue(c.messages.count >= 2)
        XCTAssertEqual(c.fermetures, 0)                                  // même conversation
    }

    /// « Je n'y arrive pas, je préfère te le dire franchement » après un seul essai : relancé, et rien n'est gardé.
    func testPasDAbandonApresUnEchecNiDeRetiens() async {
        let c = FauxCerveau()
        c.script = { m, o in
            if messageTexte(m).contains("deux autres voies") { return "Toujours coincé : le bouton de réorganisation n'existe pas ici. Fais-le depuis l'iPhone." }
            _ = try await appel(o, "regarder", [:])
            _ = try await appel(o, "agir_sur", ["etapes": [["ref": 99, "action": "clic"]]])        // échoue
            return "Je n'y arrive pas, je préfère te le dire franchement."
        }
        let b = await tinder(c)
        await b.dire("réordonne mes photos")
        XCTAssertEqual(c.tours, 2)                                       // relancé une fois vers d'autres voies
        XCTAssertFalse(b.voyant.textes.contains { $0.contains("retiens") })
        XCTAssertNil(b.pilote.recettes.attente)
        XCTAssertTrue(b.pilote.recettes.d.isEmpty)                       // un échec n'est jamais gardé
    }

    func testProcedureGardeeEnSilenceApresUneActionReussie() async {
        let c = FauxCerveau()
        c.script = { _, o in
            _ = try await appel(o, "regarder", [:])
            _ = try await appel(o, "agir_sur", ["etapes": [["ref": 3, "action": "clic"]]])
            return "Photo 1 ouverte."
        }
        let b = await tinder(c)
        await b.dire("agrandis la première photo")
        XCTAssertEqual(c.tours, 1)
        XCTAssertFalse(b.voyant.textes.contains { $0.contains("retiens") })   // rien à valider : gardée d'office
        XCTAssertEqual(b.pilote.recettes.d.count, 1)
    }

    // MARK: A — mémoire

    func testFilRechargeApresRedemarrageDuPilote() async throws {
        let c = FauxCerveau()
        c.reponses = ["Profil Tinder ouvert : la bio fait une ligne."]
        let b = await Banc(cerveau: c, mode: .cloudAutorise)
        await b.dire("Ouvre mon profil Tinder, écris à jean.dupont@example.com")
        // redémarrage (mise à jour de l'app) : nouveau Pilote, même dossier, 5 minutes plus tard
        b.horloge.avancer(300)
        let c2 = FauxCerveau()
        let h = b.horloge
        let p2 = Pilote(mains: b.mains, voyant: FauxVoyant(), systeme: FauxSysteme(), cerveaux: FausseSource(c2), dossier: b.dossier,
                        maison: b.dossier, executeur: FauxExecuteur(), horloge: { h.t })
        await p2.regler(rythme: 0.001, patience: 5)
        await p2.demarrer()
        let lignes = await p2.dernieresLignes
        XCTAssertTrue(lignes.contains { $0.texte.contains("la bio fait une ligne") })          // l'iPhone retrouve l'histoire
        await p2.instruction("et la bio ?")
        await p2.attendreRepos()
        let m = messageTexte(c2.messages[0])
        XCTAssertTrue(m.contains("Conversation en cours"))
        XCTAssertTrue(m.contains("Ouvre mon profil Tinder"))
        XCTAssertTrue(m.contains("la bio fait une ligne"))
        XCTAssertFalse(m.contains("jean.dupont"))                                               // caviardé
        let fil = b.dossier.appendingPathComponent("fil.json")
        XCTAssertFalse(try String(contentsOf: fil, encoding: .utf8).contains("jean.dupont"))
        let perm = try FileManager.default.attributesOfItem(atPath: fil.path)[.posixPermissions] as! NSNumber
        XCTAssertEqual(perm.intValue & 0o777, 0o600)
        // relance plus de 30 min après : le fil est résumé et archivé, plus redonné tel quel
        h.avancer(31 * 60)
        let p3 = Pilote(mains: b.mains, voyant: FauxVoyant(), systeme: FauxSysteme(), cerveaux: FausseSource(nil), dossier: b.dossier,
                        maison: b.dossier, horloge: { h.t })
        XCTAssertTrue(p3.souvenirs.fil.echanges.isEmpty)
        XCTAssertEqual(p3.souvenirs.conversations.count, 1)
        XCTAssertTrue(p3.souvenirs.conversations[0].resume.contains("Sujet : Ouvre mon profil Tinder"))
    }

    /// La recherche retrouve « Tinder » deux conversations plus tard.
    func testRechercheRetrouveTinderDeuxConversationsPlusTard() async {
        let c = FauxCerveau()
        c.script = { m, _ in
            let t = messageTexte(m)
            if t.contains("Résume-la") {
                return t.contains("Tinder") || true ? "Sujet : voir plus haut\nDécisions : aucune\nModifié : rien\nÀ faire : rien" : ""
            }
            if t.contains("bio Tinder") { return "Proposition de bio Tinder : « Voyageur curieux, amateur de cafés »." }
            if t.contains("météo") { return "Demain à Lyon : 12 °C, nuageux." }
            return "Oui : on retravaillait ta bio Tinder."
        }
        let b = await Banc(cerveau: c, mode: .cloudAutorise)
        await b.dire("Propose-moi une bio Tinder")
        await b.dire("nouvelle conversation")
        await b.dire("Quelle météo demain à Lyon ?")
        await b.dire("nouvelle conversation")
        XCTAssertEqual(b.pilote.souvenirs.conversations.count, 2)
        XCTAssertTrue(b.pilote.souvenirs.chercher("Tinder").first?.texte.contains("Tinder") ?? false)
        XCTAssertTrue(b.pilote.souvenirs.chercher("météo Lyon").first?.texte.contains("Lyon") ?? false)
        await b.dire("Reviens à ce qu'on faisait sur Tinder")
        let m = messageTexte(c.messages.last!)
        XCTAssertTrue(m.contains("Souvenirs d'anciennes conversations"))
        XCTAssertTrue(m.contains("Voyageur curieux"))
        XCTAssertFalse(m.components(separatedBy: "Souvenirs")[1].contains("Lyon"))     // seulement le pertinent
    }

    func testTuTeSouviensSansIARepondDepuisLaMemoireLocale() async {
        let c = FauxCerveau()
        c.reponses = ["Bio Tinder proposée : « Voyageur curieux »."]
        let b = await Banc(cerveau: c, mode: .cloudAutorise)
        await b.dire("Propose une bio Tinder")
        await b.dire("nouvelle conversation")
        await b.dire("mode local strict")
        await b.dire("Tu te souviens de la bio Tinder ?")
        XCTAssertTrue(b.voyant.textes.contains { $0.hasPrefix("D'après ma mémoire") && $0.contains("Tinder") })
    }

    func testOublieCaEtEffaceMaMemoireEffacentVraiment() async throws {
        let c = FauxCerveau()
        c.reponses = ["Bio Tinder proposée.", "Bio proposée."]
        let b = await Banc(cerveau: c, mode: .cloudAutorise)
        try b.pilote.memoire.ajouter("je préfère Firefox")
        await b.dire("Propose une bio Tinder")
        await b.dire("nouvelle conversation")
        await b.dire("Propose une autre bio Tinder pour mon profil secret")
        await b.dire("oublie ça")
        XCTAssertEqual(b.pilote.souvenirs.conversations.count, 1)                     // la conversation oubliée n'est pas archivée
        XCTAssertFalse(b.pilote.souvenirs.fil.echanges.contains { $0.texte.contains("secret") })
        await b.dire("efface ma mémoire")
        XCTAssertTrue(b.pilote.souvenirs.conversations.isEmpty)
        XCTAssertTrue(b.pilote.souvenirs.chercher("Tinder").isEmpty)
        XCTAssertTrue(b.pilote.memoire.notes.isEmpty)
        for f in ["conversations.json", "memoire.json"] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: b.dossier.appendingPathComponent(f).path), f)
        }
        let fil = (try? String(contentsOf: b.dossier.appendingPathComponent("fil.json"), encoding: .utf8)) ?? ""
        XCTAssertFalse(fil.contains("Tinder"))
    }

    func testResumeLocalSiLaPolitiqueNeLePermetPas() async {
        let c = FauxCerveau()
        c.reponses = ["Bio proposée.", "Sujet : NE DEVRAIT PAS SERVIR"]
        let b = await Banc(cerveau: c, mode: .cloudPonctuel)
        await b.pilote.instruction("Propose une bio Tinder")
        _ = await b.repondreAccord(true)
        await b.pilote.attendreRepos()
        await b.dire("nouvelle conversation")
        XCTAssertEqual(c.tours, 1)                                                     // aucun envoi pour résumer
        XCTAssertTrue(b.pilote.souvenirs.conversations.first?.resume.hasPrefix("Sujet : Propose une bio Tinder") ?? false)
    }

    // MARK: bulle et voix

    func testBulleOrbeSeuleQuandIlEcoute() async {
        let c = FauxCerveau()
        let long = String(repeating: "Voici une réponse vraiment complète. ", count: 8)
        c.reponses = [long]
        let b = await Banc(cerveau: c, mode: .cloudAutorise)
        b.ecoute.enSession = true
        await b.pilote.signaler()
        XCTAssertEqual(b.voyant.annonces.last, .etat("ecoute"))
        let n = b.voyant.annonces.count
        await b.pilote.signaler()
        XCTAssertEqual(b.voyant.annonces.count, n)                        // annoncé seulement au changement
        // « Orso » seul (23/12) : « Oui ? » discret dans la bulle, jamais à voix haute
        await b.pilote.evenementVoix(.presence)
        XCTAssertEqual(b.voyant.annonces.filter { if case .pense = $0 { return true }; return false }, [.pense("Oui ?")])
        XCTAssertTrue(b.voyant.paroles.isEmpty)
        b.ecoute.enSession = false
        await b.pilote.signaler()
        XCTAssertEqual(b.voyant.annonces.last, .etat("repos"))
        await b.dire("Explique-moi ce que fait cette page")
        XCTAssertTrue(b.voyant.annonces.contains(.reponse(long)))          // réponse finale entière
        XCTAssertFalse(b.voyant.textes.contains { $0.contains("J'écoute") || $0.contains("Je m'en occupe") })
        XCTAssertTrue(b.voyant.paroles.isEmpty)                             // demande écrite : pas de voix
    }

    func testVoixSeulementPourUneQuestionOrale() async {
        let c = FauxCerveau()
        c.reponses = ["Il est 14 h 32. Bonne journée !", "Safari ouvert."]
        let b = await Banc(cerveau: c, mode: .cloudAutorise)
        await b.pilote.instruction("Quelle heure est-il ?", parVoix: true)
        await b.pilote.attendreRepos()
        XCTAssertEqual(b.voyant.paroles, ["Il est 14 h 32. Bonne journée !"])
        await b.pilote.instruction("Mets le site de la météo", parVoix: true)
        await b.pilote.attendreRepos()
        XCTAssertEqual(b.voyant.paroles.count, 2)                          // il t'a parlé : tu réponds à voix haute (22/12)
        await b.pilote.instruction("Tais-toi", parVoix: true)
        c.reponses = ["Fait."]
        await b.pilote.instruction("Ferme la météo", parVoix: true)
        await b.pilote.attendreRepos()
        XCTAssertEqual(b.voyant.paroles.count, 2)                          // « tais-toi » : par écrit
    }

    func testDecoupageDesPhrasesPourLaVoix() {
        XCTAssertEqual(decouperPhrases("Il est 14 h 32. Bonne journée ! Tu veux autre chose ?"),
                       ["Il est 14 h 32.", "Bonne journée !", "Tu veux autre chose ?"])
        XCTAssertEqual(decouperPhrases("Ok. Firefox est ouvert sur ta page."), ["Ok. Firefox est ouvert sur ta page."])
        XCTAssertEqual(decouperPhrases("Résumé : **trois** points"), ["Résumé : trois points"])
    }

    // MARK: intentions

    func testDemandesDAvis() {
        for t in ["analyse tout le profil", "qu'est-ce que tu en penses ?", "dis-moi ce que tu penses de ma bio", "ton avis sur mes photos"] {
            XCTAssertTrue(DemandeAvis.estAvis(simplifier(t)), t)
        }
        for t in ["revoir mon profil, l'améliorer", "change ma bio", "ouvre Safari"] { XCTAssertFalse(DemandeAvis.estAvis(simplifier(t)), t) }
        XCTAssertTrue(SUITE_COURTE.entier(simplifier("et après")))
        XCTAssertTrue(SUITE_COURTE.entier(simplifier("pourquoi ?")))
        XCTAssertFalse(SUITE_COURTE.entier(simplifier("et après ouvre Safari")))
    }
}

final class Boite2: @unchecked Sendable {
    private let v = NSLock()
    private var x: String?
    func poser(_ s: String) { v.withLock { x = s } }
    var valeur: String? { v.withLock { x } }
}
