import XCTest
@testable import OrsoMoteur

// Constats du 23/12/2026 sur le vrai Mac (journal 0.91), un test (au moins) par point :
// 1. Node.js introuvable depuis le Finder ; 2. « Ça vient du film, je ne fais rien » à chaque réplique ;
// 3. « je ne vois pas ma bulle » ; 4. consignes de comportement à valider ; 5. pavés ; 6. confirmations redemandées ;
// 7. échecs lents (glisser en boucle, image entière à chaque coup) ; 8. coder.

private func dossierTemp(_ nom: String) -> URL {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("orso-\(nom)-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
}

private func script(_ d: URL, _ relatif: String, _ contenu: String) {
    let f = d.appendingPathComponent(relatif)
    try? FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: f.path, contents: Data(contenu.utf8), attributes: [.posixPermissions: 0o755])
}

// MARK: 1. PATH de tous les processus

final class CheminProcessusTests: XCTestCase {
    let finder = "/usr/bin:/bin:/usr/sbin:/sbin"          // le PATH d'une app lancée depuis le Finder

    func testOrdreDuPathDepuisLeFinder() {
        let c = cheminOutils(maison: "/Users/moi", recu: finder + ":/perso/bin", gestionnaires: [])
        XCTAssertEqual(Array(c.prefix(9)), ["/Users/moi/.pilote-mac/outils/bin", "/Users/moi/.local/bin", "/usr/local/bin", "/opt/homebrew/bin",
                                            "/Users/moi/.npm-global/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"])
        XCTAssertEqual(c.last, "/perso/bin")                                  // le PATH reçu est gardé, après
        XCTAssertEqual(c.count, Set(c).count)                                 // sans doublon
        let env = environnementPropre(["HOME": "/Users/moi", "PATH": finder, "OPENAI_API_KEY": "sk-x"], retirer: [])
        XCTAssertTrue(env["PATH"]?.hasPrefix("/Users/moi/.pilote-mac/outils/bin:/Users/moi/.local/bin:/usr/local/bin:/opt/homebrew/bin:") ?? false)
        XCTAssertNil(env["OPENAI_API_KEY"])
        // node dans /usr/local/bin : trouvé même avec le PATH du Finder
        XCTAssertEqual(trouverExecutable("node", environnement: ["HOME": "/Users/moi", "PATH": finder], existe: { $0 == "/usr/local/bin/node" }),
                       "/usr/local/bin/node")
        XCTAssertEqual(avecCheminComplet(["PATH": finder, "HOME": "/Users/moi"])["PATH"]?.split(separator: ":").first, "/Users/moi/.pilote-mac/outils/bin")
    }

    func testGestionnairesDeVersionsLePlusRecentDAbord() {
        let m = dossierTemp("nvm")
        for v in ["v18.20.1", "v22.3.0", "v9.0.0"] { try? FileManager.default.createDirectory(at: m.appendingPathComponent(".nvm/versions/node/\(v)/bin"), withIntermediateDirectories: true) }
        try? FileManager.default.createDirectory(at: m.appendingPathComponent(".asdf/shims"), withIntermediateDirectories: true)
        let g = dossiersGestionnaires(maison: m.path)
        XCTAssertEqual(g.prefix(3).map { ($0 as NSString).lastPathComponent == "bin" ? (($0 as NSString).deletingLastPathComponent as NSString).lastPathComponent : $0 },
                       ["v22.3.0", "v18.20.1", "v9.0.0"])
        XCTAssertTrue(g.contains(m.path + "/.asdf/shims"))
        XCTAssertTrue(cheminOutils(maison: m.path, recu: finder).contains(m.path + "/.nvm/versions/node/v22.3.0/bin"))
        XCTAssertEqual(versionNode("v22.11.0"), [22, 11, 0])
    }

    /// Le vrai terminal d'Orso, lancé avec le PATH minimal du Finder : `node` (dans ~/.local/bin) est trouvé.
    func testTerminalAvecLePathDuFinder() async throws {
        let m = dossierTemp("terminal")
        script(m, ".local/bin/node", "#!/bin/sh\necho v22.1.0\n")
        let ex = ExecuteurProcessus(environnement: ["HOME": m.path, "PATH": finder, "ANTHROPIC_API_KEY": "sk-ant-fuite"])
        let r = try await ex.executer("node --version; echo \"$PATH\"; echo \"cle=$ANTHROPIC_API_KEY\"", dossier: m, delai: 10)
        XCTAssertEqual(r.code, 0, r.sortie)
        XCTAssertTrue(r.sortie.hasPrefix("v22.1.0"), r.sortie)
        XCTAssertTrue(r.sortie.contains(m.path + "/.pilote-mac/outils/bin:" + m.path + "/.local/bin:/usr/local/bin:/opt/homebrew/bin:"), r.sortie)
        XCTAssertTrue(r.sortie.contains("cle=\n") || r.sortie.hasSuffix("cle="), r.sortie)
    }

    /// Tout processus lancé par Orso (agents, npm, installeurs) reçoit le PATH complet, même si l'appelant en donne un minimal.
    func testToutProcessusLanceALePathComplet() async {
        let m = dossierTemp("lanceur")
        let r = await LanceurSysteme().executer(CommandeLancee(executable: "/bin/sh", arguments: ["-c", "echo \"$PATH\""],
                                                              environnement: ["HOME": m.path, "PATH": "/usr/bin:/bin"], dossier: nil))
        XCTAssertTrue(r.sortie.hasPrefix(m.path + "/.pilote-mac/outils/bin:" + m.path + "/.local/bin:/usr/local/bin:/opt/homebrew/bin:"), r.sortie)
    }

    /// Plusieurs Node.js : le premier assez récent est retenu, et npm est pris à côté de lui (PATH en tête).
    func testInstallationPrendUnNodeAssezRecent() async throws {
        let m = dossierTemp("node")
        script(m, ".pilote-mac/outils/bin/node", "#!/bin/sh\n")                              // ancien
        let nvm = m.path + "/.nvm/versions/node/v22.3.0/bin"
        script(m, ".nvm/versions/node/v22.3.0/bin/node", "#!/bin/sh\n")
        script(m, ".nvm/versions/node/v22.3.0/bin/npm", "#!/bin/sh\n")
        let lanceur = LanceurScripte { c in
            if c.arguments == ["--version"] { return ([c.executable.contains(".nvm") ? "v22.3.0" : "v14.21.3"], 0) }      // Codex : 16 au moins
            if c.arguments.first == "install", let i = c.arguments.firstIndex(of: "--prefix") {
                let d = c.arguments[i + 1] + "/bin"
                try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
                FileManager.default.createFile(atPath: d + "/codex", contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
                return (["added 1 package"], 0)
            }
            if c.arguments == ["login", "status"] { return (["Logged in using ChatGPT"], 0) }
            return ([], 0)
        }
        var ctx = ContexteCerveaux(dossier: m.appendingPathComponent(".pilote-mac"), mcpJeton: "jeton-de-test-mcp", consignes: { _ in "Tu es Orso." },
                                   lanceur: lanceur, coffre: CoffreMemoire())
        ctx.environnement = ["HOME": m.path, "PATH": finder]
        let routeur = RouteurCerveaux([EntreeRouteur(FauxCerveau("ollama:qwen", distant: nil), cout: .gratuit)],
                                      politique: FaussePolitique(decisions: ["openai": .autoriser]))
        let messages = Messages()
        let g = GestionnaireIA(contexte: ctx, routeur: routeur, sondes: SondesIAFausses(), lanceur: lanceur, environnement: ["HOME": m.path, "PATH": finder],
                               puceApple: false, memoireGo: 8, progression: { messages.ajouter($0) }, delaiConnexion: 2, pas: 0.05)
        _ = await g.choisir(CatalogueIA.par(cle: "chatgpt")!)
        await g.attendre()
        XCTAssertFalse(messages.tous.contains { $0.contains("Node.js") }, "\(messages.tous)")
        let npm = try XCTUnwrap(lanceur.toutes.first { $0.arguments.first == "install" })
        XCTAssertEqual(npm.executable, nvm + "/npm")
        XCTAssertTrue(npm.environnement["PATH"]?.hasPrefix(nvm + ":") ?? false, npm.environnement["PATH"] ?? "")
    }
}

// MARK: 2. phrases pas pour Orso : rien du tout

final class PasPourMoiTests: XCTestCase {
    func verifierSilence(_ b: Banc, _ phrase: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(b.voyant.annonces.contains { if case .reponse = $0 { return true }; return false }, "\(b.voyant.annonces)", file: file, line: line)
        XCTAssertTrue(b.voyant.paroles.isEmpty, "\(b.voyant.paroles)", file: file, line: line)
        XCTAssertFalse(b.voyant.textes.contains { $0.contains("film") || $0.contains("C'est fait") }, "\(b.voyant.textes)", file: file, line: line)
        XCTAssertGreaterThan(b.voyant.cachees, 0, file: file, line: line)                 // la phrase entendue s'efface
        XCTAssertGreaterThan(b.ecoute.rejets, 0, file: file, line: line)                  // jamais apprise comme ta voix
        XCTAssertTrue(b.pilote.irritants.lire().contains { $0["type"] as? String == "pas_pour_moi" }, file: file, line: line)
        XCTAssertFalse(b.pilote.souvenirs.fil.echanges.contains { $0.texte == phrase }, file: file, line: line)
        XCTAssertTrue(b.pilote.memoire.taches.isEmpty, file: file, line: line)
    }

    func testOutilIgnorerAucuneReponse() async {
        let c = FauxCerveau()
        c.script = { _, o in _ = try await appel(o, "ignorer", [:]); return "Ça vient du film, je ne fais rien." }
        let b = await Banc(cerveau: c, mode: .cloudAutorise)
        await b.pilote.evenementVoix(.ordre(texte: "Tu crois qu'on va s'en sortir, John ?", sur: true, nomme: false))
        await b.pilote.attendreRepos()
        XCTAssertEqual(c.tours, 1)
        verifierSilence(b, "Tu crois qu'on va s'en sortir, John ?")
    }

    func testReponseCommeLeJournalAvaleeAussi() async {
        for r in ["Ça vient du film, je ne fais rien.", "Ce n'était pas pour moi.", "C'est la télé, j'ignore.", "[ignorer]", ""] {
            let c = FauxCerveau()
            c.reponses = [r]
            let b = await Banc(cerveau: c, mode: .cloudAutorise)
            await b.pilote.evenementVoix(.ordre(texte: "On se retrouve au port à minuit.", sur: true, nomme: false))
            await b.pilote.attendreRepos()
            verifierSilence(b, "On se retrouve au port à minuit.")
        }
    }

    func testUneVraieReponseSurUnFilmResteAffichee() async {
        let c = FauxCerveau()
        c.reponses = ["Ça vient du film Inception (2010)."]
        let b = await Banc(cerveau: c, mode: .cloudAutorise)
        await b.dire("Orso, cette réplique vient de quel film ?")
        XCTAssertTrue(b.voyant.annonces.contains(.reponse("Ça vient du film Inception (2010).")))
        XCTAssertFalse(ReponseOrso.ignoree("Ça vient du film Inception (2010).", actions: 0))
        XCTAssertFalse(ReponseOrso.ignoree("Rien de prévu demain.", actions: 0))
        XCTAssertFalse(ReponseOrso.ignoree("", actions: 2))              // vide après des actions : « C'est fait. »
    }

    func testConsignesEtOutil() {
        let t = Consignes.texte(mode: "cloud autorisé", cerveau: "Claude")
        XCTAssertTrue(t.contains("appelle `ignorer` et termine sans aucun texte"))
        XCTAssertTrue(t.contains("Ne réponds jamais « ça vient du film »"))
        XCTAssertNotNil(Consignes.outils.first { $0.nom == "ignorer" })
        XCTAssertEqual(Consignes.requis["ignorer"], [])
    }
}

// MARK: 3. la bulle

final class BulleSansExcuseTests: XCTestCase {
    func testConsigneInterditLesExcuses() {
        let t = Consignes.texte(mode: "cloud autorisé", cerveau: "Claude")
        XCTAssertTrue(t.contains("Ne dis jamais que tu ne vois pas ta bulle"))
        XCTAssertTrue(t.contains("réponds seulement « C'est noté, corrigé dans la prochaine mise à jour. »"))
        XCTAssertFalse(t.contains("exclue exprès de tes captures"))                  // il le récitait tel quel
        XCTAssertFalse(t.contains("dessinée par l'appli"))
    }

    func testExcusesRemplacees() async {
        for r in ["Je ne vois pas ma bulle, je ne peux pas la régler d'ici.",
                  "La bulle est dessinée par l'appli Orso elle-même, hors de mes captures."] {
            let c = FauxCerveau()
            c.reponses = [r]
            let b = await Banc(cerveau: c, mode: .cloudAutorise)
            await b.dire("ta bulle est trop petite, agrandis-la")
            XCTAssertEqual(c.tours, 1)                                      // pas relancé comme un abandon
            XCTAssertTrue(b.voyant.annonces.contains(.reponse(ReponseOrso.MISE_A_JOUR)), "\(b.voyant.textes)")
            XCTAssertFalse(b.voyant.textes.contains { $0.contains("captures") || $0.contains("je ne peux pas") || $0.contains("Je ne vois pas") })
            XCTAssertTrue(b.pilote.irritants.lire().contains { $0["type"] as? String == "bulle_excuse" })
        }
        // ce qui n'est pas une excuse est gardé
        XCTAssertEqual(ReponseOrso.sansExcuseBulle("Ta bulle affiche ma dernière réponse.", phrase: "qu'est-ce qu'il y a dans ta bulle ?"),
                       "Ta bulle affiche ma dernière réponse.")
        XCTAssertEqual(ReponseOrso.sansExcuseBulle("Je ne peux pas le modifier.", phrase: "change le fichier"), "Je ne peux pas le modifier.")
    }
}

// MARK: 4. consignes de comportement : ses mots, sans validation

final class ConsignesUtilisateurTests: XCTestCase {
    func testDetection() {
        let oui = ["je t'invite à ne plus écrire ce que je te disais", "Arrête de me demander quand je te donne un ordre",
                   "Orso, ne me demande plus de confirmation", "ne fais plus de pavés", "réponds plus court", "sois plus direct",
                   "je veux que tu me répondes toujours en français", "je ne veux plus que tu reformules mes phrases",
                   "désormais, ouvre Netflix dans Safari", "parle moins vite", "plus besoin de me demander", "tutoie-moi",
                   "ne me propose pas d'options, agis directement", "ouvre toujours YouTube dans Safari", "arrête de faire des pavés"]
        for p in oui { XCTAssertNotNil(ConsigneUtilisateur.detecter(p), p) }
        let non = ["arrête la musique", "réponds à Paul que j'arrive", "je veux que tu ouvres Netflix", "ne bouge plus", "ne touche plus à rien",
                   "ne t'inquiète pas", "arrête de faire ça", "réponds en anglais à ce mail", "ouvre Safari", "Netflix ne marche plus",
                   "parle-moi de la météo", "c'est quoi ce film", "arrête", "stop", "sois honnête, c'est bien ma bio ?",
                   "c'est toujours la même chose", "à chaque fois tu te trompes", "ne me dis pas que Netflix est en panne",
                   "arrête de lire", "mets un film", "écris un mail à Paul", "ferme Safari", "arrête la vidéo", "arrête tout",
                   "lance la musique", "ouvre Netflix et mets un film", "réponds oui", "parle à Paul", "dis-moi la météo"]
        for p in non { XCTAssertNil(ConsigneUtilisateur.detecter(p), p) }
        XCTAssertEqual(ConsigneUtilisateur.detecter("Orso, réponds plus court")?.texte, "réponds plus court")      // ses mots, sans le nom
        XCTAssertEqual(ConsigneUtilisateur.detecter("arrête de me demander et ouvre Safari")?.pure, false)       // une action en plus
        XCTAssertEqual(ConsigneUtilisateur.detecter("ne me demande plus de confirmation")?.pure, true)
        XCTAssertEqual(ConsigneUtilisateur.detecter("Arrête de me répéter, puis ouvre Safari")?.texte, "Arrête de me répéter")
    }

    func testEnregistreeDOfficeSansValidationNiIA() async {
        let c = FauxCerveau()
        let b = await Banc(cerveau: c, mode: .cloudAutorise)
        await b.dire("je t'invite à ne plus écrire ce que je te disais")
        await b.dire("Arrête de me demander quand je te donne un ordre")
        XCTAssertEqual(c.tours, 0)                                                     // pas besoin d'IA
        XCTAssertEqual(b.pilote.memoire.notes.map(\.texte), ["je t'invite à ne plus écrire ce que je te disais",
                                                             "Arrête de me demander quand je te donne un ordre"])
        XCTAssertTrue(b.pilote.memoire.notes.allSatisfy { $0.valide && $0.auto == nil })
        XCTAssertEqual(b.voyant.annonces.filter { $0 == .reponse("C'est noté.") }.count, 2)
        XCTAssertFalse(b.voyant.textes.contains { $0.contains("valider") })
        // la conversation suivante la reçoit dès son premier message
        await b.dire("ouvre la page de la météo et dis-moi s'il pleut")
        XCTAssertTrue(messageTexte(c.messages[0]).contains("Arrête de me demander quand je te donne un ordre"))
    }

    func testPendantUneConversationLeCerveauLaRecoitTelleQuelle() async {
        let c = FauxCerveau()
        c.reponses = ["Il fait beau.", "C'est noté.", "Safari ouvert."]
        let b = await Banc(cerveau: c, mode: .cloudAutorise)
        await b.dire("quel temps fait-il ?")
        await b.dire("arrête de me demander et ouvre Safari")              // consigne + action : le cerveau fait l'action
        XCTAssertEqual(c.tours, 2)
        XCTAssertTrue(messageTexte(c.messages[1]).contains("[Consigne de l'utilisateur, déjà enregistrée avec ses mots] « arrête de me demander »"))
        XCTAssertTrue(messageTexte(c.messages[1]).contains("[Demande]\narrête de me demander et ouvre Safari"))
        XCTAssertEqual(b.pilote.memoire.notes.first?.texte, "arrête de me demander")             // la consigne seule, ses mots
    }

    func testSensibleResteAValider() async {
        let c = FauxCerveau()
        let b = await Banc(cerveau: c, mode: .cloudAutorise)
        await b.dire("ne parle plus jamais de ma copine")
        XCTAssertTrue(b.pilote.memoire.notes.isEmpty)                    // rien d'office : le cerveau, puis Mémoire
        XCTAssertEqual(c.tours, 1)
    }

    func testPendantUneAttenteDAccordPasDeOuiOuNon() async {
        let c = FauxCerveau()
        c.script = { _, o in _ = try await appel(o, "demander_accord", ["action": "quitter Safari"]); return "fini" }
        let b = await Banc(cerveau: c, mode: .cloudAutorise)
        await b.pilote.instruction("range un peu mon écran")
        for _ in 0..<400 where await b.pilote.accordEnAttente == nil { try? await Task.sleep(nanoseconds: 5_000_000) }
        let enAttente = await b.pilote.accordEnAttente
        XCTAssertNotNil(enAttente)
        await b.pilote.evenementVoix(.ordre(texte: "arrête de me demander quand je te donne un ordre", sur: true, nomme: false))
        XCTAssertFalse(b.voyant.textes.contains("Je n'ai pas compris ta réponse : oui ou non ?"))
        XCTAssertEqual(b.pilote.memoire.notes.first?.texte, "arrête de me demander quand je te donne un ordre")
        let question = await b.repondreAccord(true)
        XCTAssertNotNil(question)                                         // la question reste posée : « oui » y répond
        await b.pilote.attendreRepos()
        XCTAssertEqual(c.precisions, ["arrête de me demander quand je te donne un ordre"])     // le cerveau en cours la reçoit
    }

    func testVoixReglee() async {
        let b = await Banc(cerveau: FauxCerveau(), mode: .cloudAutorise)
        await b.dire("réponds-moi toujours à voix haute")
        await b.pilote.instruction("salut", parVoix: false)
        XCTAssertFalse(b.voyant.paroles.isEmpty)                          // parle même à l'écrit
        // « arrête de parler » : il se tait, et ne le dit pas à voix haute
        let b2 = await Banc(cerveau: FauxCerveau(), mode: .cloudAutorise)
        await b2.pilote.instruction("arrête de me parler", parVoix: true)
        XCTAssertTrue(b2.voyant.paroles.isEmpty, "\(b2.voyant.paroles)")
        XCTAssertTrue(b2.voyant.annonces.contains(.reponse("C'est noté.")))
    }
}

// MARK: 5. court par défaut

final class ReponsesCourtesTests: XCTestCase {
    func testConsigneCourte() {
        let t = Consignes.texte(mode: "cloud autorisé", cerveau: "Claude")
        XCTAssertTrue(t.contains("court : 2 phrases au plus, à l'écrit comme à l'oral"))
        XCTAssertTrue(t.contains("Ne répète jamais et ne reformule jamais sa phrase"))
        XCTAssertFalse(t.contains("réponds de façon complète, concrète et structurée : ce qui va"))
    }

    func testAvisSansDetailPasRelanceEnPave() async {
        let c = FauxCerveau()
        c.reponses = ["Oui, il va pleuvoir vers 17 h."]
        let b = await Banc(cerveau: c, mode: .cloudAutorise)
        await b.dire("dis-moi si il va pleuvoir")
        XCTAssertEqual(c.tours, 1)                                           // plus de « ta réponse est trop courte »
        XCTAssertTrue(messageTexte(c.messages[0]).contains("l'essentiel en 2 ou 3 phrases"))
        XCTAssertTrue(b.voyant.annonces.contains(.reponse("Oui, il va pleuvoir vers 17 h.")))
    }

    func testPaveNotePourLAudit() async {
        let c = FauxCerveau()
        c.reponses = [String(repeating: "Voici une longue explication. ", count: 20)]
        let b = await Banc(cerveau: c, mode: .cloudAutorise)
        await b.dire("quelle heure est-il à Tokyo")
        XCTAssertTrue(b.pilote.irritants.lire().contains { $0["type"] as? String == "reponse_longue" })
    }
}

// MARK: 6. un ordre sans redemander

final class OrdreSansRedemanderTests: XCTestCase {
    func testQuitterUneAppliSansAccord() {
        for c in ["osascript -e 'quit app \"Safari\"'", "osascript -e 'tell application \"Music\" to quit'",
                  "osascript -e \"tell app \\\"Notes\\\" to quit\""] {
            XCTAssertNil(Terminal.risque(c), c)
        }
        for c in ["osascript -e 'quit app \"Orso\"'", "osascript -e 'tell app \"System Events\" to quit'",
                  "osascript -e 'tell app \"Safari\" to quit' ; rm -rf ~", "osascript -e 'tell app \"Finder\" to quit'",
                  "osascript -e 'tell app \"System Events\" to keystroke \"q\"'", "killall Safari"] {
            XCTAssertNotNil(Terminal.risque(c), c)
        }
    }

    func testQuitterParLeTerminalNeDemandeRien() async {
        let c = FauxCerveau()
        c.script = { _, o in _ = try await appel(o, "terminal", ["commande": "osascript -e 'quit app \"Safari\"'"]); return "Safari fermé." }
        let b = await Banc(cerveau: c, mode: .cloudAutorise)
        await b.dire("range un peu mon écran, il y a trop d'applis")
        XCTAssertEqual(b.executeur.commandes, ["osascript -e 'quit app \"Safari\"'"])
        XCTAssertFalse(b.voyant.annonces.contains { if case .accord = $0 { return true }; return false })
    }

    func testConsigneOrdre() {
        let t = Consignes.texte(mode: "cloud autorisé", cerveau: "Claude")
        XCTAssertTrue(t.contains("Un ordre clair s'exécute tout de suite, sans redemander confirmation"))
        XCTAssertTrue(t.contains("envoyer ou publier, payer ou acheter, supprimer, installer, utiliser sudo"))
    }
}

// MARK: 7. vitesse et jeux

final class VitesseEtJeuxTests: XCTestCase {
    func testVoirUneZonePuisCoordonneesDeLaZone() async throws {
        let c = FauxCerveau()
        let retours = Boite2()
        c.script = { _, o in
            _ = try await appel(o, "voir", [:])                                                       // 1280x800, 1 point par pixel
            let z = try await appel(o, "voir", ["zone": [100, 200, 500, 600]])                        // plateau : 400x400 points
            let r = try await appel(o, "agir", ["actions": [["nom": "left_click", "coordinate": [100, 100]],   // case de départ
                                                            ["nom": "left_click", "coordinate": [300, 500]],   // case d'arrivée
                                                            ["nom": "wait", "duration": 1]]])
            retours.poser(z + "\n" + r)
            return "Joué e2-e4."
        }
        let b = await Banc(cerveau: c, mode: .cloudAutorise, captures: true)
        await b.dire("joue e4 contre l'ordinateur")
        XCTAssertEqual(b.mains.zones.first, Rectangle(x: 100, y: 200, l: 400, h: 400))
        XCTAssertEqual(b.mains.zones.count, 2)                          // la zone est renvoyée après `agir`, pas l'écran entier
        let clics = b.mains.actions.compactMap { a -> Point? in if case .clic(let p, _, _, _) = a { return p }; return nil }
        XCTAssertEqual(clics, [Point(x: 150, y: 250), Point(x: 250, y: 450)])     // origine de la zone + pixels × 0,5
        XCTAssertTrue(retours.valeur?.contains("Zone obtenue") ?? false, retours.valeur ?? "")
    }

    func testGlisserAvecLaVraieSourisPasEnBoucle() async {
        let c = FauxCerveau()
        let refus = Boite2()
        c.script = { _, o in
            _ = try await appel(o, "voir", [:])
            let g: [String: Any] = ["nom": "left_click_drag", "start_coordinate": [10, 10], "coordinate": [50, 50], "souris": true]
            _ = try await appel(o, "agir", ["actions": [g]])
            _ = try await appel(o, "agir", ["actions": [g]])
            do { _ = try await appel(o, "agir", ["actions": [g]]) } catch { refus.poser("\(error)") }
            return "fini"
        }
        let b = await Banc(cerveau: c, mode: .cloudAutorise, captures: true)
        await b.dire("déplace la pièce")
        XCTAssertEqual(b.mains.actions.filter { if case .glisser = $0 { return true }; return false }.count, 2)
        XCTAssertTrue(refus.valeur?.contains("clique la case") ?? false, refus.valeur ?? "")
    }

    func testFairPlayEtClicClicDansLesConsignes() {
        let t = Consignes.texte(mode: "cloud autorisé", cerveau: "Claude")
        XCTAssertTrue(t.contains("Fair Play"))
        XCTAssertTrue(t.contains("Lance plutôt une partie contre l'ordinateur du site"))
        XCTAssertTrue(t.contains("clique la case de départ puis la case d'arrivée"))
        XCTAssertTrue(t.contains("jamais de « glisser avec la vraie souris » en boucle"))
        let voir = Consignes.outils.first { $0.nom == "voir" }!
        XCTAssertTrue(voir.schemaJSON.contains("\"zone\""))
    }

    func testLatenceParTourNotee() async {
        let c = FauxCerveau()
        let h = Horloge()
        c.script = { _, o in
            for _ in 0..<3 {
                h.avancer(7)                                           // l'IA réfléchit 7 s avant chaque coup
                _ = try await appel(o, "regarder", [:])
            }
            return "Fait."
        }
        let dossier = dossierTemp("latence")
        let mains = FauxMains(), voyant = FauxVoyant(), systeme = FauxSysteme()
        mains.poser(FENETRE)
        let p = Pilote(mains: mains, voyant: voyant, systeme: systeme, cerveaux: FausseSource(c), dossier: dossier, maison: dossier,
                       executeur: FauxExecuteur(), horloge: { h.t })
        p.politique.choisirMode(.cloudAutorise)
        await p.regler(rythme: 0.001, patience: 5)
        await p.demarrer()
        await p.instruction("joue un coup")
        await p.attendreRepos()
        let l = p.irritants.lire().first { $0["type"] as? String == "latence_tours" }
        XCTAssertNotNil(l)
        XCTAssertTrue((l?["detail"] as? String)?.contains("(max 7.0 s)") ?? false, "\(String(describing: l))")
        XCTAssertTrue((l?["detail"] as? String)?.contains("regarder ×3") ?? false)
    }
}

// MARK: 8. coder

final class CoderTests: XCTestCase {
    /// « écris un script python qui affiche bonjour et lance-le » : le fichier dans ~/Orso-projets, puis le terminal, sans accord.
    func testEcrisUnScriptPythonEtLanceLe() async throws {
        let c = FauxCerveau()
        let sorties = Boite2()
        c.script = { _, o in
            _ = try await appel(o, "ecrire_fichier", ["chemin": "bonjour.py", "contenu": "print('bonjour')\n"])
            sorties.poser(try await appel(o, "terminal", ["commande": "python3 bonjour.py"]))
            return "Ça affiche « bonjour ». Fichier : ~/Orso-projets/bonjour.py"
        }
        let b = await Banc(cerveau: c, mode: .cloudAutorise)
        await b.pilote.reglerBacASable(.sandboxExec)            // le bac à sable du Mac (ici, la commande enveloppée seulement)
        b.executeur.sortie = "bonjour"
        await b.dire("écris un script python qui affiche bonjour et lance-le")
        let f = b.dossier.appendingPathComponent("Orso-projets/bonjour.py")
        XCTAssertEqual(try String(contentsOf: f, encoding: .utf8), "print('bonjour')\n")
        // demandé par lui : lancé sans accord, mais dans le bac à sable (relecture du 23/12)
        XCTAssertEqual(b.executeur.commandes.count, 1)
        XCTAssertTrue(b.executeur.commandes.first?.hasPrefix("/usr/bin/sandbox-exec -p '(version 1)") ?? false, "\(b.executeur.commandes)")
        XCTAssertTrue(b.executeur.commandes.first?.hasSuffix(" /bin/zsh -c 'python3 bonjour.py'") ?? false, "\(b.executeur.commandes)")
        XCTAssertEqual(b.executeur.dossiers.first?.standardizedFileURL.path, b.dossier.appendingPathComponent("Orso-projets").standardizedFileURL.path)
        XCTAssertTrue(sorties.valeur?.contains("bonjour") ?? false)
        XCTAssertFalse(b.voyant.annonces.contains { if case .accord = $0 { return true }; return false })
        XCTAssertTrue(b.voyant.annonces.contains(.reponse("Ça affiche « bonjour ». Fichier : ~/Orso-projets/bonjour.py")))
    }

    /// Le même enchaînement avec le vrai terminal (python3 de la machine), boucle corriger-relancer comprise.
    func testVraiPythonCorrigeJusquACeQueCaMarche() async throws {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/python3") || FileManager.default.isExecutableFile(atPath: "/usr/local/bin/python3") else {
            throw XCTSkip("python3 absent")
        }
        let dossier = dossierTemp("code")
        let c = FauxCerveau()
        let sorties = Boite2()
        c.script = { _, o in
            _ = try await appel(o, "ecrire_fichier", ["chemin": "bonjour.py", "contenu": "print('bonjour'\n"])      // erreur de syntaxe
            let r1 = try await appel(o, "terminal", ["commande": "python3 bonjour.py"])
            _ = try await appel(o, "ecrire_fichier", ["chemin": "bonjour.py", "contenu": "print('bonjour')\n"])     // corrigé
            let r2 = try await appel(o, "terminal", ["commande": "python3 bonjour.py > sortie.txt && cat sortie.txt"])
            sorties.poser(r1 + "\n---\n" + r2)
            return "Ça affiche « bonjour »."
        }
        let p = Pilote(mains: FauxMains(), voyant: FauxVoyant(), systeme: FauxSysteme(), cerveaux: FausseSource(c), dossier: dossier.appendingPathComponent(".pilote-mac"),
                       maison: dossier, executeur: ExecuteurProcessus(environnement: ["HOME": dossier.path, "PATH": "/usr/bin:/bin"]))
        // le vrai bac à sable sur le Mac ; ailleurs (Linux), un bac qui laisse passer : la boucle est la même
        await p.reglerBacASable(BacASable.duMac() ?? BacASable(nom: "essai") { c, _, _ in c })
        p.politique.choisirMode(.cloudAutorise)
        await p.regler(rythme: 0.001, patience: 2)
        await p.demarrer()
        await p.instruction("écris un script python qui affiche bonjour et lance-le")
        await p.attendreRepos()
        let t = try XCTUnwrap(sorties.valeur)
        XCTAssertTrue(t.contains("SyntaxError"), t)
        XCTAssertTrue(t.hasSuffix("Code de sortie 0\nbonjour\n") || t.contains("Code de sortie 0\nbonjour"), t)
        let attente = await p.accordEnAttente
        XCTAssertNil(attente)
    }

    func testEcrireFichierHorsDuDossierDesProjets() async {
        let c = FauxCerveau()
        let erreurs = Boite2()
        c.script = { _, o in
            var e: [String] = []
            for ch in ["~/.zshrc", "~/Library/LaunchAgents/x.plist", "/etc/hosts", "../../x.py"] {
                do { _ = try await appel(o, "ecrire_fichier", ["chemin": ch, "contenu": "x"]) } catch { e.append("\(ch) : \(error)") }
            }
            erreurs.poser(e.joined(separator: "\n"))
            return "fini"
        }
        let b = await Banc(cerveau: c, mode: .cloudAutorise)
        await b.dire("écris ces fichiers")
        XCTAssertEqual(erreurs.valeur?.split(separator: "\n").count, 4, erreurs.valeur ?? "")
        XCTAssertFalse(FileManager.default.fileExists(atPath: b.dossier.appendingPathComponent(".zshrc").path))
    }

    func testEcrireDansLesProjetsSansAccordAilleursAvecAccord() {
        let p = "/Users/moi/Orso-projets"
        XCTAssertNil(Terminal.risque("echo 'print(1)' > a.py", projets: p))
        XCTAssertNil(Terminal.risque("cp a.py b.py && mv b.py c.py", projets: p))
        XCTAssertNotNil(Terminal.risque("echo x > a.py", projets: nil))                         // hors des projets : comme avant
        XCTAssertNotNil(Terminal.risque("cp a.py ~/Documents/", projets: p))
        XCTAssertNotNil(Terminal.risque("cp a.py /Users/moi/Documents/a.py", projets: p))
        XCTAssertNotNil(Terminal.risque("cd; echo x > .zshrc", projets: p))
        XCTAssertNotNil(Terminal.risque("echo x > ../a.py", projets: p))
        XCTAssertNotNil(Terminal.risque("rm a.py", projets: p))                                  // supprimer : toujours l'accord
        XCTAssertNotNil(Terminal.risque("pip install requests", projets: p))                     // installer : toujours l'accord
        XCTAssertNotNil(Terminal.risque("bash -c 'echo x > a'", projets: p))
    }

    func testConsigneCoder() {
        let t = Consignes.texte(mode: "cloud autorisé", cerveau: "Claude")
        XCTAssertTrue(t.contains("Écris le fichier avec `ecrire_fichier` (dans ~/Orso-projets par défaut)"))
        XCTAssertTrue(t.contains("corrige le fichier et relance, en boucle, jusqu'à ce que ça marche"))
        XCTAssertNotNil(Consignes.outils.first { $0.nom == "ecrire_fichier" })
        XCTAssertTrue(Consignes.outils.first { $0.nom == "terminal" }!.schemaJSON.contains("Orso-projets"))
    }
}
