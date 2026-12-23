import Foundation

// Choix du cerveau par l'utilisateur (« utilise ChatGPT », menu de l'app) et repli automatique quand le
// cerveau choisi échoue avant d'avoir commencé le travail.

/// Pourquoi un cerveau n'est pas utilisable (nil s'il l'est). Implémenté par tous les cerveaux de Cerveaux/.
public protocol DiagnosticCerveau {
    func raisonIndisponible() async -> String?
}

extension CerveauClaudeCode: DiagnosticCerveau {
    public func raisonIndisponible() async -> String? { let e = await etat(); return e.utilisable ? nil : e.message }
}
extension CerveauCodex: DiagnosticCerveau {
    public func raisonIndisponible() async -> String? { let e = await etat(); return e.utilisable ? nil : e.message }
}
extension CerveauGeminiCLI: DiagnosticCerveau {
    public func raisonIndisponible() async -> String? { let e = await etat(); return e.utilisable ? nil : e.message }
}
extension CerveauAntigravity: DiagnosticCerveau {
    public func raisonIndisponible() async -> String? { let e = await etat(); return e.utilisable ? nil : e.message }
}
extension CerveauAPI: DiagnosticCerveau {
    public func raisonIndisponible() async -> String? { await empechement() }
}
extension CerveauApple: DiagnosticCerveau {
    public func raisonIndisponible() async -> String? { let d = Self.disponibilite(); return d.ok ? nil : d.raison }
}
extension CerveauIPhone: DiagnosticCerveau {}
extension CerveauGarde: DiagnosticCerveau {
    public func raisonIndisponible() async -> String? { await raisonDe(interne) }
}

func raisonDe(_ c: Cerveau) async -> String? {
    if let d = c as? DiagnosticCerveau { return await d.raisonIndisponible() }
    return await c.disponible() ? nil : "\(c.nomAffiche) est indisponible."
}

// MARK: - familles (ce que l'utilisateur nomme à la voix)

public enum FamilleCerveau: String, Sendable, CaseIterable {
    case claude, chatgpt, gemini, local, apple, mistral, grok, deepseek, openrouter, groq, perplexity, qwen, copilot

    public static func de(_ identifiant: String) -> FamilleCerveau? {
        let i = identifiant
        if i == "claude-code" || i.hasPrefix("anthropic-api:") { return .claude }
        if i == "codex" || i.hasPrefix("openai:") { return .chatgpt }
        if i == "gemini-cli" || i == "antigravity" || i.hasPrefix("gemini-api:") { return .gemini }
        if i.hasPrefix("ollama:") || i.hasPrefix("lmstudio:") || i.hasPrefix("llamacpp:") { return .local }
        if i == "apple" || i == "iphone-apple" { return .apple }
        if i == "vibe" { return .mistral }
        if i == "qwen" { return .qwen }
        if i == "copilot" { return .copilot }
        if i == "grok-cli" { return .grok }
        for f in [FamilleCerveau.mistral, .grok, .deepseek, .openrouter, .groq, .perplexity] where i.hasPrefix(f.rawValue + ":") { return f }
        return nil
    }

    public var nomParle: String {
        switch self {
        case .claude: return "Claude"
        case .chatgpt: return "ChatGPT"
        case .gemini: return "Gemini"
        case .local: return "le modèle local"
        case .apple: return "l'IA d'Apple"
        case .mistral: return "Mistral"
        case .grok: return "Grok"
        case .deepseek: return "DeepSeek"
        case .openrouter: return "OpenRouter"
        case .groq: return "Groq"
        case .perplexity: return "Perplexity"
        case .qwen: return "Qwen"
        case .copilot: return "GitHub Copilot"
        }
    }

    /// Que faire quand rien de cette famille n'est installé ou configuré.
    public var conseil: String {
        switch self {
        case .claude: return "installe Claude Code puis tape « claude » dans Terminal pour te connecter"
        case .chatgpt: return "installe Codex (npm i -g @openai/codex) puis « codex login » avec ton compte ChatGPT (Free et Go compris)"
        case .gemini: return "installe Antigravity CLI (antigravity.google) et lance « agy » une fois pour te connecter"
        case .local: return "installe Ollama (ollama.com) puis un modèle, par exemple « ollama pull qwen2.5:7b »"
        case .apple: return "il faut un Mac à puce Apple sous macOS 26, ou l'iPhone avec le raccourci « OrsoIA » (page Orso de l'iPhone)"
        default: return "ajoute sa clé dans les réglages d'Orso, avec un tarif et un plafond de dépense"
        }
    }
}

/// Une commande vocale de choix du cerveau.
public enum CommandeCerveau: Equatable, Sendable {
    case choisir(FamilleCerveau)
    case automatique
    case lequel

    static let VERBE = Motif(#"^(?:orso[ ,]*)?(?:(?:est-ce que )?(?:tu peux |peux-tu |tu pourrais )?)"#
        + #"(?:utilise|utiliser|prends|prendre|passe (?:a|sur|par)|passer (?:a|sur|par)|bascule (?:sur|vers|a)|basculer (?:sur|vers|a)|"#
        + #"change pour|changer pour|choisis|mets|reponds avec|travaille avec)(?: plutot)? (.+)$"#)
    static let LEQUEL = Motif(#"^(?:orso[ ,]*)?(?:quelle (?:ia|intelligence artificielle)|quel (?:cerveau|modele))"#
        + #" (?:utilises-tu|tu utilises|est-ce que tu utilises|est utilisee?|as-tu)$"#)
    static let AUTO = Motif(#"^(?:orso[ ,]*)?(?:choix automatique|mode automatique|ia automatique|choisis toi-meme(?: l'ia| le cerveau| le modele)?)$"#)
    static let NOMS: [(FamilleCerveau?, [String])] = [
        (.claude, ["claude", "claude code", "anthropic", "claude d'anthropic", "ia d'anthropic"]),
        (.chatgpt, ["chatgpt", "chat gpt", "gpt", "openai", "open ai", "codex", "ia d'openai", "chatgpt go"]),
        (.gemini, ["gemini", "gemini cli", "antigravity", "ia de google", "gemini de google"]),
        (.local, ["modele local", "ia locale", "ia en local", "modele hors ligne", "ia hors ligne", "ollama", "lm studio", "modele en local", "local"]),
        (.apple, ["ia d'apple", "apple intelligence", "intelligence d'apple", "ia de l'iphone", "modele d'apple", "ia apple", "modele apple"]),
        (.mistral, ["mistral", "le chat de mistral"]), (.grok, ["grok", "xai"]), (.deepseek, ["deepseek", "deep seek"]),
        (.openrouter, ["openrouter", "open router"]), (.groq, ["groq"]),
        (.perplexity, ["perplexity", "perplexity ai"]), (.qwen, ["qwen", "qwen code", "ia d'alibaba"]),
        (.copilot, ["copilot", "github copilot", "copilot de github"]),
        (.mistral, ["mistral vibe", "vibe", "le chat"]), (.grok, ["grok de xai", "ia d'elon musk"]),
        (.chatgpt, ["chat gpt go", "ia de chatgpt", "l'ia de chatgpt"]),
        (nil, ["choix automatique", "automatique", "le choix automatique", "ce que tu veux", "le meilleur", "la meilleure ia", "par defaut", "l'ia par defaut"]),
    ]

    public static func analyser(_ phrase: String) -> CommandeCerveau? {
        let s = simple(phrase)
        if LEQUEL.entier(s) { return .lequel }
        if AUTO.entier(s) { return .automatique }
        let g = VERBE.groupes(s)
        guard g.count > 1, var r = g[1] else { return nil }
        for fin in [" maintenant", " a partir de maintenant", " stp", " s'il te plait", " s'il te plaît", " desormais", " a la place"] where r.hasSuffix(fin) {
            r = String(r.dropLast(fin.count))
        }
        for debut in ["le ", "la ", "l'", "les ", "un ", "une ", "ton ", "ta "] where r.hasPrefix(debut) { r = String(r.dropFirst(debut.count)); break }
        var formes = [r]
        for debut in ["ia ", "modele ", "cerveau ", "intelligence artificielle "] where r.hasPrefix(debut) { formes.append(String(r.dropFirst(debut.count))) }
        for (f, noms) in NOMS where formes.contains(where: noms.contains) {
            return f.map { .choisir($0) } ?? .automatique
        }
        return nil
    }
}

// MARK: - repli automatique

/// Outils comptés : savoir si le cerveau a commencé à agir avant d'échouer (alors pas de repli : il ne
/// faut pas refaire la moitié d'une tâche avec un autre cerveau).
final class OutilsComptes: Outils, @unchecked Sendable {
    let interne: Outils
    private let v = NSLock()
    private var n = 0
    init(_ o: Outils) { interne = o }
    var definitions: [DefinitionOutil] { interne.definitions }
    var appels: Int { v.withLock { n } }
    func appeler(_ nom: String, argumentsJSON: String) async throws -> [Bloc] {
        v.withLock { n += 1 }
        return try await interne.appeler(nom, argumentsJSON: argumentsJSON)
    }
}

final class Drapeau: @unchecked Sendable {
    private let v = NSLock()
    private var b = false
    func lever() { v.withLock { b = true } }
    var leve: Bool { v.withLock { b } }
}

/// Le cerveau d'une conversation, avec ses remplaçants. Si le cerveau courant échoue AVANT d'avoir agi
/// ou répondu (absent, pas connecté, réseau, serveur en panne…), le suivant prend la même demande, et Orso
/// le dit une fois. Un remplaçant distant doit être autorisé par la politique sans accord à demander :
/// aucun repli distant silencieux ni non autorisé.
public final class CerveauAvecRepli: Cerveau, @unchecked Sendable {
    let candidats: [Cerveau]
    let politique: PolitiqueDonnees
    let tache: String?
    let annoncer: (@Sendable (String) -> Void)?
    private let v = NSLock()
    private var _index = 0

    init(_ candidats: [Cerveau], politique: PolitiqueDonnees, tache: String?, annoncer: (@Sendable (String) -> Void)?) {
        precondition(!candidats.isEmpty)
        self.candidats = candidats; self.politique = politique; self.tache = tache; self.annoncer = annoncer
    }

    var index: Int { v.withLock { _index } }
    var courant: Cerveau { candidats[index] }
    public var identifiant: String { courant.identifiant }
    public var nomAffiche: String { courant.nomAffiche }
    public var fournisseurDistant: String? { courant.fournisseurDistant }
    public var prend_images: Bool { courant.prend_images }
    public var remplacants: [String] { candidats.map(\.identifiant) }

    public func disponible() async -> Bool { await courant.disponible() }

    static func repliPermis(_ e: ErreurCerveau) -> Bool {
        switch e.sorte {
        case .confidentialite, .budget, .interrompu: return false
        default: return true
        }
    }

    public func tour(_ message: [Bloc], outils: Outils, surTexte: @escaping @Sendable (String) -> Void) async throws -> String {
        let depart = index
        var echecs: [String] = []
        var i = depart
        var derniere: Error?
        while i < candidats.count {
            let c = candidats[i]
            if i != depart {
                if let f = c.fournisseurDistant {
                    let d = await politique.decider(DemandeDonnees(fournisseur: f, niveaux: niveauxDonnees(de: message),
                                                                   finalite: "repli automatique", tache: tache))
                    guard d == .autoriser else { echecs.append("\(c.nomAffiche) : \(d.raison)"); i += 1; continue }
                }
                guard await c.disponible() else { echecs.append("\(c.nomAffiche) : indisponible"); i += 1; continue }
            }
            let comptes = OutilsComptes(outils)
            let parle = Drapeau()
            do {
                let r = try await c.tour(message, outils: comptes, surTexte: { t in parle.lever(); surTexte(t) })
                if i != depart {
                    v.withLock { _index = i }
                    annoncer?("\(candidats[depart].nomAffiche) n'a pas pu répondre (\(echecs.first ?? "erreur")) : je passe à \(c.nomAffiche).")
                }
                return r
            } catch let e as ErreurCerveau where Self.repliPermis(e) && comptes.appels == 0 && !parle.leve {
                echecs.append("\(c.nomAffiche) : \(e.message)")
                derniere = e
                await c.fermer()
                i += 1
            }
        }
        if let e = derniere as? ErreurCerveau, echecs.count > 1 {
            throw ErreurCerveau(e.sorte, "Aucun cerveau n'a pu répondre. " + echecs.joined(separator: " ; "))
        }
        throw derniere ?? ErreurCerveau(.indisponible, "Aucun cerveau n'a pu répondre.")
    }

    public func preciser(_ texte: String) async { await courant.preciser(texte) }
    public func interrompre() async { await courant.interrompre() }
    public func fermer() async { await courant.fermer() }
}

extension CerveauAvecRepli: CerveauPrechauffable {
    /// Démarre le cerveau courant (le premier choisi) s'il sait le faire.
    public func prechauffer() async { await (courant as? CerveauPrechauffable)?.prechauffer() }
}

extension CerveauAvecRepli: DiagnosticCerveau {
    public func raisonIndisponible() async -> String? { await raisonDe(courant) }
}
