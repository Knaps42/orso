import Foundation

// Agents officiels en ligne de commande, utilisés avec le FORFAIT de l'utilisateur (connexion par son compte,
// jamais de clé d'API par défaut), lancés en mode non interactif documenté, sortie TEXTE (la réponse finale
// sur la sortie standard) : Mistral Vibe (compte Mistral), Qwen Code (compte Qwen), GitHub Copilot CLI
// (compte GitHub), Grok CLI (compte SuperGrok / X Premium+).
// Les outils d'Orso arrivent par le serveur MCP local, déclaré dans un fichier privé d'Orso (jamais dans les
// réglages de l'utilisateur), quand la documentation dit comment ; sinon l'agent répond sans agir (Grok).
//
// Connexion : faite par l'utilisateur lui-même avec l'assistant officiel de l'agent, ouvert par Orso dans
// Terminal (fichier `.orso-connecte` posé quand il se termine sans erreur) ; Orso ne lit ni ne copie jamais
// d'identifiant.

/// Ce qui distingue un agent « texte » d'un autre.
public struct RecetteAgent: Sendable {
    public var identifiant: String
    public var nomAffiche: String
    public var fournisseur: String
    public var executable: String
    /// Arguments (testés) ; `reprise` : continuer la conversation précédente dans le dossier de travail.
    public var arguments: @Sendable (_ config: ConfigAgent, _ reprise: Bool) -> [String]
    /// Si non nil, la demande passe en argument après cette option (seule forme documentée), sinon sur l'entrée standard.
    public var optionDemande: String?
    /// Variables propres à ce processus (jeton MCP, dossiers de réglages d'Orso).
    public var variables: @Sendable (_ config: ConfigAgent) -> [String: String]
    /// Fichiers de réglages privés (0600) écrits avant chaque tâche : (chemin, contenu).
    public var fichiers: @Sendable (_ config: ConfigAgent) -> [(URL, String)]
    /// La reprise de conversation est documentée.
    public var reprise: Bool
    /// Les outils d'Orso sont branchés (sinon : réponses seulement).
    public var outilsOrso: Bool
    /// Arguments de l'assistant officiel de connexion (ouvert dans Terminal).
    public var connexion: [String]
    /// Variables à donner aussi à l'assistant de connexion (même dossier de réglages que les tâches).
    public var variablesConnexion: @Sendable (_ config: ConfigAgent) -> [String: String]
    /// Le compte est-il déjà connecté sans passer par Orso (fichier documenté, jamais lu) ?
    public var dejaConnecte: @Sendable (_ config: ConfigAgent) -> Bool

    public static let VARIABLE_JETON = "ORSO_MCP_JETON"

    /// Marqueur posé par l'assistant de connexion lancé par Orso quand il s'est terminé sans erreur.
    public static func marqueur(_ config: ConfigAgent) -> URL { config.dossier.appendingPathComponent(".orso-connecte") }

    static func maison(_ c: ConfigAgent) -> String { c.environnement["HOME"] ?? NSHomeDirectory() }

    // MARK: Mistral Vibe (docs.mistral.ai/vibe/code/cli)

    /// `vibe --output text --max-turns N --enabled-tools "mac_*" --auto-approve -p` (-p sans texte : demande lue
    /// sur l'entrée standard). VIBE_HOME = dossier privé d'Orso : la connexion (`vibe --setup`, navigateur avec
    /// le compte Mistral) et le serveur MCP (`config.d/orso.toml`, jeton lu dans une variable d'environnement)
    /// y vivent, sans toucher à ~/.vibe. Outils MCP nommés `{serveur}_{outil}` : seuls ceux d'Orso sont activés.
    public static let vibe = RecetteAgent(
        identifiant: "vibe", nomAffiche: "Mistral Vibe (Mistral)", fournisseur: "mistral", executable: "vibe",
        arguments: { c, _ in
            var a = ["--output", "text", "--max-turns", "150", "--enabled-tools", "\(c.nomServeurMCP)_*", "--auto-approve"]
            if let m = c.modele { a += ["--model", m] }
            return a + ["-p"]
        },
        optionDemande: nil,
        variables: { c in ["VIBE_HOME": maisonVibe(c).path, VARIABLE_JETON: c.mcpJeton] },
        fichiers: { c in [(maisonVibe(c).appendingPathComponent("config.d/orso.toml"), configVibe(c))] },
        reprise: false, outilsOrso: true,
        connexion: ["--setup"],
        variablesConnexion: { c in ["VIBE_HOME": maisonVibe(c).path] },
        dejaConnecte: { c in FileManager.default.fileExists(atPath: maisonVibe(c).appendingPathComponent(".env").path) })

    static func maisonVibe(_ c: ConfigAgent) -> URL { c.dossier.appendingPathComponent("vibe-home", isDirectory: true) }

    /// Fragment TOML documenté (page « MCP servers ») ; la valeur du jeton n'est pas écrite, seulement le nom de la variable.
    public static func configVibe(_ c: ConfigAgent) -> String {
        """
        # Écrit par Orso : ses outils, joignables seulement pendant qu'Orso tourne.
        [[mcp_servers]]
        name = "\(c.nomServeurMCP)"
        transport = "http"
        url = "\(c.mcpURL)"
        api_key_env = "\(VARIABLE_JETON)"
        api_key_header = "Authorization"
        api_key_format = "Bearer {token}"

        """
    }

    // MARK: Qwen Code (qwenlm.github.io/qwen-code-docs)

    /// Outils intégrés de Qwen Code retirés (noms canoniques de la documentation des réglages).
    public static let OUTILS_INTEGRES_QWEN = ["run_shell_command", "write_file", "edit", "read_file", "web_fetch", "notebook_edit",
                                              "grep_search", "glob", "list_directory"]

    /// Entrée standard non-TTY = mode sans interface ; `--output-format text`, `--approval-mode yolo` (seuls les
    /// outils d'Orso restent, et ils appliquent eux-mêmes accords et confidentialité). Réglages « système »
    /// d'Orso via QWEN_CODE_SYSTEM_SETTINGS_PATH : serveur MCP (httpUrl + en-tête), `mcp.allowed`, statistiques coupées.
    /// Connexion : « Qwen OAuth » (« Qwen Account with Subscription », forfait Plus ou Pro : l'offre gratuite a été
    /// arrêtée le 15/04/2026), choisie par l'utilisateur dans `qwen` (/auth).
    public static let qwen = RecetteAgent(
        identifiant: "qwen", nomAffiche: "Qwen Code (Qwen)", fournisseur: "qwen", executable: "qwen",
        arguments: { c, reprise in
            var a = ["--output-format", "text", "--approval-mode", "yolo", "--exclude-tools", OUTILS_INTEGRES_QWEN.joined(separator: ",")]
            if let m = c.modele { a += ["-m", m] }
            if reprise { a.append("--continue") }
            return a
        },
        optionDemande: nil,
        variables: { c in ["QWEN_CODE_SYSTEM_SETTINGS_PATH": reglagesQwen(c).path, "QWEN_TELEMETRY_ENABLED": "false",
                           "QWEN_USAGE_STATISTICS_ENABLED": "false"] },
        fichiers: { c in [(reglagesQwen(c), contenuQwen(c))] },
        reprise: true, outilsOrso: true,
        connexion: [],
        variablesConnexion: { _ in [:] },
        dejaConnecte: { _ in false })

    static func reglagesQwen(_ c: ConfigAgent) -> URL { c.dossier.appendingPathComponent("qwen-reglages.json") }

    public static func contenuQwen(_ c: ConfigAgent) -> String {
        JSON.objet([
            "mcpServers": .objet([c.nomServeurMCP: .objet([
                "httpUrl": .texte(c.mcpURL),
                "headers": .objet(["Authorization": .texte("Bearer " + c.mcpJeton)]),
                "trust": true, "timeout": 7_200_000])]),
            "mcp": ["allowed": .tableau([.texte(c.nomServeurMCP)])],
            "telemetry": ["enabled": false],
            "privacy": ["usageStatisticsEnabled": false],
        ]).texteJSON
    }

    // MARK: GitHub Copilot CLI (docs.github.com/copilot/how-tos/copilot-cli)

    /// Demande sur l'entrée standard, `-s` (réponse seule), `--no-ask-user`, `--no-custom-instructions`,
    /// `--disable-builtin-mcps`, serveur MCP d'Orso par `--additional-mcp-config @fichier` et permis
    /// (`--allow-tool=mac`), terminal et écriture refusés (`--deny-tool`). Connexion : `copilot login` (compte GitHub).
    public static let copilot = RecetteAgent(
        identifiant: "copilot", nomAffiche: "GitHub Copilot CLI (GitHub)", fournisseur: "github", executable: "copilot",
        arguments: { c, reprise in
            var a = ["-s", "--no-ask-user", "--no-custom-instructions", "--disable-builtin-mcps",
                     "--additional-mcp-config", "@" + mcpCopilot(c).path, "--allow-tool=\(c.nomServeurMCP)",
                     "--deny-tool=shell", "--deny-tool=write"]
            if let m = c.modele { a.append("--model=\(m)") }
            if reprise { a.append("--continue") }
            return a
        },
        optionDemande: nil,
        variables: { _ in [:] },
        fichiers: { c in [(mcpCopilot(c), contenuCopilot(c))] },
        reprise: true, outilsOrso: true,
        connexion: ["login"],
        variablesConnexion: { _ in [:] },
        dejaConnecte: { _ in false })

    static func mcpCopilot(_ c: ConfigAgent) -> URL { c.dossier.appendingPathComponent("copilot-mcp.json") }

    public static func contenuCopilot(_ c: ConfigAgent) -> String {
        JSON.objet(["mcpServers": .objet([c.nomServeurMCP: .objet([
            "type": "http", "url": .texte(c.mcpURL),
            "headers": .objet(["Authorization": .texte("Bearer " + c.mcpJeton)]),
            "tools": .tableau([.texte("*")])])])]).texteJSON
    }

    // MARK: Grok CLI (docs.grok.com/build/cli)

    /// Mode sans interface documenté : `-p <demande>` (la demande passe en argument : seule forme documentée),
    /// `--output-format plain`, `--no-auto-update`, `--cwd` = dossier de travail vide d'Orso, `--max-turns`.
    /// Connexion : `grok login` (navigateur, compte grok.com ; forfait SuperGrok ou X Premium+), session gardée
    /// dans ~/.grok/auth.json (jamais lu par Orso). La déclaration d'un serveur MCP n'est pas documentée pour
    /// un lancement isolé : Grok répond, mais n'agit pas sur le Mac.
    public static let grok = RecetteAgent(
        identifiant: "grok-cli", nomAffiche: "Grok CLI (xAI)", fournisseur: "grok", executable: "grok",
        arguments: { c, reprise in
            var a = ["--output-format", "plain", "--no-auto-update", "--no-alt-screen", "--cwd", c.travail.path, "--max-turns", "50"]
            if let m = c.modele { a += ["-m", m] }
            if reprise { a.append("--continue") }
            return a
        },
        optionDemande: "-p",
        variables: { _ in [:] },
        fichiers: { _ in [] },
        reprise: true, outilsOrso: false,
        connexion: ["login"],
        variablesConnexion: { _ in [:] },
        dejaConnecte: { c in
            let base = c.environnement["GROK_HOME"] ?? maison(c) + "/.grok"
            return FileManager.default.fileExists(atPath: base + "/auth.json")
        })

    public static let toutes = [vibe, qwen, copilot, grok]
    public static func par(identifiant: String) -> RecetteAgent? { toutes.first { $0.identifiant == identifiant } }
}

/// Un agent « texte » : une tâche = un processus ; la réponse est sa sortie standard.
public actor CerveauAgentTexte: Cerveau {
    public nonisolated let recette: RecetteAgent
    public nonisolated var identifiant: String { recette.identifiant }
    public nonisolated var nomAffiche: String { recette.nomAffiche }
    public nonisolated var fournisseurDistant: String? { recette.fournisseur }
    public nonisolated let prend_images = false

    let config: ConfigAgent
    private var proc: ProcessusVivant?
    private var conversation = false
    private var interrompu = false
    private var precisions: [String] = []
    private var dernierEchange = Date.distantPast

    public init(recette: RecetteAgent, config: ConfigAgent) { self.recette = recette; self.config = config }

    public func etat() async -> EtatAgent {
        guard config.trouver(recette.executable) != nil else {
            return .absent("\(recette.nomAffiche) n'est pas installé.")
        }
        let connecte = FileManager.default.fileExists(atPath: RecetteAgent.marqueur(config).path) || recette.dejaConnecte(config)
        return connecte ? .inconnu("\(recette.nomAffiche) est installé et connecté ; la connexion sera vérifiée à la première tâche.")
            : .nonConnecte("\(recette.nomAffiche) n'est pas connecté : choisis-le dans le menu Cerveau, Orso ouvre sa connexion officielle.")
    }
    public func disponible() async -> Bool { await etat().utilisable }

    public func environnement() -> [String: String] {
        var env = environnementPropre(config.environnement, retirer: [])
        for (k, v) in recette.variables(config) { env[k] = v }
        return env
    }

    /// Arguments exacts d'une tâche (testés).
    public func arguments(reprise: Bool, demande: String = "") -> [String] {
        var a = recette.arguments(config, reprise && recette.reprise)
        if let o = recette.optionDemande { a += [o, demande] }
        return a
    }

    public func tour(_ message: [Bloc], outils: Outils, surTexte: @escaping @Sendable (String) -> Void) async throws -> String {
        if proc != nil { throw ErreurCerveau(.configuration, "Une tâche est déjà en cours avec \(nomAffiche).") }
        if Date().timeIntervalSince(dernierEchange) > config.inactivite { conversation = false }
        guard let exe = config.trouver(recette.executable) else { throw ErreurCerveau(.absent, "\(nomAffiche) n'est pas installé sur ce Mac.") }
        try config.preparerTravail()
        for (u, contenu) in recette.fichiers(config) { try ecrirePrive(contenu, vers: u) }
        interrompu = false
        precisions = []
        let demande = message.compactMap { if case .texte(let t) = $0 { return t }; return nil }.joined(separator: "\n\n")
        /// Sans reprise de conversation, chaque processus repart de zéro : consignes et demande d'origine à chaque fois.
        func avecConsignes(_ t: String) -> String {
            guard !config.consignes.isEmpty else { return t }
            var consignes = config.consignes
            if !recette.outilsOrso { consignes += "\n(Tu n'as pas les outils d'Orso ici : réponds seulement, sans prétendre agir sur le Mac.)" }
            return "[Consignes d'Orso]\n" + consignes + "\n\n[Demande]\n" + t
        }
        var texte = conversation && recette.reprise ? demande : avecConsignes(demande)
        var corrections: [String] = []
        var reponse = ""
        while true {
            reponse = try await unTour(exe, texte)
            dernierEchange = Date()
            conversation = true
            if interrompu { interrompu = false; return "" }
            guard !precisions.isEmpty else { break }
            corrections += precisions
            let c = precisions.map { "[Correction de l'utilisateur] " + $0 }.joined(separator: "\n")
            precisions = []
            // reprise documentée : la conversation continue, la correction suffit ; sinon le nouveau processus
            // ne sait rien de la tâche coupée : consignes + demande d'origine + toutes les corrections
            texte = recette.reprise ? c
                : avecConsignes(demande + "\n\n" + corrections.map { "[Correction de l'utilisateur] " + $0 }.joined(separator: "\n"))
        }
        return reponse
    }

    private func unTour(_ exe: String, _ texte: String) async throws -> String {
        let enArgument = recette.optionDemande != nil
        let p = try config.lanceur.lancer(CommandeLancee(executable: exe, arguments: arguments(reprise: conversation, demande: texte),
                                                         environnement: environnement(), dossier: config.travail.path))
        proc = p
        defer { proc = nil }
        if !enArgument { try p.ecrire(texte) }
        p.fermerEntree()
        var lignes: [String] = []
        for await l in p.lignes { lignes.append(l) }
        let code = await p.attendre()
        let sortie = lignes.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if interrompu || !precisions.isEmpty { return sortie }
        if code != 0 {
            let d = masquerSecrets(String((p.erreurs.isEmpty ? sortie : p.erreurs).suffix(400)), secrets: [config.mcpJeton])
            if estErreurConnexion(d) {
                // la session a expiré ou a été révoquée : le marqueur ne doit plus faire croire à une connexion
                try? FileManager.default.removeItem(at: RecetteAgent.marqueur(config))
                throw ErreurCerveau(.nonConnecte, "\(nomAffiche) n'est pas connecté : choisis-le dans le menu Cerveau pour te connecter.")
            }
            throw ErreurCerveau(.fournisseur, "\(nomAffiche) (code \(code)) : " + d, secrets: [config.mcpJeton])
        }
        return masquerSecrets(sortie, secrets: [config.mcpJeton])
    }

    /// Pas de message pendant la tâche en mode texte : elle est coupée (SIGINT) puis reprise avec la précision.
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
    }
}

extension CerveauAgentTexte: DiagnosticCerveau {
    public func raisonIndisponible() async -> String? { let e = await etat(); return e.utilisable ? nil : e.message }
}
