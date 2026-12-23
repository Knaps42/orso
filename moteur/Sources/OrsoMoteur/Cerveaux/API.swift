import Foundation

// Cerveaux par API, avec boucle d'outils native : un historique neutre, trois formats de fils
// (compatible OpenAI, Anthropic Messages, Gemini), une seule boucle (budget, interruption, précisions).
// Règles : API payantes DÉSACTIVÉES par défaut, tarif connu exigé (sinon le plafond ne peut pas être tenu),
// plafond vérifié avant chaque requête, clé lue dans le coffre et jamais écrite dans une URL, un journal ou
// une erreur. Images envoyées seulement si le modèle les accepte (réglage du profil).

public enum FormatFil: String, Sendable { case openAI, anthropic, gemini }

/// Un modèle joignable par API, tel que l'utilisateur l'a réglé.
public struct ProfilAPI: Sendable, Equatable {
    public var identifiant: String          // « openai:gpt-… », « ollama:qwen2.5 »…
    public var nomAffiche: String
    /// Destinataire réel pour la politique (« openai », « mistral »…) ; nil = tout reste sur le Mac.
    public var fournisseur: String?
    public var format: FormatFil
    public var base: URL
    public var modele: String
    /// Nom de la clé dans le coffre ; nil si aucune clé (serveur local).
    public var compteCoffre: String?
    /// Tarif ($/M jetons). Obligatoire pour une API payante ; nil = gratuit (local) ou inconnu.
    public var tarif: Tarif?
    public var images: Bool
    public var active: Bool
    /// Demande l'usage en fin de flux (`stream_options.include_usage`), si le serveur l'accepte.
    public var usageDansFlux: Bool
    public var maxSortie: Int
    /// Le modèle sait appeler des outils (faux pour Perplexity Sonar : réponses seulement, aucune action).
    public var outils: Bool = true

    public init(identifiant: String, nomAffiche: String, fournisseur: String?, format: FormatFil, base: URL, modele: String,
                compteCoffre: String?, tarif: Tarif? = nil, images: Bool = false, active: Bool = false,
                usageDansFlux: Bool = true, maxSortie: Int = 4096) {
        self.identifiant = identifiant; self.nomAffiche = nomAffiche; self.fournisseur = fournisseur; self.format = format
        self.base = base; self.modele = modele; self.compteCoffre = compteCoffre; self.tarif = tarif; self.images = images
        self.active = active; self.usageDansFlux = usageDansFlux; self.maxSortie = maxSortie
    }

    /// Le serveur est-il sur ce Mac (127.0.0.1, localhost, ::1) ?
    public var hoteLocal: Bool { ["127.0.0.1", "localhost", "::1", "[::1]"].contains(base.host ?? "") }
    /// Destinataire réel : le fournisseur déclaré, ou l'hôte si un profil « local » pointe ailleurs que sur le
    /// Mac (jamais considéré comme local : la politique s'applique).
    public var destinataire: String? { fournisseur ?? (hoteLocal ? nil : (base.host ?? "inconnu")) }
    public var payant: Bool { destinataire != nil }

    // MARK: préréglages (adresses officielles ; modèles et tarifs à choisir par l'utilisateur)

    private static func compatible(_ cle: String, _ nom: String, _ fournisseur: String?, _ base: String, _ modele: String,
                                   coffre: String?, usage: Bool = true, active: Bool = false) -> ProfilAPI {
        ProfilAPI(identifiant: "\(cle):\(modele)", nomAffiche: "\(nom) (\(modele))", fournisseur: fournisseur, format: .openAI,
                  base: URL(string: base)!, modele: modele, compteCoffre: coffre, active: active, usageDansFlux: usage)
    }
    public static func openAI(_ m: String) -> ProfilAPI { compatible("openai", "OpenAI", "openai", "https://api.openai.com/v1", m, coffre: "openai") }
    public static func mistral(_ m: String) -> ProfilAPI { compatible("mistral", "Mistral", "mistral", "https://api.mistral.ai/v1", m, coffre: "mistral", usage: false) }
    public static func grok(_ m: String) -> ProfilAPI { compatible("grok", "xAI Grok", "grok", "https://api.x.ai/v1", m, coffre: "xai") }
    public static func deepSeek(_ m: String) -> ProfilAPI { compatible("deepseek", "DeepSeek", "deepseek", "https://api.deepseek.com/v1", m, coffre: "deepseek") }
    public static func groq(_ m: String) -> ProfilAPI { compatible("groq", "Groq", "groq", "https://api.groq.com/openai/v1", m, coffre: "groq", usage: false) }
    public static func openRouter(_ m: String) -> ProfilAPI { compatible("openrouter", "OpenRouter", "openrouter", "https://openrouter.ai/api/v1", m, coffre: "openrouter") }
    /// Perplexity Sonar (chat/completions compatible OpenAI) : recherche web intégrée, pas d'outils personnalisés
    /// (docs.perplexity.ai) : il répond, il n'agit pas sur le Mac.
    public static func perplexity(_ m: String) -> ProfilAPI {
        var p = compatible("perplexity", "Perplexity", "perplexity", "https://api.perplexity.ai", m, coffre: "perplexity", usage: false)
        p.outils = false
        return p
    }
    /// Modèles locaux : gratuits, rien ne quitte le Mac ; utilisables dès que le serveur répond.
    public static func ollama(_ m: String) -> ProfilAPI { compatible("ollama", "Ollama", nil, "http://127.0.0.1:11434/v1", m, coffre: nil, active: true) }
    public static func lmStudio(_ m: String) -> ProfilAPI { compatible("lmstudio", "LM Studio", nil, "http://127.0.0.1:1234/v1", m, coffre: nil, active: true) }
    public static func llamaCpp(_ m: String, port: Int = 8080) -> ProfilAPI {
        compatible("llamacpp", "llama.cpp", nil, "http://127.0.0.1:\(port)/v1", m, coffre: nil, usage: false, active: true)
    }
    public static func anthropic(_ m: String) -> ProfilAPI {
        ProfilAPI(identifiant: "anthropic-api:\(m)", nomAffiche: "Claude API (\(m))", fournisseur: "anthropic", format: .anthropic,
                  base: URL(string: "https://api.anthropic.com/v1")!, modele: m, compteCoffre: "anthropic", images: true)
    }
    public static func gemini(_ m: String) -> ProfilAPI {
        ProfilAPI(identifiant: "gemini-api:\(m)", nomAffiche: "Gemini API (\(m))", fournisseur: "google", format: .gemini,
                  base: URL(string: "https://generativelanguage.googleapis.com/v1beta")!, modele: m, compteCoffre: "gemini", images: true)
    }
}

// MARK: - historique neutre

public enum PartieNeutre: Sendable, Equatable {
    case texte(String)
    case image(Data)
    case appel(id: String, nom: String, arguments: String)
    case resultat(id: String, nom: String, blocs: [Bloc], erreur: Bool)
}

public struct MessageNeutre: Sendable, Equatable {
    public enum Role: String, Sendable { case utilisateur, assistant }
    public var role: Role
    public var parties: [PartieNeutre]
    /// Contenu d'origine du fournisseur à renvoyer tel quel (signatures de pensée Gemini…).
    public var brut: JSON?
    public init(_ role: Role, _ parties: [PartieNeutre], brut: JSON? = nil) { self.role = role; self.parties = parties; self.brut = brut }
}

public struct AppelModele: Sendable, Equatable {
    public var id: String, nom: String, arguments: String
}

public struct ReponseModele: Sendable, Equatable {
    public var texte = ""
    public var appels: [AppelModele] = []
    public var entree = 0, sortie = 0
    public var brut: JSON?
    public init() {}
}

protocol FormatAPI: Sendable {
    func requete(_ p: ProfilAPI, systeme: String, historique: [MessageNeutre], outils: [DefinitionOutil], cle: String?) throws -> RequeteAPI
    func lire(_ flux: FluxHTTP) async throws -> ReponseModele
}

func schema(_ d: DefinitionOutil) -> JSON {
    (try? JSON.lire(d.schemaJSON)) ?? ["type": "object", "properties": .objet([:])]
}

// MARK: - le cerveau

public actor CerveauAPI: Cerveau {
    public nonisolated let profil: ProfilAPI
    public nonisolated var identifiant: String { profil.identifiant }
    public nonisolated var nomAffiche: String { profil.nomAffiche }
    public nonisolated var fournisseurDistant: String? { profil.destinataire }
    public nonisolated var prend_images: Bool { profil.images }

    public static let MAX_ETAPES = 150
    let transport: TransportHTTP
    let coffre: Coffre
    let budget: Budget?
    let consignes: String
    let inactivite: TimeInterval
    let format: FormatAPI

    public private(set) var historique: [MessageNeutre] = []
    /// Dépense de cette conversation (dollars US), à afficher.
    public private(set) var depense: Double = 0
    private var interrompu = false
    private var precisions: [String] = []
    private var enCours: Task<ReponseModele, Error>?
    private var dernierEchange = Date.distantPast

    public init(profil: ProfilAPI, transport: TransportHTTP = TransportURLSession(), coffre: Coffre, budget: Budget? = nil,
                consignes: String = "", inactivite: TimeInterval = 600) {
        self.profil = profil; self.transport = transport; self.coffre = coffre; self.budget = budget
        self.consignes = consignes; self.inactivite = inactivite
        switch profil.format {
        case .openAI: format = FormatOpenAI()
        case .anthropic: format = FormatAnthropic()
        case .gemini: format = FormatGemini()
        }
    }

    /// Pourquoi ce cerveau n'est pas utilisable, ou nil. Aucune requête vers un fournisseur distant ici.
    public func empechement() async -> String? {
        if !profil.active { return "\(profil.nomAffiche) est désactivé (API payante : à activer dans les réglages)." }
        if let c = profil.compteCoffre, (coffre.lire(c) ?? "").isEmpty { return "Aucune clé pour \(profil.nomAffiche) dans le trousseau." }
        if profil.payant && profil.tarif == nil { return "Tarif de \(profil.nomAffiche) inconnu : le plafond de dépense ne peut pas être tenu." }
        if !profil.payant {
            // serveur local : on vérifie qu'il répond (127.0.0.1 uniquement)
            let u = profil.base.appendingPathComponent("models")
            guard let f = try? await transport.envoyer(RequeteAPI(url: u, methode: "GET")), f.statut == 200 else {
                return "\(profil.nomAffiche) ne répond pas sur \(profil.base.host ?? "")\(profil.base.port.map { ":\($0)" } ?? "")."
            }
            _ = try? await f.corps()
        }
        return nil
    }

    public func disponible() async -> Bool { await empechement() == nil }

    public func tour(_ message: [Bloc], outils: Outils, surTexte: @escaping @Sendable (String) -> Void) async throws -> String {
        if let r = await empechementSansReseau() { throw ErreurCerveau(.indisponible, r) }
        if Date().timeIntervalSince(dernierEchange) > inactivite { historique = [] }
        let cle = profil.compteCoffre.flatMap { coffre.lire($0) }
        interrompu = false
        historique.append(MessageNeutre(.utilisateur, message.map(partie)))
        defer { dernierEchange = Date() }
        for _ in 0..<Self.MAX_ETAPES {
            if interrompu { interrompu = false; return "" }
            injecterPrecisions()
            if profil.payant { try await budget?.verifier() }
            let q = try format.requete(profil, systeme: consignes, historique: historique, outils: profil.outils ? outils.definitions : [], cle: cle)
            let tache = Task { [transport, format, profil] () throws -> ReponseModele in
                let flux = try await transport.envoyer(q)
                guard flux.statut == 200 else {
                    let corps = (try? await flux.corps()) ?? ""
                    throw ErreurAPI.statut(flux.statut, extraitErreur(corps, secrets: cle.map { [$0] } ?? []), profil.nomAffiche)
                }
                return try await format.lire(flux)
            }
            enCours = tache
            let r: ReponseModele
            do { r = try await tache.value } catch {
                enCours = nil
                if interrompu || error is CancellationError { interrompu = false; return "" }
                throw convertir(error, secrets: cle.map { [$0] } ?? [])
            }
            enCours = nil
            if let t = profil.tarif {
                let c = t.cout(entree: r.entree, sortie: r.sortie)
                depense += c
                await budget?.ajouter(c)
            }
            var parties: [PartieNeutre] = r.texte.isEmpty ? [] : [.texte(r.texte)]
            parties += r.appels.map { .appel(id: $0.id, nom: $0.nom, arguments: $0.arguments) }
            historique.append(MessageNeutre(.assistant, parties, brut: r.brut))
            if r.appels.isEmpty { return r.texte.trimmingCharacters(in: .whitespacesAndNewlines) }
            let t = r.texte.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { surTexte(t) }
            var resultats: [PartieNeutre] = []
            for a in r.appels {
                if interrompu { resultats.append(.resultat(id: a.id, nom: a.nom, blocs: [.texte("Arrêté par l'utilisateur.")], erreur: true)); continue }
                do {
                    let blocs = try await outils.appeler(a.nom, argumentsJSON: a.arguments.isEmpty ? "{}" : a.arguments)
                    resultats.append(.resultat(id: a.id, nom: a.nom, blocs: blocs.map(filtrerImage), erreur: false))
                } catch {
                    resultats.append(.resultat(id: a.id, nom: a.nom, blocs: [.texte("Erreur : \(masquerSecrets(String(describing: error)))")], erreur: true))
                }
            }
            historique.append(MessageNeutre(.utilisateur, resultats))
        }
        throw ErreurCerveau(.fournisseur, "Limite de \(Self.MAX_ETAPES) étapes atteinte.")
    }

    private func empechementSansReseau() async -> String? {
        if !profil.active { return "\(profil.nomAffiche) est désactivé (API payante : à activer dans les réglages)." }
        if let c = profil.compteCoffre, (coffre.lire(c) ?? "").isEmpty { return "Aucune clé pour \(profil.nomAffiche) dans le trousseau." }
        if profil.payant && profil.tarif == nil { return "Tarif de \(profil.nomAffiche) inconnu : le plafond de dépense ne peut pas être tenu." }
        return nil
    }

    private func partie(_ b: Bloc) -> PartieNeutre {
        switch filtrerImage(b) {
        case .texte(let t): return .texte(t)
        case .image(let d): return .image(d)
        }
    }

    private func filtrerImage(_ b: Bloc) -> Bloc {
        if case .image = b, !profil.images { return .texte("[image non transmise : ce modèle ne lit pas les images]") }
        return b
    }

    private func injecterPrecisions() {
        guard !precisions.isEmpty else { return }
        let t = precisions.map { "[Correction de l'utilisateur] " + $0 }.joined(separator: "\n")
        precisions = []
        if let i = historique.indices.last, historique[i].role == .utilisateur { historique[i].parties.append(.texte(t)) }
        else { historique.append(MessageNeutre(.utilisateur, [.texte(t)])) }
    }

    private func convertir(_ e: Error, secrets: [String]) -> ErreurCerveau {
        switch e {
        case let e as ErreurCerveau: return ErreurCerveau(e.sorte, e.message, secrets: secrets)
        case ErreurAPI.statut(let s, let m, let nom):
            switch s {
            case 401, 403: return ErreurCerveau(.nonConnecte, "\(nom) refuse la clé (HTTP \(s)) : vérifie-la dans les réglages.", secrets: secrets)
            case 402: return ErreurCerveau(.budget, "\(nom) : crédit épuisé chez le fournisseur (HTTP 402).", secrets: secrets)
            case 429: return ErreurCerveau(.fournisseur, "\(nom) limite les requêtes (HTTP 429) : réessaie dans un moment. \(m)", secrets: secrets)
            default: return ErreurCerveau(.fournisseur, "\(nom) : erreur HTTP \(s). \(m)", secrets: secrets)
            }
        default: return ErreurCerveau(.reseau, "Connexion au fournisseur impossible : \(e.localizedDescription)", secrets: secrets)
        }
    }

    public func preciser(_ texte: String) async { precisions.append(texte) }

    public func interrompre() async {
        interrompu = true
        enCours?.cancel()
    }

    public func fermer() async {
        enCours?.cancel()
        historique = []
        precisions = []
    }
}

enum ErreurAPI: Error { case statut(Int, String, String) }
