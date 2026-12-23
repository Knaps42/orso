import XCTest
@testable import OrsoMoteur

/// Processus factice qui rend des lignes et un code dès que l'entrée est fermée.
final class ProcessusEcrit: ProcessusVivant, @unchecked Sendable {
    let lignes: AsyncStream<String>
    private let cont: AsyncStream<String>.Continuation
    private let v = NSLock()
    private var code: Int32?
    private var attentes: [CheckedContinuation<Int32, Never>] = []
    private let sortie: [String], fin: Int32
    var ecrit: [String] = []
    init(_ sortie: [String], code: Int32 = 0) {
        var c: AsyncStream<String>.Continuation!
        lignes = AsyncStream { c = $0 }
        cont = c; self.sortie = sortie; fin = code
    }
    func ecrire(_ ligne: String) throws { v.withLock { ecrit.append(ligne) } }
    func fermerEntree() {
        for l in sortie { cont.yield(l) }
        cont.finish()
        let a = v.withLock { () -> [CheckedContinuation<Int32, Never>] in code = fin; let a = attentes; attentes = []; return a }
        a.forEach { $0.resume(returning: fin) }
    }
    func interrompre() {}
    func terminer() { fermerEntree() }
    var enVie: Bool { v.withLock { code == nil } }
    var erreurs: String { "" }
    func attendre() async -> Int32 {
        await withCheckedContinuation { c in
            v.lock()
            if let k = code { v.unlock(); c.resume(returning: k) } else { attentes.append(c); v.unlock() }
        }
    }
}

/// Lanceur scripté : une règle par commande (premier argument qui correspond).
final class LanceurScripte: Lanceur, @unchecked Sendable {
    private let v = NSLock()
    private(set) var commandes: [CommandeLancee] = []
    let regle: @Sendable (CommandeLancee) -> ([String], Int32)
    init(_ r: @escaping @Sendable (CommandeLancee) -> ([String], Int32)) { regle = r }
    func lancer(_ c: CommandeLancee) throws -> ProcessusVivant {
        v.withLock { commandes.append(c) }
        let (s, code) = regle(c)
        return ProcessusEcrit(s, code: code)
    }
    var toutes: [CommandeLancee] { v.withLock { commandes } }
}

final class SondesIAFausses: SondesIA, @unchecked Sendable {
    private let v = NSLock()
    private var _pages: [String] = [], _terminaux: [URL] = [], _applis: [String] = []
    var pages: [String] { v.withLock { _pages } }
    var terminaux: [URL] { v.withLock { _terminaux } }
    var applis: [String] { v.withLock { _applis } }
    var surTerminal: ((URL) -> Void)?
    func ouvrir(_ adresse: String) { v.withLock { _pages.append(adresse) } }
    func ouvrirTerminal(_ script: URL) { v.withLock { _terminaux.append(script) }; surTerminal?(script) }
    func ouvrirApp(_ chemin: String) { v.withLock { _applis.append(chemin) } }
}

final class Messages: @unchecked Sendable {
    private let v = NSLock()
    private var m: [String] = []
    func ajouter(_ s: String) { v.withLock { m.append(s) } }
    var tous: [String] { v.withLock { m } }
}

final class CatalogueIATests: XCTestCase {
    var maison: URL!

    override func setUp() {
        maison = FileManager.default.temporaryDirectory.appendingPathComponent("orso-catalogue-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: maison, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: maison) }

    var env: [String: String] { ["HOME": maison.path, "PATH": "/usr/bin:/bin"] }

    func executable(_ dossier: String, _ nom: String) {
        let d = maison.appendingPathComponent(dossier)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let f = d.appendingPathComponent(nom)
        FileManager.default.createFile(atPath: f.path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
    }

    func contexte(_ l: Lanceur) -> ContexteCerveaux {
        var x = ContexteCerveaux(dossier: maison.appendingPathComponent(".pilote-mac"), mcpJeton: JETON, consignes: { _ in "Tu es Orso." },
                                 lanceur: l, coffre: CoffreMemoire())
        x.environnement = env
        return x
    }

    func ligne(_ id: String, _ dispo: Bool, raison: String = "") -> LigneCerveau {
        LigneCerveau(id: id, nom: id, disponible: dispo, raison: raison, choisi: false, destinataire: "")
    }

    // MARK: catalogue et états

    func testCatalogueCompletForfaitsDAbord() {
        let cles = CatalogueIA.toutes.map(\.cle)
        for c in ["claude", "chatgpt", "gemini", "mistral", "grok", "qwen", "copilot", "perplexity", "deepseek", "ollama", "lmstudio", "apple"] {
            XCTAssertTrue(cles.contains(c), c)
        }
        let chatgpt = CatalogueIA.par(cle: "chatgpt")!
        XCTAssertTrue(chatgpt.note.contains("Go"))
        XCTAssertEqual(chatgpt.connexion, .navigateur(["login"]))
        XCTAssertEqual(CatalogueIA.par(famille: .gemini)?.agent, "agy")          // le forfait Google passe par Antigravity
        XCTAssertNotNil(CatalogueIA.par(cle: "perplexity")?.site)
        for ia in CatalogueIA.toutes { XCTAssertTrue(ia.source.hasPrefix("https://"), ia.cle) }
        XCTAssertEqual(CatalogueIA.pour(cerveau: "ollama:qwen2.5:7b")?.cle, "ollama")
        XCTAssertEqual(CatalogueIA.pour(cerveau: "grok-cli")?.cle, "grok")
        XCTAssertEqual(CatalogueIA.pour(cerveau: "iphone-apple")?.cle, "apple")
    }

    func testEtats() {
        let intel = CatalogueIA.Poste(puceApple: false, maison: maison.path)
        let rien: (String) -> String? = { _ in nil }
        func e(_ c: String, _ l: [LigneCerveau] = [], trouve: @escaping (String) -> String? = rien, existe: @escaping (String) -> Bool = { _ in false },
               poste: CatalogueIA.Poste? = nil) -> EtatIA {
            CatalogueIA.etat(CatalogueIA.par(cle: c)!, lignes: l, poste: poste ?? intel, trouve: trouve, existe: existe)
        }
        XCTAssertEqual(e("chatgpt"), .aInstaller)
        XCTAssertEqual(e("chatgpt", trouve: { $0 == "codex" ? "/x/codex" : nil }), .aConnecter)
        XCTAssertEqual(e("chatgpt", [ligne("codex", false, raison: "Codex n'est pas connecté")], trouve: { _ in "/x" }), .aConnecter)
        XCTAssertEqual(e("chatgpt", [ligne("codex", true)]), .prete)
        XCTAssertEqual(e("chatgpt", [ligne("codex", false, raison: "Confidentialité : mode local strict")]), .prete)
        XCTAssertEqual(e("perplexity"), .viaSite)
        XCTAssertEqual(e("deepseek"), .viaSite)
        if case .incompatible = e("lmstudio") {} else { XCTFail("LM Studio : Mac à puce Apple seulement") }
        XCTAssertEqual(e("lmstudio", poste: CatalogueIA.Poste(puceApple: true, maison: maison.path)), .aInstaller)
        if case .incompatible = e("apple") {} else { XCTFail("Apple sur Mac Intel sans iPhone") }
        XCTAssertEqual(e("apple", [ligne("iphone-apple", true)]), .prete)
        XCTAssertEqual(e("ollama"), .aInstaller)
        XCTAssertEqual(e("ollama", existe: { $0.hasSuffix("/Applications/Ollama.app") }), .aConnecter)
        XCTAssertEqual(e("ollama", [ligne("ollama:qwen2.5:3b", true)]), .prete)
        XCTAssertEqual(CatalogueIA.libelle(.aConnecter, pour: CatalogueIA.par(cle: "ollama")!), "modèle à télécharger")
        XCTAssertFalse(EtatIA.incompatible("x").actionnable)
        XCTAssertTrue(EtatIA.viaSite.actionnable)
    }

    func testPlanQuandOnChoisitUneAbsente() {
        let h = "/Users/moi"
        XCTAssertEqual(PlanIA.etapes(CatalogueIA.par(cle: "chatgpt")!, etat: .aInstaller, maison: h), [
            .verifierNode(min: 16),
            .lancer(executable: "npm", arguments: ["install", "-g", "--prefix", "/Users/moi/.pilote-mac/outils", "--no-fund", "--no-audit", "@openai/codex"],
                    variables: [:], message: "Installation de ChatGPT (Codex)…"),
            .verifierInstalle("codex"), .connexionNavigateur(executable: "codex", arguments: ["login"]), .brancher])
        let copilot = PlanIA.etapes(CatalogueIA.par(cle: "copilot")!, etat: .aInstaller, maison: h)
        XCTAssertEqual(copilot.first, .lancer(executable: "/bin/bash", arguments: ["-c", "curl -fsSL 'https://gh.io/copilot-install' | bash"],
                                              variables: ["PREFIX": "/Users/moi/.pilote-mac/outils"], message: "Installation de GitHub Copilot (Copilot CLI) (installeur officiel)…"))
        XCTAssertEqual(PlanIA.etapes(CatalogueIA.par(cle: "mistral")!, etat: .aConnecter, maison: h),
                       [.connexionTerminal(executable: "vibe", arguments: ["--setup"],
                                           conseil: "Choisis la connexion par le navigateur avec ton compte Mistral (Le Chat)."), .brancher])
        XCTAssertEqual(PlanIA.etapes(CatalogueIA.par(cle: "ollama")!, etat: .aInstaller, maison: h, memoireGo: 8),
                       [.telechargerApp(url: "https://ollama.com/download/Ollama-darwin.zip", app: "Ollama.app"), .ouvrirApp("Ollama.app"),
                        .modeleLocal("qwen2.5:3b"), .brancher])
        XCTAssertEqual(PlanIA.etapes(CatalogueIA.par(cle: "perplexity")!, etat: .viaSite, maison: h), [.ouvrirPage("https://www.perplexity.ai")])
        XCTAssertEqual(PlanIA.etapes(CatalogueIA.par(cle: "chatgpt")!, etat: .prete, maison: h), [])
        XCTAssertEqual(PlanIA.etapes(CatalogueIA.par(cle: "lmstudio")!, etat: .incompatible("x"), maison: h), [])
        // aucune étape n'utilise sudo ni ne demande de clé d'API
        for ia in CatalogueIA.toutes {
            for etape in PlanIA.etapes(ia, etat: .aInstaller, maison: h) {
                if case .lancer(_, let a, _, _) = etape { XCTAssertFalse(a.joined(separator: " ").contains("sudo"), ia.cle) }
            }
        }
    }

    func testScriptDeConnexion() {
        let s = PlanIA.scriptConnexion(nom: "Mistral (Vibe)", executable: "/u/.local/bin/vibe", arguments: ["--setup"],
                                       variables: ["VIBE_HOME": "/u/.pilote-mac/cerveaux/vibe/vibe-home"], conseil: "Connecte-toi.",
                                       marqueur: "/u/.pilote-mac/cerveaux/vibe/.orso-connecte", chemin: "/u/.local/bin:/usr/local/bin")
        XCTAssertTrue(s.hasPrefix("#!/bin/bash\n"))
        XCTAssertTrue(s.contains("export VIBE_HOME='/u/.pilote-mac/cerveaux/vibe/vibe-home'"))
        XCTAssertTrue(s.contains("'/u/.local/bin/vibe' '--setup' && touch '/u/.pilote-mac/cerveaux/vibe/.orso-connecte'"))
        XCTAssertTrue(s.contains("'Orso : connexion à Mistral (Vibe). Connecte-toi.'"))
        let q = PlanIA.scriptConnexion(nom: "l'IA", executable: "/x", arguments: [], variables: [:], conseil: "", marqueur: "/m", chemin: "/b")
        XCTAssertTrue(q.contains("'Orso : connexion à l'\\''IA. '"))
    }

    // MARK: PATH élargi

    func testCheminsDesOutilsInstallesParOrso() {
        executable(".pilote-mac/outils/bin", "qwen")
        executable(".grok/bin", "grok")
        executable(".local/bin", "agy")
        XCTAssertEqual(trouverExecutable("qwen", environnement: env), maison.path + "/.pilote-mac/outils/bin/qwen")
        XCTAssertEqual(trouverExecutable("grok", environnement: env), maison.path + "/.grok/bin/grok")
        XCTAssertEqual(trouverExecutable("agy", environnement: env), maison.path + "/.local/bin/agy")
        // le Claude Code de Cowork n'est pas celui de l'utilisateur
        let cowork = trouverExecutable("claude", environnement: ["HOME": maison.path, "PATH": "/opt/cowork/claude-bin:/usr/bin"],
                                       existe: { $0 == "/opt/cowork/claude-bin/claude" })
        XCTAssertNil(cowork)
        let p = environnementPropre(["HOME": "/Users/moi", "PATH": "/opt/cowork/claude-bin:/usr/bin"], retirer: [])["PATH"] ?? ""
        XCTAssertFalse(p.contains("/opt/cowork"))
        for d in ["/Users/moi/.pilote-mac/outils/bin", "/Users/moi/.local/bin", "/usr/local/bin", "/Users/moi/.npm-global/bin", "/opt/homebrew/bin"] {
            XCTAssertTrue(p.split(separator: ":").contains(Substring(d)), d)
        }
        XCTAssertTrue(DetectionCapacites.AGENTS.contains("vibe") && DetectionCapacites.AGENTS.contains("copilot"))
    }

    // MARK: agents « texte »

    func testRecettesDesAgents() {
        let c = configAgent(LanceurScripte { _ in ([], 0) })
        let vibe = RecetteAgent.vibe.arguments(c, false)
        XCTAssertEqual(vibe.last, "-p")
        XCTAssertTrue(vibe.contains("mac_*") && vibe.contains("--auto-approve"))
        XCTAssertFalse(RecetteAgent.configVibe(c).contains(JETON))           // seul le nom de la variable est écrit
        XCTAssertTrue(RecetteAgent.configVibe(c).contains(#"api_key_env = "ORSO_MCP_JETON""#))
        XCTAssertEqual(RecetteAgent.vibe.variables(c)["ORSO_MCP_JETON"], JETON)
        let qwen = RecetteAgent.qwen.arguments(c, true)
        XCTAssertTrue(qwen.contains("--continue") && qwen.contains("run_shell_command,write_file,edit,read_file,web_fetch,notebook_edit,grep_search,glob,list_directory"))
        let j = try? JSON.lire(RecetteAgent.contenuQwen(c))
        XCTAssertEqual(j?["mcpServers"]?["mac"]?["httpUrl"]?.chaine, "http://127.0.0.1:8765/mcp")
        let cop = RecetteAgent.copilot.arguments(c, false)
        XCTAssertTrue(cop.contains("--allow-tool=mac") && cop.contains("--deny-tool=shell") && cop.contains("--disable-builtin-mcps"))
        XCTAssertTrue(cop.contains { $0.hasPrefix("@") && $0.hasSuffix("copilot-mcp.json") })
        XCTAssertEqual(try? JSON.lire(RecetteAgent.contenuCopilot(c))["mcpServers"]?["mac"]?["type"]?.chaine, "http")
        XCTAssertFalse(RecetteAgent.grok.outilsOrso)
        XCTAssertEqual(FamilleCerveau.de("vibe"), .mistral)
        XCTAssertEqual(FamilleCerveau.de("grok-cli"), .grok)
        XCTAssertEqual(FamilleCerveau.de("copilot"), .copilot)
    }

    func testAgentTexteRepondEtGardeLaDemandeHorsArguments() async throws {
        let lanceur = LanceurScripte { _ in (["Bonjour,", "je suis là."], 0) }
        let c = configAgent(lanceur)
        let vibe = CerveauAgentTexte(recette: .vibe, config: c)
        let etat = await vibe.etat()
        if case .nonConnecte = etat {} else { XCTFail("sans connexion faite : à connecter (\(etat))") }
        try FileManager.default.createDirectory(at: c.dossier, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: RecetteAgent.marqueur(c).path, contents: Data())
        let pret = await vibe.disponible()
        XCTAssertTrue(pret)
        let r = try await vibe.tour([.texte("quelle heure est-il ?")], outils: OutilsVides(), surTexte: { _ in })
        XCTAssertEqual(r, "Bonjour,\nje suis là.")
        let cmd = lanceur.toutes.last!
        XCTAssertFalse(cmd.arguments.joined().contains("quelle heure"))
        XCTAssertEqual(cmd.environnement["VIBE_HOME"], c.dossier.appendingPathComponent("vibe-home").path)
        XCTAssertNil(cmd.environnement["OPENAI_API_KEY"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: c.dossier.appendingPathComponent("vibe-home/config.d/orso.toml").path))
        // Grok : la seule forme documentée passe la demande après -p
        let g = CerveauAgentTexte(recette: .grok, config: c)
        _ = try await g.tour([.texte("salut")], outils: OutilsVides(), surTexte: { _ in })
        let a = lanceur.toutes.last!.arguments
        XCTAssertEqual(Array(a.suffix(2)).first, "-p")
        XCTAssertTrue(a.last!.hasSuffix("salut"))
        // échec de connexion reconnu
        let refus = CerveauAgentTexte(recette: .copilot, config: configAgent(LanceurScripte { _ in (["Error: not logged in"], 1) }))
        do { _ = try await refus.tour([.texte("x")], outils: OutilsVides(), surTexte: { _ in }); XCTFail() }
        catch let e as ErreurCerveau { XCTAssertEqual(e.sorte, .nonConnecte) }
    }

    // MARK: gestionnaire : installation, connexion, échec

    func testChoisirChatGPTAbsentLInstalleLeConnecteEtLeBranche() async throws {
        executable(".pilote-mac/outils/bin", "node")
        executable(".pilote-mac/outils/bin", "npm")
        let h = maison.path
        let lanceur = LanceurScripte { c in
            if c.arguments == ["--version"] { return (["v20.11.1"], 0) }
            if c.arguments.first == "install" {
                // comme le vrai npm : avec -g, le programme va dans <prefix>/bin ; sans -g, dans <prefix>/node_modules/.bin
                guard let i = c.arguments.firstIndex(of: "--prefix"), i + 1 < c.arguments.count else { return (["pas de --prefix"], 1) }
                let prefixe = c.arguments[i + 1]
                let dossier = c.arguments.contains("-g") ? prefixe + "/bin" : prefixe + "/node_modules/.bin"
                try? FileManager.default.createDirectory(atPath: dossier, withIntermediateDirectories: true)
                FileManager.default.createFile(atPath: dossier + "/codex", contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
                return (["added 1 package"], 0)
            }
            if c.arguments == ["login", "status"] { return (["Logged in using ChatGPT"], 0) }
            return ([], 0)
        }
        let routeur = RouteurCerveaux([EntreeRouteur(FauxCerveau("ollama:qwen", distant: nil), cout: .gratuit)],
                                      politique: FaussePolitique(decisions: ["openai": .autoriser]))
        let messages = Messages()
        let g = GestionnaireIA(contexte: contexte(lanceur), routeur: routeur, sondes: SondesIAFausses(), lanceur: lanceur, environnement: env,
                               puceApple: false, memoireGo: 8, progression: { messages.ajouter($0) }, delaiConnexion: 2, pas: 0.05)
        let phrase = await g.choisir(CatalogueIA.par(cle: "chatgpt")!)
        XCTAssertTrue(phrase.hasPrefix("D'accord, j'installe ChatGPT (Codex)"), phrase)
        await g.attendre()
        let npm = lanceur.toutes.first { $0.arguments.first == "install" }
        XCTAssertEqual(npm?.arguments, ["install", "-g", "--prefix", h + "/.pilote-mac/outils", "--no-fund", "--no-audit", "@openai/codex"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: h + "/.pilote-mac/outils/bin/codex"))      // là où Orso le cherche
        XCTAssertFalse(lanceur.toutes.contains { $0.executable.contains("sudo") || $0.arguments.contains("sudo") })
        let ids = await routeur.liste().map(\.id)
        XCTAssertTrue(ids.contains("codex"))
        let choisi = await routeur.choisi
        XCTAssertEqual(choisi, "codex")
        XCTAssertTrue(messages.tous.contains { $0.hasPrefix("ChatGPT (Codex) est prêt.") }, "\(messages.tous)")
    }

    func testEchecDitPourquoiEtResteSurLaPrecedente() async {
        executable(".pilote-mac/outils/bin", "node")
        let lanceur = LanceurScripte { c in c.arguments == ["--version"] ? (["v18.19.0"], 0) : ([], 0) }
        let routeur = RouteurCerveaux([EntreeRouteur(FauxCerveau("ollama:qwen", distant: nil), cout: .gratuit)], choisi: "ollama:qwen")
        let messages = Messages()
        let g = GestionnaireIA(contexte: contexte(lanceur), routeur: routeur, sondes: SondesIAFausses(), lanceur: lanceur, environnement: env,
                               puceApple: false, memoireGo: 8, progression: { messages.ajouter($0) }, delaiConnexion: 1, pas: 0.05)
        _ = await g.choisir(CatalogueIA.par(cle: "qwen")!)
        await g.attendre()
        XCTAssertEqual(messages.tous.last, "Qwen (Qwen Code) demande Node.js 22 ou plus, et ce Mac a la version 18 (nodejs.org). Je reste sur ollama:qwen.")
        let choisi = await routeur.choisi
        XCTAssertEqual(choisi, "ollama:qwen")
        XCTAssertFalse(lanceur.toutes.contains { $0.arguments.first == "install" })
    }

    func testConnexionDansTerminalPuisBranchement() async throws {
        executable(".local/bin", "vibe")
        let lanceur = LanceurScripte { _ in ([], 0) }
        let sondes = SondesIAFausses()
        // l'utilisateur termine l'assistant officiel : le script pose le marqueur
        sondes.surTerminal = { script in
            let s = (try? String(contentsOf: script, encoding: .utf8)) ?? ""
            if let r = s.range(of: "&& touch '") {
                let reste = s[r.upperBound...]
                let chemin = String(reste[..<reste.firstIndex(of: "'")!])
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { FileManager.default.createFile(atPath: chemin, contents: Data()) }
            }
        }
        let routeur = RouteurCerveaux([], politique: FaussePolitique(decisions: ["mistral": .autoriser]))
        let messages = Messages()
        let g = GestionnaireIA(contexte: contexte(lanceur), routeur: routeur, sondes: sondes, lanceur: lanceur, environnement: env,
                               puceApple: false, memoireGo: 8, progression: { messages.ajouter($0) }, delaiConnexion: 5, pas: 0.05)
        await routeur.reglerInstallateur { f in await g.pourFamille(f) }
        let phrase = await routeur.commandeCerveau("utilise Mistral")
        XCTAssertEqual(phrase, "J'ouvre la connexion officielle de Mistral (Vibe) : connecte-toi avec ton compte, je m'occupe du reste.")
        await g.attendre()
        XCTAssertEqual(sondes.terminaux.count, 1)
        let script = try String(contentsOf: sondes.terminaux[0], encoding: .utf8)
        XCTAssertTrue(script.contains("'--setup'") && script.contains("export VIBE_HOME="))
        let attr = try FileManager.default.attributesOfItem(atPath: sondes.terminaux[0].path)
        XCTAssertEqual((attr[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        let choisi = await routeur.choisi
        XCTAssertEqual(choisi, "vibe")
        XCTAssertTrue(messages.tous.contains { $0.hasPrefix("Mistral (Vibe) est prêt.") }, "\(messages.tous)")
    }

    func testSansForfaitOfficielOuvreLeSiteSansChangerDIA() async {
        let sondes = SondesIAFausses()
        let routeur = RouteurCerveaux([EntreeRouteur(FauxCerveau("ollama:qwen", distant: nil), cout: .gratuit)])
        let g = GestionnaireIA(contexte: contexte(LanceurScripte { _ in ([], 0) }), routeur: routeur, sondes: sondes, environnement: env,
                               puceApple: false, memoireGo: 8, progression: { _ in })
        await routeur.reglerInstallateur { f in await g.pourFamille(f) }
        let p = await routeur.commandeCerveau("utilise Perplexity")
        XCTAssertTrue(p?.contains("j'ouvre son site") ?? false, p ?? "")
        XCTAssertEqual(sondes.pages, ["https://www.perplexity.ai"])
        let choisi = await routeur.choisi
        XCTAssertNil(choisi)
        // famille hors catalogue : ancien conseil
        let groq = await routeur.commandeCerveau("utilise Groq")
        XCTAssertTrue(groq?.hasPrefix("Je n'ai pas Groq") ?? false, groq ?? "")
    }

    func testMenuMontreToutesLesIAAvecLeurEtat() async {
        let routeur = RouteurCerveaux([EntreeRouteur(FauxCerveau("ollama:qwen", distant: nil), cout: .gratuit),
                                       EntreeRouteur(FauxCerveau("autre-ia", distant: nil), cout: .gratuit)])
        let g = GestionnaireIA(contexte: contexte(LanceurScripte { _ in ([], 0) }), routeur: routeur, sondes: SondesIAFausses(), environnement: env,
                               puceApple: false, memoireGo: 8, progression: { _ in })
        let choix = ChoixParRouteur(routeur: routeur, dossier: maison, gestionnaire: g)
        let liste = await choix.cerveaux()
        let titres = Dictionary(uniqueKeysWithValues: liste.map { ($0.identifiant, $0) })
        XCTAssertEqual(titres["ia:chatgpt"]?.titre, "ChatGPT (Codex) — à installer")
        XCTAssertEqual(titres["ia:chatgpt"]?.cliquable, true)
        XCTAssertEqual(titres["ia:perplexity"]?.titre, "Perplexity — via le site")
        XCTAssertEqual(titres["ia:lmstudio"]?.cliquable, false)                 // Mac Intel
        XCTAssertEqual(titres["ollama:qwen"]?.titre, "ollama:qwen")             // prête : nom seul
        XCTAssertNotNil(titres["autre-ia"])                                      // hors catalogue : gardé
        XCTAssertEqual(liste.filter { $0.identifiant.hasPrefix("ia:") }.count, CatalogueIA.toutes.count - 1)
    }
}
