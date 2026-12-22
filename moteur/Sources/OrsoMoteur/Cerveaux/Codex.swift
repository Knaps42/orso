import Foundation

/// Codex CLI d'OpenAI, en mode non interactif officiel (`codex exec --json`), avec le compte ChatGPT de
/// l'utilisateur (connexion faite par lui avec `codex login`). Une conversation = un fil Codex
/// (`thread_id`), repris à chaque tâche avec `codex exec … resume <id>`.
///
/// Réglages appliqués par `-c` (clés de config.toml documentées) : approbations `never` (Codex ne demande
/// rien : nos outils appliquent eux-mêmes accords et confidentialité), outil terminal désactivé
/// (`features.shell_tool=false`), recherche web désactivée, bac à sable en lecture seule, serveur MCP d'Orso
/// en HTTP avec jeton lu dans une variable d'environnement du seul processus Codex.
///
/// Destinataire réel : OpenAI.
public actor CerveauCodex: Cerveau {
    public nonisolated let identifiant = "codex"
    public nonisolated let nomAffiche = "Codex (OpenAI)"
    public nonisolated let fournisseurDistant: String? = "openai"
    public nonisolated let prend_images = true

    static let VARIABLE_JETON = "ORSO_MCP_JETON"
    let config: ConfigAgent
    /// Ignorer ~/.codex/config.toml (autres serveurs MCP de l'utilisateur, réglages divergents).
    let ignorerConfigUtilisateur: Bool

    private var fil: String?
    private var proc: ProcessusVivant?
    private var interrompu = false
    private var precisions: [String] = []
    private var dernierEchange = Date.distantPast
    private var etatCache: (Date, EtatAgent)?
    public private(set) var jetons = (entree: 0, sortie: 0)

    public init(config: ConfigAgent, ignorerConfigUtilisateur: Bool = true) {
        self.config = config; self.ignorerConfigUtilisateur = ignorerConfigUtilisateur
    }

    // MARK: détection (commande officielle `codex login status` : code 0 si connecté)

    public func etat() async -> EtatAgent {
        if let (d, e) = etatCache, Date().timeIntervalSince(d) < 60 { return e }
        guard let exe = config.trouver("codex") else {
            return .absent("Codex n'est pas installé. Installe-le (npm i -g @openai/codex ou brew install codex), puis « codex login ».")
        }
        let r = await config.lanceur.executer(CommandeLancee(executable: exe, arguments: ["login", "status"],
                                                             environnement: environnement(), dossier: nil))
        let e: EtatAgent = r.code == 0 ? .pret
            : .nonConnecte("Codex n'est pas connecté : tape « codex login » dans Terminal et choisis « Sign in with ChatGPT ».")
        etatCache = (Date(), e)
        return e
    }

    public func disponible() async -> Bool { await etat().utilisable }

    // MARK: commande

    public func environnement() -> [String: String] {
        var env = environnementPropre(config.environnement, retirer: [])
        env[Self.VARIABLE_JETON] = config.mcpJeton
        return env
    }

    /// Arguments exacts (testés). Le texte de la demande passe par l'entrée standard (`-`), jamais en argument.
    public func arguments(fil: String?, images: [String]) -> [String] {
        let s = config.nomServeurMCP
        var c = ["exec", "--json", "--sandbox", "read-only", "--skip-git-repo-check", "-C", config.travail.path]
        if ignorerConfigUtilisateur { c.append("--ignore-user-config") }
        let reglages = [
            "approval_policy=\"never\"",
            "features.shell_tool=false",
            "web_search=\"disabled\"",
            "mcp_servers.\(s).url=\"\(config.mcpURL)\"",
            "mcp_servers.\(s).bearer_token_env_var=\"\(Self.VARIABLE_JETON)\"",
            "mcp_servers.\(s).default_tools_approval_mode=\"approve\"",
            "mcp_servers.\(s).required=true",
            "mcp_servers.\(s).startup_timeout_sec=30",
            "mcp_servers.\(s).tool_timeout_sec=7200",
        ]
        for r in reglages { c += ["-c", r] }
        if let m = config.modele { c += ["-m", m] }
        for i in images { c += ["-i", i] }
        if let f = fil { c += ["resume", f] }
        c.append("-")
        return c
    }

    // MARK: Cerveau

    public func tour(_ message: [Bloc], outils: Outils, surTexte: @escaping @Sendable (String) -> Void) async throws -> String {
        if proc != nil { throw ErreurCerveau(.configuration, "Une tâche est déjà en cours avec Codex.") }
        if fil != nil, Date().timeIntervalSince(dernierEchange) > config.inactivite { fil = nil }
        guard let exe = config.trouver("codex") else { throw ErreurCerveau(.absent, "Codex n'est pas installé sur ce Mac.") }
        try config.preparerTravail()
        interrompu = false
        precisions = []
        var texte = message.compactMap { if case .texte(let t) = $0 { return t }; return nil }.joined(separator: "\n\n")
        if fil == nil, !config.consignes.isEmpty { texte = "[Consignes d'Orso]\n" + config.consignes + "\n\n[Demande]\n" + texte }
        var images: [URL] = []
        defer { images.forEach { try? FileManager.default.removeItem(at: $0) } }
        for case .image(let d) in message {
            let u = config.travail.appendingPathComponent("image-\(jetonAleatoire(6)).jpg")
            FileManager.default.createFile(atPath: u.path, contents: d, attributes: [.posixPermissions: 0o600])
            images.append(u)
        }
        var reponse = ""
        while true {
            let r = try await unTour(exe, texte, images.map(\.path), surTexte)
            reponse = r
            dernierEchange = Date()
            if interrompu { interrompu = false; return "" }
            // précision reçue pendant le tour : il a été coupé, on reprend le fil avec elle
            guard !precisions.isEmpty else { break }
            texte = precisions.map { "[Correction de l'utilisateur] " + $0 }.joined(separator: "\n")
            precisions = []
            images = []
        }
        return reponse
    }

    private func unTour(_ exe: String, _ texte: String, _ images: [String], _ surTexte: @escaping @Sendable (String) -> Void) async throws -> String {
        let p = try config.lanceur.lancer(CommandeLancee(executable: exe, arguments: arguments(fil: fil, images: images),
                                                         environnement: environnement(), dossier: config.travail.path))
        proc = p
        defer { proc = nil }
        try p.ecrire(texte)
        p.fermerEntree()
        var dernier = "", echec: String?
        for await ligne in p.lignes {
            guard let e = try? JSON.lire(ligne) else { continue }
            switch e["type"]?.chaine {
            case "thread.started":
                if let id = e["thread_id"]?.chaine { fil = id }
            case "item.completed":
                if e["item"]?["type"]?.chaine == "agent_message", let t = e["item"]?["text"]?.chaine {
                    let t = t.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty { if !dernier.isEmpty { surTexte(dernier) }; dernier = t }
                }
            case "turn.completed":
                let u = e["usage"]
                jetons.entree += u?["input_tokens"]?.entier ?? 0
                jetons.sortie += u?["output_tokens"]?.entier ?? 0
            case "turn.failed":
                echec = e["error"]?["message"]?.chaine ?? "échec du tour"
            case "error":
                echec = e["message"]?.chaine ?? echec
            default: break
            }
        }
        let code = await p.attendre()
        if interrompu || !precisions.isEmpty { return dernier }
        let detail = echec ?? (code != 0 ? String(p.erreurs.suffix(400)) : nil)
        if let d = detail {
            if estErreurConnexion(d) {
                throw ErreurCerveau(.nonConnecte, "Codex n'est pas connecté : tape « codex login » dans Terminal et choisis « Sign in with ChatGPT ».")
            }
            throw ErreurCerveau(.fournisseur, "Codex : " + d, secrets: [config.mcpJeton])
        }
        return dernier
    }

    /// Codex n'accepte pas de message pendant `codex exec` : la tâche est coupée (SIGINT), puis le fil reprend
    /// aussitôt avec la précision.
    public func preciser(_ texte: String) async {
        guard let p = proc, p.enVie else { return }
        precisions.append(texte)
        p.interrompre()
    }

    public func interrompre() async {
        guard let p = proc, p.enVie else { return }
        interrompu = true
        p.interrompre()
    }

    public func fermer() async {
        proc?.terminer()
        fil = nil
    }
}
