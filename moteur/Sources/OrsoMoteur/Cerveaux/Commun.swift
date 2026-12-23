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

/// Dossiers où Orso cherche les programmes, AVANT le PATH reçu : une app lancée depuis le Finder n'a que
/// /usr/bin:/bin:/usr/sbin:/sbin (constaté le 23/12 : « Il faut Node.js… je ne le trouve pas » avec node dans
/// /usr/local/bin). D'abord ceux qu'Orso installe lui-même (~/.pilote-mac/outils/bin, npm --prefix), puis les
/// installeurs officiels (~/.local/bin : Claude Code, Antigravity, Mistral Vibe, Codex), Intel puis Apple Silicon
/// (Homebrew, installeur nodejs.org), npm global, le système, et enfin les autres installeurs connus.
public func dossiersOutils(maison: String) -> [String] {
    ["\(maison)/.pilote-mac/outils/bin", "\(maison)/.local/bin", "/usr/local/bin", "/opt/homebrew/bin",
     "\(maison)/.npm-global/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin",
     "\(maison)/.grok/bin", "\(maison)/.claude/local", "\(maison)/.bun/bin", "\(maison)/.volta/bin"]
}

/// Gestionnaires de versions de Node.js et autres (nvm, fnm, asdf, mise, nodenv, pnpm, MacPorts) : leurs dossiers
/// ne sont dans le PATH que dans un terminal (.zshrc). Seuls ceux qui existent ; nvm et fnm : la version la plus
/// récente d'abord. `existeDossier` et `lister` sont remplaçables en test.
public func dossiersGestionnaires(maison: String, existeDossier: (String) -> Bool = dossierExiste,
                                  lister: (String) -> [String] = { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] }) -> [String] {
    var r: [String] = []
    func versions(_ racine: String, _ suite: String) {
        let v = lister(racine).filter { !$0.hasPrefix(".") }.sorted { versionNode($1).lexicographicallyPrecedes(versionNode($0)) }
        for x in v where existeDossier("\(racine)/\(x)\(suite)") { r.append("\(racine)/\(x)\(suite)") }
    }
    versions("\(maison)/.nvm/versions/node", "/bin")
    for f in ["\(maison)/.fnm/node-versions", "\(maison)/Library/Application Support/fnm/node-versions", "\(maison)/.local/share/fnm/node-versions"] {
        versions(f, "/installation/bin")
    }
    for d in ["\(maison)/.asdf/shims", "\(maison)/.local/share/mise/shims", "\(maison)/.nodenv/shims", "\(maison)/Library/pnpm",
              "\(maison)/.yarn/bin", "/opt/local/bin"] where existeDossier(d) {
        r.append(d)
    }
    return r
}

public func dossierExiste(_ d: String) -> Bool {
    var estDossier: ObjCBool = false
    return FileManager.default.fileExists(atPath: d, isDirectory: &estDossier) && estDossier.boolValue
}

/// « v22.11.0 » ou « 22.11.0 » → [22, 11, 0] comparable (0 si illisible).
func versionNode(_ s: String) -> [Int] {
    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
    return (t.hasPrefix("v") ? String(t.dropFirst()) : t).split(separator: ".").prefix(3).map { Int($0.prefix { $0.isNumber }) ?? 0 }
}

/// Le PATH donné à TOUS les processus lancés par Orso (agents d'IA, npm, node, installeurs, outil `terminal`) et
/// utilisé pour les chercher : dossiers d'outils, dossiers des gestionnaires de versions, puis le PATH reçu ; sans
/// doublon, sans les dossiers d'un autre outil (`DOSSIERS_ETRANGERS`).
public func cheminOutils(maison: String, recu: String?, gestionnaires: [String]? = nil) -> [String] {
    var vus = Set<String>()
    var r: [String] = []
    let tous = dossiersOutils(maison: maison) + (gestionnaires ?? dossiersGestionnaires(maison: maison))
        + (recu ?? "").split(separator: ":").map(String.init)
    for d in tous where !d.isEmpty && !DOSSIERS_ETRANGERS.contains(where: { (d + "/").hasPrefix($0) }) && vus.insert(d).inserted {
        r.append(d)
    }
    return r
}

/// L'environnement avec le PATH complet (`cheminOutils`) et HOME : posé sur chaque processus lancé, même si
/// l'appelant a donné un environnement minimal.
public func avecCheminComplet(_ env: [String: String]) -> [String: String] {
    var e = env
    let maison = e["HOME"] ?? NSHomeDirectory()
    e["HOME"] = maison
    e["PATH"] = cheminOutils(maison: maison, recu: e["PATH"]).joined(separator: ":")
    return e
}

/// Dossiers jamais retenus : programmes d'un autre outil installés pour lui-même (le Claude Code de
/// l'environnement Cowork, /opt/cowork/claude-bin, n'est pas celui de l'utilisateur ni connecté à son compte).
let DOSSIERS_ETRANGERS = ["/opt/cowork/"]

/// Recherche d'un exécutable dans le PATH complet (`cheminOutils`), dans l'ordre où un processus lancé par Orso
/// le trouverait.
public func trouverExecutable(_ nom: String, environnement: [String: String] = ProcessInfo.processInfo.environment,
                              existe: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> String? {
    trouverTous(nom, environnement: environnement, existe: existe).first
}

/// Tous les exemplaires d'un programme, dans l'ordre du PATH complet (pour choisir un Node.js assez récent).
public func trouverTous(_ nom: String, environnement: [String: String] = ProcessInfo.processInfo.environment,
                        existe: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> [String] {
    let maison = environnement["HOME"] ?? NSHomeDirectory()
    var r: [String] = []
    for d in cheminOutils(maison: maison, recu: environnement["PATH"]) {
        let c = (d as NSString).appendingPathComponent(nom)
        if existe(c), !r.contains(c) { r.append(c) }
    }
    return r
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
