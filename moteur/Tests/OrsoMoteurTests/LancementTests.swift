import XCTest
@testable import OrsoMoteur

final class FaussesSondes: SondesAssistant, @unchecked Sendable {
    private let v = NSLock()
    var ecran = true, acces = false
    private(set) var ouvertes: [String] = []
    private(set) var demandes: [String] = []
    func permissions() -> (ecran: Bool, acces: Bool) { v.withLock { (ecran, acces) } }
    func demanderEcran() { v.withLock { demandes.append("ecran") } }
    func demanderAccessibilite() { v.withLock { demandes.append("acces") } }
    func ouvrir(_ adresse: String) { v.withLock { ouvertes.append(adresse) } }
    func relancer() { v.withLock { demandes.append("relancer") } }
}

struct FauxTelechargeur: Telechargeur {
    let contenus: [String: Data]
    func telecharger(_ url: URL, vers fichier: URL) async throws {
        guard let d = contenus[url.lastPathComponent] else { throw ErreurOutil("absent") }
        try d.write(to: fichier)
    }
}

func dossierTemporaire(_ nom: String) -> URL {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("orso-\(nom)-" + UUID().uuidString)
    try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
}

func capacites(agents: [String: String] = [:], ollama: Bool = false, apple: Bool = false) -> CapacitesPoste {
    CapacitesPoste(systeme: "macOS", versionSysteme: "26.1.0", architecture: "arm64", puceApple: true, rosetta: false, macIntel: false,
                   memoireGo: 16, appleIntelligence: apple, raisonAppleIntelligence: "", ollama: ollama, ollamaInstalle: ollama,
                   agents: agents, notes: [])
}

final class LancementTests: XCTestCase {

    // MARK: politique vue par les cerveaux

    func testPolitiqueAgentSansPiloteEstLocalStricte() async {
        let p = PolitiqueAgent()
        let distant = await p.decider(DemandeDonnees(fournisseur: "anthropic", niveaux: [.d1, .d2], finalite: "t"))
        let local = await p.decider(DemandeDonnees(fournisseur: nil, niveaux: [.d3], finalite: "t"))
        XCTAssertEqual(local, .autoriser)
        if case .refuser = distant {} else { XCTFail("\(distant)") }
    }

    func testPolitiqueAgentSuitLaVraiePolitique() async {
        let b = await Banc(cerveau: nil, mode: .cloudPonctuel)
        let p = PolitiqueAgent()
        p.pilote = b.pilote
        let d1 = await p.decider(DemandeDonnees(fournisseur: "anthropic", niveaux: [.d1, .d2], finalite: "t"))
        if case .confirmer = d1 {} else { XCTFail("\(d1)") }
        let secret = await p.decider(DemandeDonnees(fournisseur: "anthropic", niveaux: [.d2, .secret], finalite: "t"))
        if case .refuser = secret {} else { XCTFail("\(secret)") }
        b.pilote.politique.choisirMode(.cloudAutorise)
        b.pilote.politique.autoriserCaptures("anthropic", false)
        let texte = await p.decider(DemandeDonnees(fournisseur: "anthropic", niveaux: [.d1, .d2], finalite: "t"))
        XCTAssertEqual(texte, .autoriser)
        let capture = await p.decider(DemandeDonnees(fournisseur: "anthropic", niveaux: [.d1, .d2, .d3], finalite: "t"))
        if case .confirmer = capture {} else { XCTFail("\(capture)") }
        let openai = await p.decider(DemandeDonnees(fournisseur: "openai", niveaux: [.d1], finalite: "t"))
        if case .refuser = openai {} else { XCTFail("\(openai)") }
    }

    // MARK: routeur comme source du Pilote

    func banc(_ entrees: [FauxCerveau], mode: ModeConfidentialite) async -> (Pilote, FauxMains, FauxVoyant) {
        let d = dossierTemporaire("routeur")
        let mains = FauxMains()
        mains.poser(FENETRE)
        let voyant = FauxVoyant()
        let source = SourceDifferee()
        let pilote = Pilote(mains: mains, voyant: voyant, systeme: FauxSysteme(), cerveaux: source, dossier: d, maison: d,
                            executeur: FauxExecuteur())
        pilote.politique.choisirMode(mode)
        let politique = PolitiqueAgent()
        politique.pilote = pilote
        source.source = AssemblageCerveaux.routeur(entrees.map { EntreeRouteur($0, cout: $0.fournisseurDistant == nil ? .gratuit : .abonnement) },
                                                    reglages: ReglagesCerveaux(), politique: politique)
        await pilote.regler(rythme: 0.001, patience: 5)
        await pilote.demarrer()
        return (pilote, mains, voyant)
    }

    func testLocalStrictLeRouteurNeDonneQueLeLocal() async {
        let claude = FauxCerveau("claude-code", distant: "anthropic"), local = FauxCerveau("ollama:qwen", distant: nil)
        let (p, _, voyant) = await banc([claude, local], mode: .localStrict)
        await p.instruction("Résume la page ouverte")
        await p.attendreRepos()
        XCTAssertEqual(claude.tours, 0)
        XCTAssertEqual(local.tours, 1)
        let s = await p.session
        XCTAssertEqual(s?.identifiant, "ollama:qwen")
        XCTAssertFalse(voyant.textes.contains { $0.contains("Pas compris") })
    }

    func testAuCasParCasLAccordDuPiloteSuffitAuGarde() async {
        let claude = FauxCerveau("claude-code", distant: "anthropic")
        let (p, _, _) = await banc([claude], mode: .cloudPonctuel)
        await p.instruction("Résume la page ouverte")
        var reponse: String?
        for _ in 0..<500 {
            if let a = await p.accordEnAttente { reponse = a.texte; await p.repondre(a.id, true); break }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        await p.attendreRepos()
        XCTAssertEqual(reponse?.contains("Claude (Anthropic)"), true)
        XCTAssertEqual(claude.tours, 1)            // le garde du routeur laisse passer : accord donné par le Pilote
        await p.instruction("Et maintenant l'autre page")
        for _ in 0..<500 {
            if let a = await p.accordEnAttente { await p.repondre(a.id, false); break }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        await p.attendreRepos()
        XCTAssertEqual(claude.tours, 1)            // refus : rien n'est parti
    }

    // MARK: construction des cerveaux

    func contexte(_ d: URL) -> ContexteCerveaux {
        ContexteCerveaux(dossier: d, mcpJeton: "secret-mcp-de-test", consignes: { nom in Consignes.texte(mode: "Local strict", cerveau: nom) },
                         coffre: CoffreMemoire())
    }

    func testEntreesParDefautAgentsDetectesEtLocauxSeulement() async {
        let d = dossierTemporaire("entrees")
        let c = capacites(agents: ["claude": "/usr/local/bin/claude", "codex": "/opt/homebrew/bin/codex"], ollama: true)
        var r = ReglagesCerveaux()
        r.api = [ReglagesCerveaux.API(fournisseur: "mistral", modele: "mistral-large", active: true)]       // sans tarif
        let (e, notes) = AssemblageCerveaux.entrees(capacites: c, reglages: r, contexte: contexte(d), modelesOllama: ["qwen2.5:7b", "llama3"])
        XCTAssertEqual(e.map(\.cerveau.identifiant), ["claude-code", "codex", "ollama:qwen2.5:7b"])
        XCTAssertTrue(notes.contains { $0.contains("pas de tarif") })
        let cc = e[0].cerveau as! CerveauClaudeCode
        let config = await cc.config
        XCTAssertEqual(config.mcpURL, "http://127.0.0.1:8765/mcp")
        XCTAssertEqual(config.mcpJeton, "secret-mcp-de-test")
        XCTAssertEqual(config.nomServeurMCP, "mac")
        XCTAssertEqual(config.executable, "/usr/local/bin/claude")
        XCTAssertTrue(config.consignes.contains("Mode de confidentialité actuel : Local strict"))
        XCTAssertTrue(config.consignes.contains("Claude Code (Anthropic)"))
        XCTAssertEqual(e[2].cout, .gratuit)
    }

    func testAPIPayanteSeulementAvecTarifEtPlafond() {
        let d = dossierTemporaire("api")
        var r = ReglagesCerveaux()
        r.agents = ["claude": false]
        r.api = [ReglagesCerveaux.API(fournisseur: "openai", modele: "gpt-x", active: true, tarif: .init(entree: 1, sortie: 4)),
                 ReglagesCerveaux.API(fournisseur: "grok", modele: "grok-y", active: false, tarif: .init(entree: 1, sortie: 4)),
                 ReglagesCerveaux.API(fournisseur: "lmstudio", modele: "qwen", active: true)]
        let c = capacites(agents: ["claude": "/x/claude"])
        let (sansPlafond, notes) = AssemblageCerveaux.entrees(capacites: c, reglages: r, contexte: contexte(d))
        XCTAssertEqual(sansPlafond.map(\.cerveau.identifiant), ["lmstudio:qwen"])            // local : pas de tarif exigé
        XCTAssertTrue(notes.contains { $0.contains("plafond") })
        r.plafond_usd = 5
        let (avec, _) = AssemblageCerveaux.entrees(capacites: c, reglages: r, contexte: contexte(d))
        XCTAssertEqual(avec.map(\.cerveau.identifiant), ["openai:gpt-x", "lmstudio:qwen"])
        XCTAssertEqual(avec[0].cout, .payant)
        XCTAssertEqual(avec[0].cerveau.fournisseurDistant, "openai")
    }

    func testReglagesLusDansLeFichier() throws {
        let d = dossierTemporaire("reglages")
        XCTAssertEqual(ReglagesCerveaux.lire(d), ReglagesCerveaux())
        try Data(#"{"ordre":["ollama:qwen","claude-code"],"agents":{"codex":false},"plafond_usd":3,"api":[{"fournisseur":"mistral","modele":"m","active":true,"tarif":{"entree":2,"sortie":6}}]}"#.utf8)
            .write(to: d.appendingPathComponent("cerveaux.json"))
        let r = ReglagesCerveaux.lire(d)
        XCTAssertEqual(r.ordre, ["ollama:qwen", "claude-code"])
        XCTAssertEqual(r.agents?["codex"], false)
        XCTAssertEqual(r.api?.first?.tarif, .init(entree: 2, sortie: 6))
    }

    // MARK: modèles de la voix

    func testSHA256() {
        XCTAssertEqual(EmpreinteSHA256.hex(Data()), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(EmpreinteSHA256.hex(Data("abc".utf8)), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        var s = EmpreinteSHA256()
        for _ in 0..<1000 { s.ajouter(Data(repeating: 0x61, count: 1000)) }        // « a » × 1 000 000, par morceaux
        XCTAssertEqual(s.finir(), "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
        XCTAssertEqual(EmpreinteSHA256.hex(Data(repeating: 0x61, count: 1_000_000)), "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
    }

    func testListeDesModelesIdentiqueAuPython() {
        XCTAssertEqual(ModelesVoix.LISTE.map(\.empreinte), ["9e2449e1087496d8d4caba907f23e0bd3f78d91fa552479bb9c23ac09cbb1fd6",
                                                            "98daf9bcf1c8abf3db374fec4c27a5eda7c58705bb3f180d057b085a72a88bb5",
                                                            "a2bc508667e1016024d4a335627c1f3d866a0b9e70a2279fed299b18e756e3d1"])
    }

    func testInstallationVerifieLesEmpreintes() async throws {
        let d = dossierTemporaire("modeles")
        // une vraie archive .tar.bz2 contenant parakeet/tokens.txt
        let src = dossierTemporaire("src")
        try FileManager.default.createDirectory(at: src.appendingPathComponent("parakeet"), withIntermediateDirectories: true)
        try Data("a b c".utf8).write(to: src.appendingPathComponent("parakeet/tokens.txt"))
        let tar = ["/usr/bin/tar", "/bin/tar", "/usr/local/bin/tar"].first { FileManager.default.isExecutableFile(atPath: $0) }!
        let r = await LanceurSysteme().executer(CommandeLancee(executable: tar, arguments: ["-cjf", src.appendingPathComponent("p.tar.bz2").path, "parakeet"],
                                                               environnement: ["PATH": "/usr/bin:/bin:/usr/local/bin"], dossier: src.path))
        XCTAssertEqual(r.code, 0)
        let archive = try Data(contentsOf: src.appendingPathComponent("p.tar.bz2"))
        let vad = Data("modele vad".utf8)
        let liste = [(nom: "vad.onnx", adresse: "vad.onnx", empreinte: EmpreinteSHA256.hex(vad)),
                     (nom: "parakeet.tar.bz2", adresse: "parakeet.tar.bz2", empreinte: EmpreinteSHA256.hex(archive))]
        let t = FauxTelechargeur(contenus: ["vad.onnx": vad, "parakeet.tar.bz2": archive])
        try await ModelesVoix.installer(dans: d, liste: liste, base: "https://exemple.test/", telechargeur: t)
        XCTAssertEqual(try Data(contentsOf: d.appendingPathComponent("vad.onnx")), vad)
        XCTAssertTrue(FileManager.default.fileExists(atPath: d.appendingPathComponent("parakeet/tokens.txt").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: d.appendingPathComponent("parakeet.tar.bz2.part").path))
        // fichier modifié : refusé, rien n'est gardé
        let d2 = dossierTemporaire("modeles2")
        let falsifie = FauxTelechargeur(contenus: ["vad.onnx": Data("autre chose".utf8)])
        do {
            try await ModelesVoix.installer(dans: d2, liste: [liste[0]], base: "https://exemple.test/", telechargeur: falsifie)
            XCTFail("devait refuser")
        } catch {
            XCTAssertTrue("\(error)".contains("différent de celui attendu"))
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: d2.path).isEmpty)
        // archive qui ne contient pas le modèle complet : rien n'est mis à sa place, pas de plantage
        let src3 = dossierTemporaire("src3")
        try FileManager.default.createDirectory(at: src3.appendingPathComponent("parakeet"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: src3.appendingPathComponent("parakeet/autre.txt"))
        let r3 = await LanceurSysteme().executer(CommandeLancee(executable: tar, arguments: ["-cjf", src3.appendingPathComponent("p.tar.bz2").path, "parakeet"],
                                                                environnement: ["PATH": "/usr/bin:/bin:/usr/local/bin"], dossier: src3.path))
        XCTAssertEqual(r3.code, 0)
        let tronquee = try Data(contentsOf: src3.appendingPathComponent("p.tar.bz2"))
        let d3 = dossierTemporaire("modeles3")
        do {
            try await ModelesVoix.installer(dans: d3, liste: [(nom: "parakeet.tar.bz2", adresse: "parakeet.tar.bz2", empreinte: EmpreinteSHA256.hex(tronquee))],
                                            base: "https://exemple.test/", telechargeur: FauxTelechargeur(contenus: ["parakeet.tar.bz2": tronquee]))
            XCTFail("devait refuser")
        } catch {
            XCTAssertTrue("\(error)".contains("décompression impossible"))
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: d3.path).isEmpty)
        // dossier abîmé déjà présent (sans tokens.txt) : effacé puis réinstallé
        let d4 = dossierTemporaire("modeles4")
        try FileManager.default.createDirectory(at: d4.appendingPathComponent("parakeet"), withIntermediateDirectories: true)
        try await ModelesVoix.installer(dans: d4, liste: [liste[1]], base: "https://exemple.test/", telechargeur: t)
        XCTAssertTrue(ModelesVoix.complet(d4.appendingPathComponent("parakeet")))
    }

    // MARK: assistant d'installation

    func testAssistantEtatEtActions() async throws {
        let d = dossierTemporaire("assistant")
        let bin = d.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let faux = bin.appendingPathComponent("claude")
        try Data("#!/bin/sh\nif [ \"$1 $2\" = \"auth status\" ]; then echo '{\"loggedIn\": true, \"email\": \"x@y.z\"}'; fi\n".utf8).write(to: faux)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: faux.path)
        try FileManager.default.createDirectory(at: d.appendingPathComponent("reseau"), withIntermediateDirectories: true)
        try Data(#"{"etat":"Running","nom":"mac.exemple.ts.net","https":true}"#.utf8).write(to: d.appendingPathComponent("reseau/etat.json"))
        let sondes = FaussesSondes()
        sondes.ecran = false
        let a = AssistantInstallationOrso(dossier: d, jeton: "J", modelesLivres: d.appendingPathComponent("absents"), sondes: sondes,
                                          telechargeur: FauxTelechargeur(contenus: [:]), environnement: ["PATH": bin.path, "HOME": d.path])
        sondes.ecran = true                        // autorisé après le démarrage : il faut relancer l'app
        let e = await a.etat(telephones: 2)
        for k in ["ecran", "relancer", "claude_installe", "claude_connecte", "claude_avance", "voix", "voix_avance", "connexion",
                  "tailscale", "souci", "lien_iphone", "telephones"] {
            XCTAssertNotNil(e[k], k)
        }
        XCTAssertEqual(e["relancer"], .booleen(true))
        XCTAssertEqual(e["claude_installe"], .booleen(true))
        XCTAssertEqual(e["claude_connecte"], .booleen(true))
        XCTAssertFalse(e.serialiser().contains("x@y.z"))              // jamais le compte lui-même
        XCTAssertEqual(e["tailscale"], .booleen(true))
        XCTAssertEqual(e["lien_iphone"], "https://mac.exemple.ts.net/#J")
        XCTAssertEqual(e["telephones"], 2)
        XCTAssertEqual(e["voix"], .booleen(false))
        try await a.action("ecran")
        XCTAssertEqual(sondes.demandes, ["ecran"])
        XCTAssertTrue(sondes.ouvertes.last?.hasSuffix("Privacy_ScreenCapture") ?? false)
        try await a.action("voix")                 // téléchargement impossible : échec annoncé, on peut réessayer
        try await attendre { a.avances.voix?.hasPrefix("Échec") ?? false }
        do { try await a.action("rm -rf"); XCTFail("action hors liste acceptée") } catch {}
        // réseau à connecter : la page officielle de Tailscale
        try Data(#"{"etat":"NeedsLogin","lien":"https://login.tailscale.com/a/123"}"#.utf8).write(to: d.appendingPathComponent("reseau/etat.json"))
        let e2 = await a.etat(telephones: 0)
        XCTAssertEqual(e2["connexion"], "https://login.tailscale.com/a/123")
        XCTAssertEqual(e2["souci"], "Connecte Orso à ton compte Tailscale.")
        XCTAssertNil(e2["lien_iphone"])
        try await a.action("tailscale")
        XCTAssertEqual(sondes.ouvertes.last, "https://login.tailscale.com/a/123")
    }

    // MARK: terminal

    func testTerminalSArreteMemeLanceDepuisUneTache() async throws {
        let debut = Date()
        let r = try await Task.detached { try await ExecuteurProcessus().executer("sleep 30", dossier: URL(fileURLWithPath: "/tmp"), delai: 1) }.value
        XCTAssertTrue(r.depasse)
        XCTAssertLessThan(Date().timeIntervalSince(debut), 5)
        let ok = try await ExecuteurProcessus().executer("echo un; echo deux", dossier: URL(fileURLWithPath: "/tmp"), delai: 5)
        XCTAssertEqual(ok.code, 0)
        XCTAssertEqual(ok.sortie, "un\ndeux\n")
    }
}
