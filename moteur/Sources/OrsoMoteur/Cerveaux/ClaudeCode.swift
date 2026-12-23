import Foundation

/// Claude Code officiel (compte de l'utilisateur ou, en option, clé API du trousseau), port de la classe
/// `Cerveau` de app/cerveau.py. Différence voulue : le processus et la conversation restent vivants entre
/// les tâches (une session par conversation, fermée après 10 min sans échange ou par `fermer`).
/// `preciser` écrit un message utilisateur dans le flux stream-json pendant la tâche.
///
/// Destinataire réel : Anthropic (le CLI tourne sur le Mac, l'inférence non).
///
/// Cerveau « rapide » (`rapide: true`, jeux et tâches temps réel, Agent/TempsReel.swift) : un second processus, même
/// compte, même destinataire (Anthropic), `--model haiku --effort low --fallback-model sonnet`. Valeurs vérifiées dans la
/// documentation officielle (code.claude.com/docs/en/cli-reference et model-config, 23/12/2026) : `--model` accepte les
/// alias `sonnet`, `opus`, `haiku`, `fable` (ou un nom complet) ; `--effort` : `low`, `medium`, `high`, `xhigh`, `max`
/// (selon le modèle ; un niveau non pris en charge retombe au plus haut niveau permis en dessous) ; `haiku` = Haiku 5.5
/// sur l'API Anthropic (effort pris en charge), « toujours disponible » ; `--fallback-model` (liste séparée par des
/// virgules) bascule si le modèle est surchargé, indisponible ou non accessible au compte : Sonnet, à l'effort bas.
public actor CerveauClaudeCode: Cerveau, CerveauPrechauffable {
    public nonisolated let identifiant: String
    public nonisolated let nomAffiche: String
    public nonisolated let fournisseurDistant: String? = "anthropic"
    public nonisolated let prend_images = true
    /// Le jumeau rapide (Haiku) du cerveau Claude Code.
    public nonisolated let rapide: Bool

    public static let MAX_TOURS = 150
    public static let MODELE_RAPIDE = "haiku"
    public static let EFFORT_RAPIDE = "low"
    public static let SECOURS_RAPIDE = "sonnet"
    let config: ConfigAgent
    /// Clé API facultative (sinon le compte de l'utilisateur, géré par Claude Code).
    let cleAPI: String?
    let budgetUSD: Double?
    let effort: String
    /// `--fallback-model` : seulement pour le cerveau rapide (Haiku introuvable → Sonnet).
    let modeleSecours: String?

    private var proc: ProcessusVivant?
    private var lecteur: Task<Void, Never>?
    private var fin: CheckedContinuation<JSON, Error>?
    private var surTexte: (@Sendable (String) -> Void)?
    private var interrompu = false
    private var grace = GraceResultat()
    private var dernierEchange = Date.distantPast
    private var mcpEnEchec: String?
    public private(set) var cout: Double = 0
    private var etatCache: (Date, EtatAgent)?

    public init(config: ConfigAgent, cleAPI: String? = nil, budgetUSD: Double? = nil, effort: String = "medium", rapide: Bool = false) {
        self.config = config; self.cleAPI = cleAPI; self.budgetUSD = budgetUSD
        self.rapide = rapide
        self.effort = rapide ? Self.EFFORT_RAPIDE : effort
        modeleSecours = rapide ? Self.SECOURS_RAPIDE : nil
        identifiant = rapide ? "claude-code" + SUFFIXE_RAPIDE : "claude-code"
        nomAffiche = rapide ? "Claude Code rapide (Anthropic)" : "Claude Code (Anthropic)"
    }

    /// Le modèle demandé : celui des réglages, sinon Sonnet (Haiku pour le cerveau rapide).
    nonisolated var modele: String { config.modele ?? (rapide ? Self.MODELE_RAPIDE : "sonnet") }

    // MARK: détection

    /// Installation (`claude` trouvé) puis connexion (`claude auth status --json`, commande officielle).
    public func etat() async -> EtatAgent {
        if let (d, e) = etatCache, Date().timeIntervalSince(d) < 60 { return e }
        let e = await calculerEtat()
        etatCache = (Date(), e)
        return e
    }

    private func calculerEtat() async -> EtatAgent {
        guard let exe = config.trouver("claude") else {
            return .absent("Claude Code n'est pas installé. Installe-le depuis claude.com/claude-code, puis connecte-toi avec « claude ».")
        }
        if cleAPI != nil { return .pret }
        let r = await config.lanceur.executer(CommandeLancee(executable: exe, arguments: ["auth", "status", "--json"],
                                                             environnement: environnement(), dossier: nil))
        if let j = try? JSON.lire(r.sortie), let connecte = j["loggedIn"]?.booleen {
            return connecte ? .pret : .nonConnecte("Claude Code n'est pas connecté : sur le Mac, tape « claude » dans Terminal et connecte-toi.")
        }
        return .inconnu("Claude Code est installé ; sa connexion sera vérifiée à la première tâche.")
    }

    public func disponible() async -> Bool { await etat().utilisable }

    // MARK: commande

    func fichierMCP() -> URL { config.dossier.appendingPathComponent("mcp-claude.json") }

    /// Arguments exacts (testés) : stream-json dans les deux sens, aucun outil intégré, seulement le serveur
    /// MCP d'Orso, aucun réglage utilisateur chargé, pas de session sur disque.
    public func arguments() -> [String] {
        var c = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                 "--replay-user-messages",
                 "--model", modele, "--effort", effort, "--max-turns", String(Self.MAX_TOURS),
                 "--mcp-config", fichierMCP().path, "--strict-mcp-config", "--setting-sources", "",
                 "--tools", "", "--permission-mode", "dontAsk", "--no-session-persistence",
                 "--allowedTools", "mcp__\(config.nomServeurMCP)"]
        if let s = modeleSecours, s != modele { c += ["--fallback-model", s] }
        if !config.consignes.isEmpty { c += ["--append-system-prompt", config.consignes] }
        if cleAPI != nil, let b = budgetUSD { c += ["--max-budget-usd", String(b)] }
        return c
    }

    /// Le fichier MCP (0600) contient le jeton du serveur local : c'est la seule façon documentée de passer
    /// un en-tête à Claude Code. Il est effacé à la fermeture.
    public func contenuMCP() -> String {
        JSON.objet(["mcpServers": .objet([config.nomServeurMCP: .objet([
            "type": "http", "url": .texte(config.mcpURL),
            "headers": .objet(["Authorization": .texte("Bearer " + config.mcpJeton)])])])]).texteJSON
    }

    public func environnement() -> [String: String] {
        var env = environnementPropre(config.environnement, retirer: [])
        env["MCP_TOOL_TIMEOUT"] = "7200000"
        env["MCP_TIMEOUT"] = "30000"
        env["CLAUDE_CODE_DISABLE_AUTO_MEMORY"] = "1"
        env["DISABLE_AUTOUPDATER"] = "1"
        env["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] = "1"
        env["DISABLE_TELEMETRY"] = "1"
        env["DISABLE_ERROR_REPORTING"] = "1"
        env["CLAUDE_CODE_DISABLE_CLAUDE_MDS"] = "1"
        if let k = cleAPI { env["ANTHROPIC_API_KEY"] = k }
        return env
    }

    // MARK: cycle de vie

    private func demarrer() throws {
        if let p = proc, p.enVie { return }
        guard let exe = config.trouver("claude") else { throw ErreurCerveau(.absent, "Claude Code n'est pas installé sur ce Mac.") }
        try config.preparerTravail()
        try ecrirePrive(contenuMCP(), vers: fichierMCP())
        let p = try config.lanceur.lancer(CommandeLancee(executable: exe, arguments: arguments(),
                                                         environnement: environnement(), dossier: config.travail.path))
        proc = p
        mcpEnEchec = nil
        lecteur = Task { [weak self] in
            for await ligne in p.lignes { await self?.recu(ligne, de: p) }
            await self?.finFlux(p)
        }
    }

    private func recu(_ ligne: String, de p: ProcessusVivant) {
        guard p === proc, let e = try? JSON.lire(ligne) else { return }
        let type = e["type"]?.chaine
        if type == "result" {
            if let c = e["total_cost_usd"]?.double { cout = c }
            if grace.precisionsEnAttente > 0 && !interrompu {
                grace.provisoire = e
                grace.generation += 1
                let g = grace.generation
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: GraceResultat.delai)
                    await self?.expirerGrace(g)
                }
                return
            }
            terminer(.success(e))
            return
        }
        if grace.provisoire != nil, type == "assistant" || type == "system" {
            grace.provisoire = nil              // l'agent continue : il traite la précision comme un tour suivant
            grace.precisionsEnAttente = 0
        }
        switch type {
        case "system" where e["subtype"]?.chaine == "init":
            for s in e["mcp_servers"]?.liste ?? [] where s["name"]?.chaine == config.nomServeurMCP {
                if let st = s["status"]?.chaine, st == "failed" || st == "needs-auth" { mcpEnEchec = st }
            }
        case "assistant":
            guard e["error"] == nil else { break }
            for b in e["message"]?["content"]?.liste ?? [] where b["type"]?.chaine == "text" {
                let t = (b["text"]?.chaine ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { surTexte?(t) }
            }
        default: break
        }
    }

    private func expirerGrace(_ g: Int) {
        guard g == grace.generation, let e = grace.provisoire else { return }
        grace = GraceResultat(generation: grace.generation)
        terminer(.success(e))
    }

    private func terminer(_ r: Result<JSON, Error>) {
        let f = fin
        fin = nil
        grace = GraceResultat(generation: grace.generation)
        f?.resume(with: r)
    }

    private func finFlux(_ p: ProcessusVivant) async {
        _ = await p.attendre()
        guard p === proc else { return }
        proc = nil
        let detail = masquerSecrets(String(p.erreurs.trimmingCharacters(in: .whitespacesAndNewlines).suffix(400)),
                                    secrets: [config.mcpJeton] + (cleAPI.map { [$0] } ?? []))
        if estErreurConnexion(detail) {
            terminer(.failure(ErreurCerveau(.nonConnecte, "Claude Code n'est pas connecté : sur le Mac, tape « claude » dans Terminal et connecte-toi.")))
        } else {
            terminer(.failure(ErreurCerveau(.indisponible, "Claude Code s'est arrêté. " + detail)))
        }
    }

    /// Message utilisateur stream-json (texte et images JPEG en base64).
    public nonisolated func ligneUtilisateur(_ message: [Bloc]) -> String {
        let contenu: [JSON] = message.map {
            switch $0 {
            case .texte(let t): return ["type": "text", "text": .texte(t)]
            case .image(let d): return ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": .texte(base64(d))]]
            }
        }
        return JSON.objet(["type": "user", "message": ["role": "user", "content": .tableau(contenu)]]).texteJSON
    }

    /// Préchauffage : démarre le processus stream-json (consignes d'Orso, serveur MCP, outils) avant la demande, pour que
    /// le premier mot de la réponse arrive vite. Aucun message de l'utilisateur n'est écrit : rien de sa demande ne part.
    /// Sans effet si une tâche tourne ou si le processus est déjà vivant.
    public func prechauffer() async {
        guard fin == nil else { return }
        if let p = proc, p.enVie { return }
        do {
            try demarrer()
            dernierEchange = Date()          // la prochaine tâche le garde (inactivité comptée d'ici)
        } catch {}
    }

    /// Le processus tourne (préchauffé ou en conversation).
    public var vivant: Bool { proc?.enVie ?? false }

    // MARK: Cerveau

    public func tour(_ message: [Bloc], outils: Outils, surTexte: @escaping @Sendable (String) -> Void) async throws -> String {
        if fin != nil { throw ErreurCerveau(.configuration, "Une tâche est déjà en cours avec Claude Code.") }
        if proc != nil, Date().timeIntervalSince(dernierEchange) > config.inactivite { await fermer() }
        interrompu = false
        self.surTexte = surTexte
        var r: JSON?
        for essai in 1...2 {
            try demarrer()
            do {
                r = try await withCheckedThrowingContinuation { (c: CheckedContinuation<JSON, Error>) in
                    fin = c
                    do { try proc?.ecrire(ligneUtilisateur(message)) } catch { terminer(.failure(error)) }
                }
                break
            } catch let e as ErreurCerveau where e.sorte == .indisponible && essai == 1 && !interrompu {
                await tuer()        // processus mort entre deux tâches : on relance une fois
            }
        }
        dernierEchange = Date()
        self.surTexte = nil
        guard let r else { throw ErreurCerveau(.indisponible, "Claude Code ne répond pas.") }
        let texte = (r["result"]?.chaine ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if interrompu { interrompu = false; return "" }
        if r["is_error"]?.booleen == true {
            if estErreurConnexion(texte) {
                throw ErreurCerveau(.nonConnecte, "Claude Code n'est pas connecté : sur le Mac, tape « claude » dans Terminal et connecte-toi.")
            }
            let sous = r["subtype"]?.chaine ?? ""
            let defaut = ["error_max_turns": "limite de \(Self.MAX_TOURS) étapes atteinte",
                          "error_max_budget_usd": "budget atteint"][sous] ?? "arrêt inattendu de l'IA"
            throw ErreurCerveau(.fournisseur, texte.isEmpty ? defaut : String(texte.prefix(400)), secrets: [config.mcpJeton])
        }
        if texte.isEmpty, let m = mcpEnEchec {
            throw ErreurCerveau(.configuration, "Claude Code n'a pas pu joindre les outils d'Orso (serveur MCP : \(m)).")
        }
        return texte
    }

    public func preciser(_ texte: String) async {
        guard fin != nil, let p = proc, p.enVie else { return }
        let ligne = ligneUtilisateur([.texte("[Correction de l'utilisateur] " + texte)])
        if (try? p.ecrire(ligne)) != nil { grace.precisionsEnAttente += 1 }
    }

    /// Coupe Claude au milieu de sa réponse ; la conversation reste ouverte.
    public func interrompre() async {
        guard !interrompu, fin != nil, let p = proc, p.enVie else { return }
        interrompu = true
        let req = JSON.objet(["type": "control_request", "request_id": .texte(jetonAleatoire(6)),
                              "request": ["subtype": "interrupt"]]).texteJSON
        try? p.ecrire(req)
    }

    private func tuer() async {
        let p = proc
        proc = nil
        lecteur?.cancel()
        p?.terminer()
        if let p { _ = await p.attendre() }
    }

    public func fermer() async {
        await tuer()
        terminer(.failure(ErreurCerveau(.interrompu, "Conversation fermée.")))
        try? FileManager.default.removeItem(at: fichierMCP())
    }
}
