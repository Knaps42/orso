import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Modèle d'Apple sur l'appareil (framework FoundationModels) : Mac Apple Silicon, macOS 26, Apple
/// Intelligence activée. Rien ne quitte le Mac. Rôle : comprendre une phrase, répondre court, décider vite
/// (petit modèle, contexte court) ; les tâches longues vont à un autre cerveau.
/// Sur Mac Intel ou sans le framework : indisponible, avec la raison exacte.
public actor CerveauApple: Cerveau {
    public nonisolated let identifiant = "apple"
    public nonisolated let nomAffiche = "Apple Intelligence (sur le Mac)"
    public nonisolated let fournisseurDistant: String? = nil
    public nonisolated let prend_images = false

    let consignes: String
    private var session: Any?
    private var outilsSession: ObjectIdentifier?
    private var enCours: Task<String, Error>?
    private var precisions: [String] = []
    private var interrompu = false

    public init(consignes: String = "Tu es Orso, l'assistant de ce Mac. Réponds en français, en une phrase courte. Utilise les outils pour agir.") {
        self.consignes = consignes
    }

    /// Disponibilité réelle selon `SystemLanguageModel.default.availability`, avec la raison.
    public nonisolated static func disponibilite() -> (ok: Bool, raison: String) {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return (true, "Apple Intelligence est prête sur ce Mac.")
            case .unavailable(let r):
                switch r {
                case .deviceNotEligible: return (false, "Ce Mac ne prend pas en charge Apple Intelligence (il faut une puce Apple).")
                case .appleIntelligenceNotEnabled: return (false, "Apple Intelligence est désactivée : active-la dans Réglages Système > Apple Intelligence et Siri.")
                case .modelNotReady: return (false, "Le modèle d'Apple n'est pas encore prêt (téléchargement en cours).")
                @unknown default: return (false, "Apple Intelligence est indisponible pour une raison inconnue.")
                }
            }
        }
        return (false, "Apple Intelligence demande macOS 26 ou plus récent.")
        #else
        return (false, "Apple Intelligence n'est pas disponible ici : il faut un Mac à puce Apple sous macOS 26 (sur Mac Intel, jamais).")
        #endif
    }

    public func disponible() async -> Bool { Self.disponibilite().ok }

    public func tour(_ message: [Bloc], outils: Outils, surTexte: @escaping @Sendable (String) -> Void) async throws -> String {
        let (ok, raison) = Self.disponibilite()
        guard ok else { throw ErreurCerveau(.indisponible, raison) }
        var texte = message.compactMap { if case .texte(let t) = $0 { return t }; return nil }.joined(separator: "\n\n")
        if !precisions.isEmpty {
            texte += "\n" + precisions.map { "[Correction de l'utilisateur] " + $0 }.joined(separator: "\n")
            precisions = []
        }
        interrompu = false
        #if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, *) {
            let s = try sessionPour(outils)
            let t = Task { try await s.respond(to: texte).content }
            enCours = t
            defer { enCours = nil }
            do {
                return try await t.value.trimmingCharacters(in: .whitespacesAndNewlines)
            } catch {
                if interrompu || error is CancellationError { interrompu = false; return "" }
                if let e = error as? LanguageModelSession.GenerationError, case .exceededContextWindowSize = e {
                    session = nil       // contexte plein : la conversation repart de zéro
                    throw ErreurCerveau(.fournisseur, "Apple Intelligence : conversation trop longue pour le modèle local ; je repars de zéro.")
                }
                throw ErreurCerveau(.fournisseur, "Apple Intelligence : " + masquerSecrets(error.localizedDescription))
            }
        }
        #endif
        throw ErreurCerveau(.indisponible, raison)
    }

    #if canImport(FoundationModels)
    @available(macOS 26.0, iOS 26.0, *)
    private func sessionPour(_ outils: Outils) throws -> LanguageModelSession {
        if let s = session as? LanguageModelSession, outilsSession == ObjectIdentifier(outils) { return s }
        let liste: [any Tool] = try outils.definitions.map { try OutilOrsoApple($0, outils: outils) }
        let s = LanguageModelSession(model: SystemLanguageModel.default, tools: liste, instructions: consignes)
        session = s
        outilsSession = ObjectIdentifier(outils)
        return s
    }
    #endif

    public func preciser(_ texte: String) async { precisions.append(texte) }
    public func interrompre() async { interrompu = true; enCours?.cancel() }
    public func fermer() async { enCours?.cancel(); session = nil; outilsSession = nil; precisions = [] }
}

#if canImport(FoundationModels)
/// Un outil d'Orso présenté au modèle d'Apple. Arguments dynamiques (`GeneratedContent`), schéma converti
/// depuis le schéma JSON de l'outil ; le résultat texte est rendu au modèle (les images sont écartées).
@available(macOS 26.0, iOS 26.0, *)
struct OutilOrsoApple: Tool {
    typealias Arguments = GeneratedContent
    typealias Output = String

    let name: String
    let description: String
    let parameters: GenerationSchema
    let outils: Outils

    init(_ d: DefinitionOutil, outils: Outils) throws {
        name = d.nom
        description = d.description
        self.outils = outils
        let s = (try? JSON.lire(d.schemaJSON)) ?? ["type": "object", "properties": .objet([:])]
        parameters = try GenerationSchema(root: Self.dynamique(s, nom: d.nom), dependencies: [])
    }

    func call(arguments: GeneratedContent) async throws -> String {
        let blocs = try await outils.appeler(name, argumentsJSON: arguments.jsonString)
        let t = blocs.compactMap { if case .texte(let s) = $0 { return s }; return nil }.joined(separator: "\n")
        return t.isEmpty ? "(fait)" : t
    }

    static func dynamique(_ s: JSON, nom: String) -> DynamicGenerationSchema {
        switch s["type"]?.chaine {
        case "object":
            let requis = Set((s["required"]?.liste ?? []).compactMap(\.chaine))
            let props = (s["properties"]?.dictionnaire ?? [:]).sorted { $0.key < $1.key }.map { (k, v) -> DynamicGenerationSchema.Property in
                var desc = v["description"]?.chaine
                if let e = v["enum"]?.liste?.compactMap(\.chaine), !e.isEmpty {
                    desc = (desc.map { $0 + " " } ?? "") + "(valeurs : " + e.joined(separator: ", ") + ")"
                }
                return DynamicGenerationSchema.Property(name: k, description: desc, schema: dynamique(v, nom: nom + "_" + k),
                                                        isOptional: !requis.contains(k))
            }
            return DynamicGenerationSchema(name: nom, description: s["description"]?.chaine, properties: props)
        case "array":
            return DynamicGenerationSchema(arrayOf: dynamique(s["items"] ?? ["type": "string"], nom: nom + "_element"),
                                           minimumElements: s["minItems"]?.entier, maximumElements: s["maxItems"]?.entier)
        case "integer": return DynamicGenerationSchema(type: Int.self, guides: [])
        case "number": return DynamicGenerationSchema(type: Double.self, guides: [])
        case "boolean": return DynamicGenerationSchema(type: Bool.self, guides: [])
        default: return DynamicGenerationSchema(type: String.self, guides: [])
        }
    }
}
#endif
