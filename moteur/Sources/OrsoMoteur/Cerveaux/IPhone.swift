import Foundation

// IA d'Apple via l'iPhone (indispensable sur un Mac Intel, qui n'a pas Apple Intelligence).
//
// Chemin (aucun texte de la demande dans une URL) :
//   1. le Mac range la demande dans le relais et prévient les iPhone prêts : {"t":"ia"} par le WebSocket ;
//   2. la page Orso de l'iPhone (au premier plan) ouvre
//      shortcuts://x-callback-url/run-shortcut?name=OrsoIA&x-success=<page> ;
//   3. le raccourci « OrsoIA » (signé par le Mac) lit la demande : GET /ia/demande (jeton Bearer),
//      la passe à l'action « Utiliser le modèle » (Apple Intelligence sur l'appareil par défaut),
//      puis renvoie le texte : POST /ia/reponse {"id", "texte"} ; Raccourcis rouvre la page (x-success).
// Ce qui reste manuel : installer le raccourci (un bouton sur la page, puis « Ajouter »), garder la page
// ouverte au premier plan, et toucher « Ouvrir » si Safari demande d'ouvrir Raccourcis.

/// Où l'iPhone exécute le modèle (doit correspondre au raccourci installé).
public enum ModeleIPhone: String, Sendable, Codable {
    /// « Apple Intelligence on Device » : rien ne part chez Apple (le texte va seulement du Mac à TON iPhone,
    /// par le réseau privé chiffré).
    case appareil
    /// « Apple Intelligence » (Private Cloud Compute d'Apple) : distant, soumis à la politique.
    case cloud

    /// Valeur `WFLLMModel` de l'action « Utiliser le modèle » (relevée dans des raccourcis exportés ; non
    /// documentée par Apple : si iOS refuse, l'utilisateur choisit le modèle dans l'action).
    public var valeurRaccourci: String { self == .appareil ? "Apple Intelligence on Device" : "Apple Intelligence" }
    public var fournisseur: String? { self == .appareil ? nil : "apple-pcc" }
}

/// File des demandes en attente d'un iPhone. Partagée par le cerveau (Cerveaux/) et le serveur (Serveur/).
public actor RelaisIPhone {
    struct Attente {
        var texte: String
        var prise: Bool
        var suite: CheckedContinuation<String, Error>
    }
    private var attentes: [String: Attente] = [:]
    private var ordre: [String] = []
    /// Prévient les iPhone prêts (rend leur nombre). Réglé par l'assemblage du moteur.
    private var prevenir: (@Sendable () async -> Int)?
    /// Nombre d'iPhone connectés qui ont le raccourci (déclarés par la page : {"t":"ia_pret"}).
    private var prets: (@Sendable () async -> Int)?
    public private(set) var reponsesRecues = 0

    public init() {}

    public func regler(prevenir: @escaping @Sendable () async -> Int, prets: @escaping @Sendable () async -> Int) {
        self.prevenir = prevenir; self.prets = prets
    }

    public func iPhonesPrets() async -> Int { await prets?() ?? 0 }

    /// Envoie une demande et attend la réponse de l'iPhone (délai en secondes).
    public func demander(_ texte: String, delai: Double = 120) async throws -> String {
        guard let prevenir, await prevenir() > 0 else {
            throw ErreurCerveau(.indisponible, "Aucun iPhone prêt : ouvre la page Orso sur l'iPhone (raccourci « OrsoIA » installé).")
        }
        let id = jetonAleatoire(9)
        let minuterie = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delai * 1e9))
            await self?.echouer(id, ErreurCerveau(.indisponible,
                "L'iPhone n'a pas répondu : garde la page Orso ouverte au premier plan et touche « Ouvrir » si Safari le demande."))
        }
        defer { minuterie.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<String, Error>) in
                if Task.isCancelled { c.resume(throwing: CancellationError()); return }
                attentes[id] = Attente(texte: texte, prise: false, suite: c)
                ordre.append(id)
            }
        } onCancel: {
            Task { await self.echouer(id, CancellationError()) }
        }
    }

    /// GET /ia/demande : la plus ancienne demande pas encore prise (le raccourci la traite).
    public func prendre() -> (id: String, texte: String)? {
        for id in ordre {
            if var a = attentes[id], !a.prise {
                a.prise = true
                attentes[id] = a
                return (id, a.texte)
            }
        }
        return nil
    }

    /// POST /ia/reponse. Faux si l'identifiant est inconnu (déjà expiré ou faux).
    @discardableResult
    public func repondre(id: String, texte: String) -> Bool {
        guard let a = attentes.removeValue(forKey: id) else { return false }
        ordre.removeAll { $0 == id }
        reponsesRecues += 1
        a.suite.resume(returning: texte)
        return true
    }

    func echouer(_ id: String, _ e: Error) {
        guard let a = attentes.removeValue(forKey: id) else { return }
        ordre.removeAll { $0 == id }
        a.suite.resume(throwing: e)
    }

    public var enAttente: Int { attentes.count }
}

/// L'IA d'Apple de l'iPhone, vue comme un cerveau. Sans outils (le raccourci ne peut pas agir sur le Mac) :
/// réponses courtes, résumés, reformulations, intention. Petit historique gardé ici (le raccourci est sans mémoire).
public actor CerveauIPhone: Cerveau {
    public nonisolated let identifiant = "iphone-apple"
    public nonisolated let nomAffiche: String
    public nonisolated let fournisseurDistant: String?
    public nonisolated let prend_images = false

    let relais: RelaisIPhone
    let consignes: String
    let delai: Double
    private var historique: [(String, String)] = []
    private var precisions: [String] = []
    private var tache: Task<String, Error>?

    public init(relais: RelaisIPhone, modele: ModeleIPhone = .appareil, delai: Double = 120,
                consignes: String = "Tu es Orso, l'assistant de l'utilisateur. Réponds en français, en 1 à 3 phrases courtes. Tu ne peux pas agir sur l'ordinateur : si on te demande d'agir, dis-le en une phrase.") {
        self.relais = relais; self.consignes = consignes; self.delai = delai
        fournisseurDistant = modele.fournisseur
        nomAffiche = modele == .appareil ? "IA d'Apple (iPhone)" : "IA d'Apple (iPhone, Private Cloud Compute)"
    }

    public func raisonIndisponible() async -> String? {
        await relais.iPhonesPrets() > 0 ? nil
            : "Aucun iPhone prêt : installe le raccourci « OrsoIA » depuis la page Orso de l'iPhone et garde-la ouverte."
    }
    public func disponible() async -> Bool { await raisonIndisponible() == nil }

    /// Texte complet envoyé à l'iPhone : consignes, derniers échanges, demande.
    func invite(_ demande: String) -> String {
        var s = consignes + "\n\n"
        for (q, r) in historique.suffix(4) { s += "Utilisateur : \(q)\nOrso : \(r)\n" }
        return s + "Utilisateur : " + demande + "\nOrso :"
    }

    public func tour(_ message: [Bloc], outils: Outils, surTexte: @escaping @Sendable (String) -> Void) async throws -> String {
        var demande = message.compactMap { if case .texte(let t) = $0 { return t }; return nil }.joined(separator: "\n")
        if !precisions.isEmpty { demande += "\n" + precisions.joined(separator: "\n"); precisions = [] }
        let texte = String(invite(demande).suffix(12_000))
        let relais = self.relais, delai = self.delai
        let t = Task { try await relais.demander(texte, delai: delai) }
        tache = t
        defer { tache = nil }
        do {
            let r = try await t.value.trimmingCharacters(in: .whitespacesAndNewlines)
            historique.append((String(demande.prefix(500)), String(r.prefix(500))))
            if historique.count > 8 { historique.removeFirst() }
            return r
        } catch is CancellationError { return "" }
    }

    public func preciser(_ texte: String) async { precisions.append("[Correction de l'utilisateur] " + texte) }
    public func interrompre() async { tache?.cancel() }
    public func fermer() async { tache?.cancel(); historique = [] }
}
