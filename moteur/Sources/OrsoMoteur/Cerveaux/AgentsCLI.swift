import Foundation

// Réglages et détection communs aux agents officiels en ligne de commande.
// Règles : compte de l'utilisateur géré par l'agent lui-même (jamais d'extraction de jeton, aucun
// contournement OAuth), aucun outil intégré (fichiers, terminal, web) : seulement les outils d'Orso, via le
// serveur MCP local (URL + jeton Bearer fournis par le serveur, propres à la session).

public struct ConfigAgent: Sendable {
    /// URL du serveur MCP local d'Orso (http://127.0.0.1:port/mcp).
    public var mcpURL: String
    /// Jeton Bearer exigé par ce serveur. Jamais en argument de commande (visible par `ps`).
    public var mcpJeton: String
    /// Dossier privé d'Orso pour ce cerveau (fichiers de config 0600, dossier de travail vide).
    public var dossier: URL
    /// Consignes système d'Orso (rédigées par Agent/).
    public var consignes: String
    public var modele: String?
    /// Chemin forcé de l'exécutable (sinon recherche dans PATH et les dossiers habituels).
    public var executable: String?
    public var lanceur: Lanceur
    /// Environnement de départ (celui d'Orso) ; les clés et jetons en sont retirés.
    public var environnement: [String: String]
    /// Nom du serveur MCP vu par l'agent (outils « mcp__mac__… » côté Claude Code).
    public var nomServeurMCP: String
    /// Conversation fermée après ce délai sans échange (10 min).
    public var inactivite: TimeInterval

    public init(mcpURL: String, mcpJeton: String, dossier: URL, consignes: String = "", modele: String? = nil,
                executable: String? = nil, lanceur: Lanceur = LanceurSysteme(),
                environnement: [String: String] = ProcessInfo.processInfo.environment,
                nomServeurMCP: String = "mac", inactivite: TimeInterval = 600) {
        self.mcpURL = mcpURL; self.mcpJeton = mcpJeton; self.dossier = dossier; self.consignes = consignes
        self.modele = modele; self.executable = executable; self.lanceur = lanceur; self.environnement = environnement
        self.nomServeurMCP = nomServeurMCP; self.inactivite = inactivite
    }

    var travail: URL { dossier.appendingPathComponent("travail", isDirectory: true) }

    func trouver(_ nom: String) -> String? {
        if let e = executable { return FileManager.default.isExecutableFile(atPath: e) ? e : nil }
        return trouverExecutable(nom, environnement: environnement)
    }

    func preparerTravail() throws {
        try FileManager.default.createDirectory(at: travail, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }
}

/// État d'un agent officiel, pour l'interface et le routeur.
public enum EtatAgent: Sendable, Equatable {
    case pret
    case absent(String)
    case nonConnecte(String)
    /// Installé, mais la connexion ne peut pas être vérifiée sans lancer une tâche.
    case inconnu(String)
    public var utilisable: Bool { if case .pret = self { return true }; if case .inconnu = self { return true }; return false }
    public var message: String {
        switch self {
        case .pret: return "prêt"
        case .absent(let m), .nonConnecte(let m), .inconnu(let m): return m
        }
    }
}

/// Fin de tâche quand une précision a été écrite pendant le tour : on ne sait pas si l'agent l'a fondue
/// dans le tour en cours (un seul résultat) ou la traite comme un tour suivant (deux résultats). Après un
/// résultat, on attend un court délai : si l'agent se remet au travail, on attend le résultat suivant.
struct GraceResultat {
    var precisionsEnAttente = 0
    var provisoire: JSON?
    var generation = 0
    static let delai: UInt64 = 2_000_000_000
}

/// Reconnaît un refus de connexion dans un message d'agent.
func estErreurConnexion(_ t: String) -> Bool {
    Motif(#"(?i)/login|not logged in|log in|sign in|authenticat|oauth|unauthori[sz]ed|\b401\b|credentials|auth required|authentication required"#).trouve(t)
}

func base64(_ d: Data) -> String { d.base64EncodedString() }
