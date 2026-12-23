import Foundation

// Assemblage du moteur (partie testable sur Linux) : la vraie politique d'Agent/ vue par les cerveaux,
// le routeur de Cerveaux/ comme source de cerveaux du Pilote, et la liste des cerveaux construite à partir
// des capacités détectées et des réglages de l'utilisateur (~/.pilote-mac/cerveaux.json).
//
// Par défaut (pas de fichier) : seuls les agents officiels en ligne de commande détectés (Claude Code,
// Codex, Gemini CLI, Antigravity, Mistral Vibe, Grok CLI, Qwen Code, Copilot CLI : le forfait de
// l'utilisateur ; leur connexion est vérifiée par `disponible()` au moment du choix) et les
// IA locales (Apple Intelligence si disponible, Ollama s'il répond). Aucune API payante : une API ne
// s'active que si l'utilisateur l'a activée, avec un tarif ET un plafond de dépense.

// MARK: - politique

/// La `Politique` d'Agent/ vue par les cerveaux (protocole `PolitiqueDonnees`). La décision est prise par le
/// Pilote (son acteur possède la politique, et l'accord ponctuel de la tâche en cours compte). Tant que le
/// Pilote n'est pas branché : Local strict.
public final class PolitiqueAgent: PolitiqueDonnees, @unchecked Sendable {
    private let v = NSLock()
    private weak var _pilote: Pilote?
    public init() {}
    public var pilote: Pilote? {
        get { v.withLock { _pilote } }
        set { v.withLock { _pilote = newValue } }
    }

    public func decider(_ d: DemandeDonnees) async -> DecisionDonnees {
        guard let p = pilote else { return await PolitiqueLocaleStricte().decider(d) }
        return await p.deciderPourCerveaux(d)
    }

    /// Traduction pure (mêmes valeurs brutes « D1 »…, mêmes clés de fournisseur).
    public static func traduire(_ d: Decision) -> DecisionDonnees {
        switch d.verdict {
        case .allow: return .autoriser
        case .deny: return .refuser(d.raison)
        case .requireConfirmation: return .confirmer(d.raison)
        }
    }
}

extension Pilote {
    func deciderPourCerveaux(_ d: DemandeDonnees) -> DecisionDonnees {
        guard let f = d.fournisseur else {
            return .autoriser                       // reste sur le Mac
        }
        let classes = Set(d.niveaux.compactMap { ClasseDonnees(rawValue: $0.rawValue) })
        return PolitiqueAgent.traduire(politique.decider(DemandeTransfert(f, classes, finalite: d.finalite, tache: d.tache ?? tacheId)))
    }

    /// Consignes d'Orso pour un cerveau donné par son nom (même texte que `consignes(pour:)`).
    public func consignesTexte(cerveau nom: String) -> String { Consignes.texte(mode: politique.resume(), cerveau: nom) }

    /// L'état complet (même contenu que « !etat » du canal d'essai), en JSON, pour le menu de l'app.
    public func etatEssaiJSON() async -> String {
        let r = await consigneEssai("!etat")
        guard let d = try? JSONSerialization.data(withJSONObject: r, options: [.sortedKeys]) else { return "{}" }
        return String(decoding: d, as: UTF8.self)
    }
}

extension RouteurCerveaux: SourceCerveaux {}

/// Source de cerveaux branchée après coup (le routeur a besoin des consignes du Pilote, qui a besoin d'une source).
public final class SourceDifferee: SourceCerveaux, @unchecked Sendable {
    private let v = NSLock()
    private var _source: SourceCerveaux?
    public init() {}
    public var source: SourceCerveaux? {
        get { v.withLock { _source } }
        set { v.withLock { _source = newValue } }
    }
    public func cerveauPour(tache: String) async -> Cerveau? { await source?.cerveauPour(tache: tache) }
    public func commandeCerveau(_ phrase: String) async -> String? { await source?.commandeCerveau(phrase) }
    public func cerveauRapide(pour principal: Cerveau) async -> Cerveau? { await source?.cerveauRapide(pour: principal) }
}

// MARK: - réglages des cerveaux

/// ~/.pilote-mac/cerveaux.json (tout est facultatif).
/// ```
/// { "ordre": ["claude-code", "ollama:qwen2.5:7b"],
///   "agents": {"codex": false},                     // agents CLI détectés : actifs sauf « false »
///   "apple": true, "ollama": ["qwen2.5:7b"], "lmstudio": [],
///   "api": [{"fournisseur": "mistral", "modele": "mistral-large-latest", "active": true,
///            "tarif": {"entree": 2, "sortie": 6}, "images": false}],
///   "plafond_usd": 5 }
/// ```
public struct ReglagesCerveaux: Codable, Equatable, Sendable {
    public struct API: Codable, Equatable, Sendable {
        public var fournisseur: String          // openai, mistral, grok, deepseek, groq, openrouter, anthropic, gemini, lmstudio, llamacpp
        public var modele: String
        public var active: Bool?
        public var tarif: TarifReglage?
        public var images: Bool?
        public init(fournisseur: String, modele: String, active: Bool? = nil, tarif: TarifReglage? = nil, images: Bool? = nil) {
            self.fournisseur = fournisseur; self.modele = modele; self.active = active; self.tarif = tarif; self.images = images
        }
    }
    public struct TarifReglage: Codable, Equatable, Sendable {
        public var entree: Double, sortie: Double
        public init(entree: Double, sortie: Double) { self.entree = entree; self.sortie = sortie }
    }
    public var ordre: [String]?
    public var agents: [String: Bool]?
    public var apple: Bool?
    public var ollama: [String]?
    public var lmstudio: [String]?
    public var api: [API]?
    public var plafond_usd: Double?
    /// Cerveau choisi par l'utilisateur (menu ou « utilise ChatGPT ») ; absent = choix automatique.
    public var choisi: String?
    /// IA d'Apple via l'iPhone : faux pour ne jamais la proposer (par défaut : proposée quand un iPhone a le raccourci).
    public var iphone: Bool?
    /// « appareil » (défaut, rien ne part chez Apple) ou « cloud » (Private Cloud Compute).
    public var iphone_modele: ModeleIPhone?
    public init() {}

    /// Enregistre le choix dans cerveaux.json sans toucher au reste du fichier (0600).
    public static func enregistrerChoix(_ id: String?, dossier: URL) {
        let f = dossier.appendingPathComponent("cerveaux.json")
        var d = ((try? Data(contentsOf: f)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
        if let id { d["choisi"] = id } else { d.removeValue(forKey: "choisi") }
        guard let data = try? JSONSerialization.data(withJSONObject: d, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? ecrirePrive(String(decoding: data, as: UTF8.self), vers: f)
    }

    public static func lire(_ dossier: URL) -> ReglagesCerveaux {
        guard let d = try? Data(contentsOf: dossier.appendingPathComponent("cerveaux.json")),
              let r = try? JSONDecoder().decode(ReglagesCerveaux.self, from: d) else { return ReglagesCerveaux() }
        return r
    }
}

/// Ce qu'il faut pour fabriquer les cerveaux.
public struct ContexteCerveaux: Sendable {
    public var dossier: URL                  // ~/.pilote-mac (un sous-dossier privé par cerveau)
    public var mcpURL: String                // http://127.0.0.1:8765/mcp
    public var mcpJeton: String              // secret MCP de la passerelle
    /// Consignes d'Orso pour un cerveau (nom affiché) : `Pilote.consignesTexte(cerveau:)`.
    public var consignes: @Sendable (String) -> String
    public var lanceur: Lanceur
    public var coffre: Coffre
    public var transport: TransportHTTP
    /// Relais vers l'IA d'Apple de l'iPhone (nil : pas de serveur téléphone).
    public var relaisIPhone: RelaisIPhone?
    /// Environnement de départ des agents (HOME, PATH) ; les clés en sont retirées au lancement.
    public var environnement: [String: String] = ProcessInfo.processInfo.environment
    public init(dossier: URL, mcpURL: String = "http://127.0.0.1:8765/mcp", mcpJeton: String, consignes: @escaping @Sendable (String) -> String,
                lanceur: Lanceur = LanceurSysteme(), coffre: Coffre, transport: TransportHTTP = TransportURLSession(),
                relaisIPhone: RelaisIPhone? = nil) {
        self.dossier = dossier; self.mcpURL = mcpURL; self.mcpJeton = mcpJeton; self.consignes = consignes
        self.lanceur = lanceur; self.coffre = coffre; self.transport = transport; self.relaisIPhone = relaisIPhone
    }

    public func config(_ agent: String, nom: String, executable: String?) -> ConfigAgent {
        ConfigAgent(mcpURL: mcpURL, mcpJeton: mcpJeton, dossier: dossier.appendingPathComponent("cerveaux/\(agent)", isDirectory: true),
                    consignes: consignes(nom), executable: executable, lanceur: lanceur, environnement: environnement, nomServeurMCP: "mac")
    }
}

public enum AssemblageCerveaux {
    /// Liste des cerveaux du routeur, et les notes à montrer (API ignorée faute de tarif…).
    public static func entrees(capacites c: CapacitesPoste, reglages r: ReglagesCerveaux, contexte x: ContexteCerveaux,
                               modelesOllama: [String] = []) -> (entrees: [EntreeRouteur], notes: [String]) {
        var e: [EntreeRouteur] = []
        var notes: [String] = []
        let agents = r.agents ?? [:]
        func actif(_ a: String) -> Bool { c.agents[a] != nil && agents[a] != false }
        for a in AGENTS_CLI where actif(a) {
            if let entree = entreeAgent(a, chemin: c.agents[a], contexte: x) { e.append(entree) }
        }
        // IA locales : rien ne quitte le Mac
        if c.appleIntelligence && r.apple != false {
            e.append(EntreeRouteur(CerveauApple(consignes: x.consignes("Apple Intelligence (sur le Mac)")), cout: .gratuit,
                                   vitesse: .rapide, tachesLongues: false))
        }
        if let relais = x.relaisIPhone, r.iphone != false {
            e.append(EntreeRouteur(CerveauIPhone(relais: relais, modele: r.iphone_modele ?? .appareil), cout: .gratuit,
                                   vitesse: .lente, tachesLongues: false))
        }
        let ollama = r.ollama ?? (c.ollama ? Array(modelesOllama.prefix(1)) : [])
        for m in ollama {
            let p = ProfilAPI.ollama(m)
            e.append(EntreeRouteur(CerveauAPI(profil: p, transport: x.transport, coffre: x.coffre, consignes: x.consignes(p.nomAffiche)),
                                   cout: .gratuit, vitesse: .moyenne))
        }
        for m in r.lmstudio ?? [] {
            let p = ProfilAPI.lmStudio(m)
            e.append(EntreeRouteur(CerveauAPI(profil: p, transport: x.transport, coffre: x.coffre, consignes: x.consignes(p.nomAffiche)),
                                   cout: .gratuit, vitesse: .moyenne))
        }
        // API : désactivées par défaut ; payantes seulement avec un tarif et un plafond
        let plafond = r.plafond_usd ?? 0
        let budget = plafond > 0 ? Budget(plafondUSD: plafond) : nil
        for a in r.api ?? [] where a.active == true {
            guard var p = profil(a.fournisseur, a.modele) else { notes.append("API « \(a.fournisseur) » inconnue : ignorée."); continue }
            p.active = true
            if let i = a.images { p.images = i }
            if p.payant {
                guard let t = a.tarif else { notes.append("\(p.nomAffiche) : pas de tarif réglé, API ignorée (le plafond ne pourrait pas être tenu)."); continue }
                guard budget != nil else { notes.append("\(p.nomAffiche) : pas de plafond de dépense réglé, API ignorée."); continue }
                p.tarif = Tarif(entree: t.entree, sortie: t.sortie)
            }
            e.append(EntreeRouteur(CerveauAPI(profil: p, transport: x.transport, coffre: x.coffre, budget: p.payant ? budget : nil,
                                              consignes: x.consignes(p.nomAffiche)),
                                   cout: p.payant ? .payant : .gratuit, vitesse: .moyenne))
        }
        return (e, notes)
    }

    /// Agents en ligne de commande connus (nom de l'exécutable), dans l'ordre du menu.
    public static let AGENTS_CLI = ["claude", "codex", "gemini", "agy", "vibe", "grok", "qwen", "copilot"]

    /// Le cerveau d'un agent en ligne de commande (forfait de l'utilisateur), aussi pour un agent installé
    /// après le lancement d'Orso (GestionnaireIA).
    public static func entreeAgent(_ a: String, chemin: String?, contexte x: ContexteCerveaux) -> EntreeRouteur? {
        switch a {
        case "claude":
            // jumeau rapide (Haiku, effort bas) : un second processus, dossier à part (son propre fichier MCP), lancé
            // seulement au premier jeu ou à la première tâche temps réel
            let rapide = CerveauClaudeCode(config: x.config("claude-code-rapide", nom: "Claude Code rapide (Anthropic)", executable: chemin),
                                           rapide: true)
            return EntreeRouteur(CerveauClaudeCode(config: x.config("claude-code", nom: "Claude Code (Anthropic)", executable: chemin)),
                                 cout: .abonnement, vitesse: .moyenne, rapide: rapide)
        case "codex":
            return EntreeRouteur(CerveauCodex(config: x.config("codex", nom: "Codex (OpenAI)", executable: chemin)), cout: .abonnement, vitesse: .moyenne)
        case "gemini":
            return EntreeRouteur(CerveauGeminiCLI(config: x.config("gemini", nom: "Gemini CLI (Google)", executable: chemin)),
                                 cout: .abonnement, vitesse: .moyenne)
        case "agy":
            return EntreeRouteur(CerveauAntigravity(config: x.config("agy", nom: "Antigravity (Google)", executable: chemin)),
                                 cout: .abonnement, vitesse: .moyenne)
        default:
            let id = a == "grok" ? "grok-cli" : a
            guard let r = RecetteAgent.par(identifiant: id) else { return nil }
            return EntreeRouteur(CerveauAgentTexte(recette: r, config: x.config(a, nom: r.nomAffiche, executable: chemin)),
                                 cout: .abonnement, vitesse: .moyenne, tachesLongues: r.outilsOrso)
        }
    }

    static func profil(_ f: String, _ m: String) -> ProfilAPI? {
        switch f {
        case "openai": return .openAI(m)
        case "mistral": return .mistral(m)
        case "grok", "xai": return .grok(m)
        case "deepseek": return .deepSeek(m)
        case "groq": return .groq(m)
        case "openrouter": return .openRouter(m)
        case "perplexity": return .perplexity(m)
        case "anthropic", "claude": return .anthropic(m)
        case "gemini", "google": return .gemini(m)
        case "ollama": return .ollama(m)
        case "lmstudio": return .lmStudio(m)
        case "llamacpp": return .llamaCpp(m)
        default: return nil
        }
    }

    /// Modèles installés dans Ollama (le premier sert par défaut), lus sur 127.0.0.1:11434.
    public static func modelesOllama(_ t: TransportHTTP) async -> [String] {
        guard let f = try? await t.envoyer(RequeteAPI(url: URL(string: "http://127.0.0.1:11434/api/tags")!, methode: "GET")),
              f.statut == 200, let s = try? await f.corps(),
              let j = try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any] else { return [] }
        return ((j["models"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }
    }

    /// Le routeur d'Orso : le Pilote obtient lui-même les accords (`confirmationParAppelant`).
    public static func routeur(_ entrees: [EntreeRouteur], reglages: ReglagesCerveaux, politique: PolitiqueAgent,
                               annoncer: (@Sendable (String) -> Void)? = nil, surChoix: (@Sendable (String?) -> Void)? = nil,
                               inactifs: [LigneCerveau] = []) -> RouteurCerveaux {
        RouteurCerveaux(entrees, ordre: reglages.ordre ?? [], politique: politique, annoncer: annoncer, confirmationParAppelant: true,
                        choisi: reglages.choisi, surChoix: surChoix, inactifs: inactifs)
    }

    /// Clés d'API présentes dans le coffre pour une API qui n'est pas activée : montrées dans le menu, jamais utilisées
    /// (API payantes désactivées par défaut : il faut un tarif et un plafond dans cerveaux.json).
    public static func clesSansActivation(coffre: Coffre, reglages r: ReglagesCerveaux) -> [LigneCerveau] {
        let actives = Set((r.api ?? []).filter { $0.active == true }.map { profil($0.fournisseur, $0.modele)?.compteCoffre ?? "" })
        let connus: [(String, String, String)] = [("openai", "OpenAI API", "openai"), ("mistral", "Mistral API", "mistral"),
            ("xai", "xAI Grok API", "grok"), ("deepseek", "DeepSeek API", "deepseek"), ("groq", "Groq API", "groq"),
            ("openrouter", "OpenRouter API", "openrouter"), ("anthropic", "Claude API", "anthropic-api"), ("gemini", "Gemini API", "gemini-api")]
        return connus.compactMap { (compte, nom, famille) in
            guard !actives.contains(compte), let k = coffre.lire(compte), !k.isEmpty else { return nil }
            return LigneCerveau(id: famille + ":", nom: nom, disponible: false,
                                raison: "clé présente, API payante non activée : règle un modèle, un tarif et un plafond dans cerveaux.json.",
                                choisi: false, destinataire: "envoyé à \(nom)")
        }
    }
}
