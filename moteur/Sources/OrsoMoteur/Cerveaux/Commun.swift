import Foundation

// Briques communes à tous les cerveaux : erreurs sans secret, caviardage, budget.

/// Erreur d'un cerveau. Le message est destiné à l'utilisateur : il ne contient jamais de clé,
/// de jeton, ni le contenu de la conversation (seulement un extrait caviardé de la réponse du fournisseur).
public struct ErreurCerveau: Error, Equatable, CustomStringConvertible, Sendable {
    public enum Sorte: String, Sendable { case absent, nonConnecte, confidentialite, budget, reseau, fournisseur, interrompu, configuration, indisponible }
    public var sorte: Sorte
    public var message: String
    public init(_ sorte: Sorte, _ message: String, secrets: [String] = []) {
        self.sorte = sorte
        self.message = masquerSecrets(message, secrets: secrets)
    }
    public var description: String { message }
}

private let MOTIFS_SECRETS: [Motif] = [
    Motif(#"\bsk-(?:ant-|proj-)?[A-Za-z0-9_\-]{8,}"#),
    Motif(#"\b(?:xai|gsk|pplx|or-v1|sk-or-v1)-[A-Za-z0-9_\-]{8,}"#),
    Motif(#"\bAIza[0-9A-Za-z_\-]{20,}"#),
    Motif(#"\b(?:ghp|gho|ghs|ghu|github_pat)_[A-Za-z0-9_]{16,}"#),
    Motif(#"eyJ[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{5,}"#),
    Motif(#"(?i)\bbearer\s+[A-Za-z0-9._~+/=\-]{8,}"#),
    Motif(#"(?i)\b(x-api-key|x-goog-api-key|api[_-]?key|authorization|token|jeton|password|secret)(["']?\s*[:=]\s*["']?)[^\s"',}]+"#),
    Motif(#"/Users/[^/\s'\"]+"#),
    Motif(#"/home/[^/\s'\"]+"#),
]

/// Retire d'un texte les secrets connus (valeurs exactes) et tout ce qui ressemble à une clé ou un jeton.
public func masquerSecrets(_ texte: String, secrets: [String] = []) -> String {
    var s = texte
    for v in secrets where v.count >= 4 { s = s.replacingOccurrences(of: v, with: "[masqué]") }
    for (i, m) in MOTIFS_SECRETS.enumerated() {
        switch i {
        case 6: s = m.remplacer(s, par: "$1$2[masqué]")
        case 7, 8: s = m.remplacer(s, par: "~")
        default: s = m.remplacer(s, par: "[masqué]")
        }
    }
    return s
}

/// Extrait court et caviardé d'une réponse d'erreur d'un fournisseur.
func extraitErreur(_ corps: String, secrets: [String]) -> String {
    var t = corps
    if let j = try? JSON.lire(corps) {
        t = j["error"]?["message"]?.chaine ?? j["error"]?.chaine ?? j["message"]?.chaine ?? j[0]?["error"]?["message"]?.chaine ?? corps
    }
    return String(masquerSecrets(t, secrets: secrets).prefix(300))
}

/// Tarif d'un modèle payant, en dollars US par million de jetons (saisi par l'utilisateur ou préréglé).
public struct Tarif: Sendable, Equatable {
    public var entree: Double
    public var sortie: Double
    public init(entree: Double, sortie: Double) { self.entree = entree; self.sortie = sortie }
    public static let gratuit = Tarif(entree: 0, sortie: 0)
    public func cout(entree e: Int, sortie s: Int) -> Double { (Double(e) * entree + Double(s) * sortie) / 1_000_000 }
}

/// Plafond de dépense partagé par les API payantes. Vérifié AVANT chaque requête.
public actor Budget {
    public private(set) var plafond: Double
    public private(set) var depense: Double = 0
    public init(plafondUSD: Double) { plafond = max(0, plafondUSD) }
    public func changerPlafond(_ p: Double) { plafond = max(0, p) }
    public func verifier() throws {
        if depense >= plafond {
            throw ErreurCerveau(.budget, String(format: "Plafond de dépense atteint (%.2f $ sur %.2f $). Rien n'a été envoyé.", depense, plafond))
        }
    }
    public func ajouter(_ usd: Double) { depense += max(0, usd) }
    public func remettreAZero() { depense = 0 }
}

/// Classes de données (cahier privacy-first) déduites d'un message.
public func niveauxDonnees(de message: [Bloc]) -> Set<NiveauDonnees> {
    var c: Set<NiveauDonnees> = [.d1]
    for b in message {
        switch b {
        case .texte(let t) where !t.isEmpty: c.insert(.d2)
        case .image: c.insert(.d3)
        default: break
        }
    }
    return c
}

/// Dossiers où Orso cherche les programmes, en plus du PATH (une app lancée depuis le Finder n'a pas le
/// PATH du terminal) : d'abord ceux qu'Orso installe lui-même (~/.pilote-mac/outils/bin, npm --prefix),
/// puis les installeurs officiels (~/.local/bin : Claude Code, Antigravity, Mistral Vibe, Codex ;
/// ~/.grok/bin), npm global, Homebrew.
public func dossiersOutils(maison: String) -> [String] {
    ["\(maison)/.pilote-mac/outils/bin", "\(maison)/.local/bin", "/usr/local/bin", "/opt/homebrew/bin",
     "\(maison)/.npm-global/bin", "\(maison)/.grok/bin", "\(maison)/.claude/local", "\(maison)/.bun/bin",
     "\(maison)/.volta/bin", "/usr/bin"]
}

/// Dossiers jamais retenus : programmes d'un autre outil installés pour lui-même (le Claude Code de
/// l'environnement Cowork, /opt/cowork/claude-bin, n'est pas celui de l'utilisateur ni connecté à son compte).
let DOSSIERS_ETRANGERS = ["/opt/cowork/"]

/// Recherche d'un exécutable : PATH puis dossiers d'installation habituels (`dossiersOutils`).
public func trouverExecutable(_ nom: String, environnement: [String: String] = ProcessInfo.processInfo.environment,
                              existe: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> String? {
    let maison = environnement["HOME"] ?? NSHomeDirectory()
    var dossiers = (environnement["PATH"] ?? "").split(separator: ":").map(String.init)
    dossiers += dossiersOutils(maison: maison)
    var vus = Set<String>()
    for d in dossiers where !d.isEmpty && vus.insert(d).inserted && !DOSSIERS_ETRANGERS.contains(where: { (d + "/").hasPrefix($0) }) {
        let c = (d as NSString).appendingPathComponent(nom)
        if existe(c) { return c }
    }
    return nil
}

/// Écrit un fichier lisible par le seul utilisateur (0600), dans un dossier 0700.
func ecrirePrive(_ contenu: String, vers url: URL) throws {
    let fm = FileManager.default
    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                           attributes: [.posixPermissions: 0o700])
    let tmp = url.appendingPathExtension("tmp")
    fm.createFile(atPath: tmp.path, contents: nil, attributes: [.posixPermissions: 0o600])
    try Data(contenu.utf8).write(to: tmp)
    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmp.path)
    if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
    try fm.moveItem(at: tmp, to: url)
}

/// Jeton aléatoire (pour le code [UTILISATEUR …] ou un identifiant de requête).
func jetonAleatoire(_ octets: Int = 12) -> String {
    var g = SystemRandomNumberGenerator()
    return (0..<octets).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &g)) }.joined()
}
