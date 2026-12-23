import Foundation

// Agents officiels de Google.
//
// ATTENTION (blog Google Developers, 19/05/2026) : depuis le 18/06/2026, Gemini CLI ne sert plus les
// abonnés Google AI Pro / Ultra ni Gemini Code Assist gratuit ; il reste accessible avec une licence
// Gemini Code Assist Standard/Enterprise ou une clé d'API Gemini payante. Le remplaçant pour les comptes
// grand public est Antigravity CLI (`agy`). Les deux sont fournis ici ; le routeur prend celui qui marche.

private let OUTILS_INTEGRES_GEMINI = ["run_shell_command", "write_file", "replace", "read_file", "read_many_files", "glob",
                                      "search_file_content", "grep", "list_directory", "web_fetch", "google_web_search",
                                      "save_memory", "write_todos"]

private let MESSAGE_GEMINI_FIN = "Gemini CLI ne sert plus les comptes Google AI Pro/Ultra ni l'offre gratuite depuis le 18/06/2026 : utilise Antigravity CLI (agy)."

/// Gemini CLI en mode non interactif (entrée non-TTY, `--output-format stream-json`). Une tâche = un
/// processus ; la conversation continue avec `--resume latest` dans le dossier de travail privé d'Orso.
/// Réglages passés par un fichier de réglages « système » propre à Orso (variable
/// GEMINI_CLI_SYSTEM_SETTINGS_PATH) : serveur MCP d'Orso (httpUrl + en-tête), `trust` sur ce seul
/// serveur, outils intégrés exclus. Destinataire réel : Google.
public actor CerveauGeminiCLI: Cerveau {
    public nonisolated let identifiant = "gemini-cli"
    public nonisolated let nomAffiche = "Gemini CLI (Google)"
    public nonisolated let fournisseurDistant: String? = "google"
    public nonisolated let prend_images = false

    let config: ConfigAgent
    private var proc: ProcessusVivant?
    private var conversation = false
    private var interrompu = false
    private var precisions: [String] = []
    private var dernierEchange = Date.distantPast

    public init(config: ConfigAgent) { self.config = config }

    /// Pas de commande officielle d'état de connexion : on regarde seulement si des identifiants mis en cache
    /// par Gemini CLI existent (sans jamais les lire), sinon on le dit.
    public func etat() async -> EtatAgent {
        guard config.trouver("gemini") != nil else {
            return .absent("Gemini CLI n'est pas installé. " + MESSAGE_GEMINI_FIN)
        }
        let maison = config.environnement["HOME"] ?? NSHomeDirectory()
        let caches = ["\(maison)/.gemini/oauth_creds.json", "\(maison)/.gemini/settings.json"]
        guard caches.contains(where: { FileManager.default.fileExists(atPath: $0) }) else {
            return .nonConnecte("Gemini CLI n'est pas connecté : tape « gemini » dans Terminal et connecte-toi. " + MESSAGE_GEMINI_FIN)
        }
        return .inconnu("Gemini CLI est installé ; sa connexion sera vérifiée à la première tâche. " + MESSAGE_GEMINI_FIN)
    }
    public func disponible() async -> Bool { await etat().utilisable }

    func fichierReglages() -> URL { config.dossier.appendingPathComponent("gemini-reglages.json") }

    public func contenuReglages() -> String {
        JSON.objet([
            "mcpServers": .objet([config.nomServeurMCP: .objet([
                "httpUrl": .texte(config.mcpURL),
                "headers": .objet(["Authorization": .texte("Bearer " + config.mcpJeton)]),
                "trust": true, "timeout": 7_200_000])]),
            "mcp": ["allowed": .tableau([.texte(config.nomServeurMCP)])],
            "tools": ["exclude": .tableau(OUTILS_INTEGRES_GEMINI.map { .texte($0) })],
            "telemetry": ["enabled": false],
            "privacy": ["usageStatisticsEnabled": false],
        ]).texteJSON
    }

    public func environnement() -> [String: String] {
        var env = environnementPropre(config.environnement, retirer: ["GEMINI_"])
        env["GEMINI_CLI_SYSTEM_SETTINGS_PATH"] = fichierReglages().path
        return env
    }

    public func arguments(reprise: Bool) -> [String] {
        var c = ["--output-format", "stream-json", "--approval-mode", "default",
                 "--allowed-mcp-server-names", config.nomServeurMCP]
        if let m = config.modele { c += ["-m", m] }
        if reprise { c += ["--resume", "latest"] }
        return c
    }

    public func tour(_ message: [Bloc], outils: Outils, surTexte: @escaping @Sendable (String) -> Void) async throws -> String {
        if proc != nil { throw ErreurCerveau(.configuration, "Une tâche est déjà en cours avec Gemini CLI.") }
        if Date().timeIntervalSince(dernierEchange) > config.inactivite { conversation = false }
        guard let exe = config.trouver("gemini") else { throw ErreurCerveau(.absent, "Gemini CLI n'est pas installé sur ce Mac.") }
        try config.preparerTravail()
        try ecrirePrive(contenuReglages(), vers: fichierReglages())
        interrompu = false
        precisions = []
        var texte = message.compactMap { if case .texte(let t) = $0 { return t }; return nil }.joined(separator: "\n\n")
        if !conversation, !config.consignes.isEmpty { texte = "[Consignes d'Orso]\n" + config.consignes + "\n\n[Demande]\n" + texte }
        var reponse = ""
        while true {
            reponse = try await unTour(exe, texte, surTexte)
            dernierEchange = Date()
            if interrompu { interrompu = false; return "" }
            guard !precisions.isEmpty else { break }
            texte = precisions.map { "[Correction de l'utilisateur] " + $0 }.joined(separator: "\n")
            precisions = []
        }
        return reponse
    }

    private func unTour(_ exe: String, _ texte: String, _ surTexte: @escaping @Sendable (String) -> Void) async throws -> String {
        let p = try config.lanceur.lancer(CommandeLancee(executable: exe, arguments: arguments(reprise: conversation),
                                                         environnement: environnement(), dossier: config.travail.path))
        proc = p
        defer { proc = nil }
        try p.ecrire(texte)
        p.fermerEntree()
        var courant = "", dernier = "", echec: String?
        for await ligne in p.lignes {
            guard let e = try? JSON.lire(ligne) else { continue }
            switch e["type"]?.chaine {
            case "init": conversation = true
            case "message" where e["role"]?.chaine == "assistant":
                let c = e["content"]?.chaine ?? ""
                if e["delta"]?.booleen == true { courant += c } else { courant = c }
            case "tool_use":
                let t = courant.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { surTexte(t); dernier = t }
                courant = ""
            case "error":
                if e["severity"]?.chaine == "error" { echec = e["message"]?.chaine }
            case "result":
                if e["status"]?.chaine == "error" || e["error"] != nil {
                    echec = e["error"]?["message"]?.chaine ?? e["error"]?.chaine ?? echec ?? "échec"
                }
            default: break
            }
        }
        let code = await p.attendre()
        let t = courant.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { dernier = t }
        if interrompu || !precisions.isEmpty { return dernier }
        if let d = echec ?? (code != 0 ? String(p.erreurs.suffix(400)) : nil) {
            if estErreurConnexion(d) { throw ErreurCerveau(.nonConnecte, "Gemini CLI refuse la connexion. " + MESSAGE_GEMINI_FIN) }
            throw ErreurCerveau(.fournisseur, "Gemini CLI (code \(code)) : " + d, secrets: [config.mcpJeton])
        }
        return dernier
    }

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
        conversation = false
        try? FileManager.default.removeItem(at: fichierReglages())
    }
}

/// Antigravity CLI (`agy`), remplaçant officiel de Gemini CLI pour les comptes Google grand public.
/// Mode sans interface documenté : `--input-format stream-json --output-format stream-json`, un processus
/// vivant par conversation (messages `{"event":"user",…}` sur l'entrée standard), identifiants mis en cache
/// par une session `agy` interactive faite une fois par l'utilisateur.
/// Serveur MCP d'Orso : fichier d'espace de travail `<travail>/.agents/mcp_config.json` (serverUrl + en-tête).
/// Mode d'autorisation `default` : ce que l'agent ne peut pas faire approuver est refusé. Pour que les outils
/// d'Orso passent, l'utilisateur ajoute la règle `mcp(mac/*)` à `permissions.allow` (Orso ne modifie pas
/// ses réglages globaux de lui-même). Destinataire réel : Google.
public actor CerveauAntigravity: Cerveau {
    public nonisolated let identifiant = "antigravity"
    public nonisolated let nomAffiche = "Antigravity CLI (Google)"
    public nonisolated let fournisseurDistant: String? = "google"
    public nonisolated let prend_images = false     // l'entrée stream-json n'accepte que du texte

    let config: ConfigAgent
    private var proc: ProcessusVivant?
    private var lecteur: Task<Void, Never>?
    private var fin: CheckedContinuation<JSON, Error>?
    private var surTexte: (@Sendable (String) -> Void)?
    private var conversationId: String?
    private var courant = ""
    private var interrompu = false
    private var grace = GraceResultat()
    private var dernierEchange = Date.distantPast

    public init(config: ConfigAgent) { self.config = config }

    public nonisolated var regleAutorisation: String { "mcp(\(config.nomServeurMCP)/*)" }

    private var etatCache: (Date, EtatAgent)?

    /// Commande officielle `agy login --status` : code 0 si connecté, 1 sinon (antigravity.google/docs/cli/install).
    public func etat() async -> EtatAgent {
        if let (d, e) = etatCache, Date().timeIntervalSince(d) < 60 { return e }
        guard let exe = config.trouver("agy") else {
            return .absent("Antigravity CLI n'est pas installé (antigravity.google). Après l'installation, lance « agy » une fois pour te connecter.")
        }
        let r = await config.lanceur.executer(CommandeLancee(executable: exe, arguments: ["login", "--status"],
                                                             environnement: environnement(), dossier: nil))
        let e: EtatAgent
        switch r.code {
        case 0: e = .pret
        case 1: e = .nonConnecte("Antigravity CLI n'est pas connecté : connecte-toi avec ton compte Google (« agy login »).")
        default: e = .inconnu("Antigravity CLI est installé ; sa connexion sera vérifiée à la première tâche.")
        }
        etatCache = (Date(), e)
        return e
    }
    public func disponible() async -> Bool { await etat().utilisable }

    func fichierMCP() -> URL { config.travail.appendingPathComponent(".agents/mcp_config.json") }

    public func contenuMCP() -> String {
        JSON.objet(["mcpServers": .objet([config.nomServeurMCP: .objet([
            "serverUrl": .texte(config.mcpURL),
            "headers": .objet(["Authorization": .texte("Bearer " + config.mcpJeton)]),
            "disabled": false, "timeoutSeconds": 7200])])]).texteJSON
    }

    public func arguments() -> [String] {
        var c = ["--input-format", "stream-json", "--output-format", "stream-json", "--mode", "default"]
        if let m = config.modele { c += ["--model", m] }
        if let id = conversationId { c += ["--conversation", id] }
        return c
    }

    public func environnement() -> [String: String] { environnementPropre(config.environnement, retirer: ["GEMINI_"]) }

    public nonisolated func ligneUtilisateur(_ texte: String) -> String {
        JSON.objet(["event": "user", "message": ["content": .texte(texte)]]).texteJSON
    }

    private func demarrer() throws {
        if let p = proc, p.enVie { return }
        guard let exe = config.trouver("agy") else { throw ErreurCerveau(.absent, "Antigravity CLI n'est pas installé sur ce Mac.") }
        try config.preparerTravail()
        try ecrirePrive(contenuMCP(), vers: fichierMCP())
        let p = try config.lanceur.lancer(CommandeLancee(executable: exe, arguments: arguments(),
                                                         environnement: environnement(), dossier: config.travail.path))
        proc = p
        lecteur = Task { [weak self] in
            for await l in p.lignes { await self?.recu(l, de: p) }
            await self?.finFlux(p)
        }
    }

    private func recu(_ ligne: String, de p: ProcessusVivant) {
        guard p === proc, let e = try? JSON.lire(ligne) else { return }
        if let id = e["conversation_id"]?.chaine { conversationId = id }
        switch e["type"]?.chaine ?? e["event"]?.chaine {
        case "step_update":
            if grace.provisoire != nil { grace.provisoire = nil; grace.precisionsEnAttente = 0 }
            guard e["step_type"]?.chaine == "agent_response" else {
                let t = courant.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty, e["step_type"]?.chaine == "tool" { surTexte?(t); courant = "" }
                return
            }
            courant += e["text_delta"]?.chaine ?? ""
        case "result":
            courant = ""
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
        default: break
        }
    }

    private func expirerGrace(_ g: Int) {
        guard g == grace.generation, let e = grace.provisoire else { return }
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
        if interrompu { terminer(.success(["status": "INTERRUPTED"])); return }
        let detail = masquerSecrets(String(p.erreurs.suffix(400)), secrets: [config.mcpJeton])
        terminer(.failure(estErreurConnexion(detail)
            ? ErreurCerveau(.nonConnecte, "Antigravity CLI n'est pas connecté : lance « agy » une fois dans Terminal pour te connecter.")
            : ErreurCerveau(.indisponible, "Antigravity CLI s'est arrêté. " + detail)))
    }

    public func tour(_ message: [Bloc], outils: Outils, surTexte: @escaping @Sendable (String) -> Void) async throws -> String {
        if fin != nil { throw ErreurCerveau(.configuration, "Une tâche est déjà en cours avec Antigravity CLI.") }
        if Date().timeIntervalSince(dernierEchange) > config.inactivite { await fermer() }
        interrompu = false
        self.surTexte = surTexte
        var texte = message.compactMap { if case .texte(let t) = $0 { return t }; return nil }.joined(separator: "\n\n")
        if conversationId == nil, !config.consignes.isEmpty { texte = "[Consignes d'Orso]\n" + config.consignes + "\n\n[Demande]\n" + texte }
        try demarrer()
        let ligne = ligneUtilisateur(texte)
        let r = try await withCheckedThrowingContinuation { (c: CheckedContinuation<JSON, Error>) in
            fin = c
            do { try proc?.ecrire(ligne) } catch { terminer(.failure(error)) }
        }
        dernierEchange = Date()
        self.surTexte = nil
        if interrompu { interrompu = false; return "" }
        let statut = r["status"]?.chaine ?? "SUCCESS"
        if statut != "SUCCESS" {
            let d = r["error"]?["message"]?.chaine ?? r["error"]?.chaine ?? statut
            if estErreurConnexion(d) { throw ErreurCerveau(.nonConnecte, "Antigravity CLI n'est pas connecté : lance « agy » une fois pour te connecter.") }
            throw ErreurCerveau(.fournisseur, "Antigravity CLI : " + d, secrets: [config.mcpJeton])
        }
        return (r["response"]?.chaine ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func preciser(_ texte: String) async {
        guard fin != nil, let p = proc, p.enVie else { return }
        if (try? p.ecrire(ligneUtilisateur("[Correction de l'utilisateur] " + texte))) != nil { grace.precisionsEnAttente += 1 }
    }

    /// Pas de message d'interruption documenté : le processus est coupé (SIGINT) ; la conversation reprend
    /// au tour suivant avec `--conversation <id>`.
    public func interrompre() async {
        guard fin != nil, let p = proc, p.enVie else { return }
        interrompu = true
        p.interrompre()
    }

    public func fermer() async {
        let p = proc
        proc = nil
        lecteur?.cancel()
        p?.terminer()
        conversationId = nil
        terminer(.failure(ErreurCerveau(.interrompu, "Conversation fermée.")))
        try? FileManager.default.removeItem(at: fichierMCP())
    }
}
