import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

// Modèle d'Apple sur le Mac (framework FoundationModels) : Mac à puce Apple, macOS 26 ou plus, Apple
// Intelligence activée. Rien ne quitte le Mac. Rôle : intention, résumé, reformulation, réponses courtes
// (petit modèle, contexte court) ; les tâches longues vont à un autre cerveau.
// Sur Mac Intel ou sans le framework : indisponible, avec la raison exacte.
//
// API vérifiée sur developer.apple.com (pages .md, décembre 2026) :
//   SystemLanguageModel.default.availability : .available | .unavailable(.deviceNotEligible |
//     .appleIntelligenceNotEnabled | .modelNotReady)
//   LanguageModelSession(model:tools:instructions:) — `instructions` est un @InstructionsBuilder
//   respond(options:prompt:) — `prompt` est un @PromptBuilder, rend Response<String> (.content)
//   Tool : name, description, parameters (GenerationSchema), call(arguments:) async throws
//   GenerationSchema(root:dependencies:) throws ; DynamicGenerationSchema(name:description:properties:),
//     (arrayOf:minimumElements:maximumElements:), (type:guides:) ; Property(name:description:schema:isOptional:)
//   GeneratedContent : ConvertibleFromGeneratedContent, `jsonString`
// Le code Apple n'est compilé que si le SDK contient FoundationModels (Xcode 26+) et n'est exécuté que sur
// macOS 26+ (`@available`). Il n'a pas pu être compilé dans l'atelier Linux : à vérifier au premier essai Mac.

/// Une session Apple rangée sans dépendre du type (indisponible avant macOS 26).
final class BoiteSessionApple: @unchecked Sendable {
    let valeur: Any
    let outils: ObjectIdentifier?
    init(_ v: Any, outils: ObjectIdentifier?) { valeur = v; self.outils = outils }
}

public actor CerveauApple: Cerveau {
    public nonisolated let identifiant = "apple"
    public nonisolated let nomAffiche = "Apple Intelligence (sur le Mac)"
    public nonisolated let fournisseurDistant: String? = nil
    public nonisolated let prend_images = false

    let consignes: String
    private var session: BoiteSessionApple?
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
        return (false, "Apple Intelligence n'est pas disponible ici : il faut un Mac à puce Apple sous macOS 26 (sur Mac Intel, jamais). Sur Mac Intel, l'IA d'Apple passe par l'iPhone.")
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
        return try await repondre(texte, outils: outils)
    }

    /// Texte court sans outils (intention, résumé, reformulation) : nouvelle session à chaque fois.
    public func texteCourt(_ consigne: String, instructions: String) async throws -> String {
        let (ok, raison) = Self.disponibilite()
        guard ok else { throw ErreurCerveau(.indisponible, raison) }
        #if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, *) {
            let consignesTexte = instructions
            let s = LanguageModelSession(model: SystemLanguageModel.default, tools: []) { consignesTexte }
            do {
                let r = try await s.respond(options: GenerationOptions()) { consigne }
                return r.content.trimmingCharacters(in: .whitespacesAndNewlines)
            } catch {
                throw ErreurCerveau(.fournisseur, "Apple Intelligence : " + masquerSecrets(error.localizedDescription))
            }
        }
        #endif
        throw ErreurCerveau(.indisponible, raison)
    }

    private func repondre(_ texte: String, outils: Outils) async throws -> String {
        interrompu = false
        #if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, *) {
            let s = try sessionPour(outils)
            let t = Task { () throws -> String in
                let r = try await s.respond(options: GenerationOptions()) { texte }
                return r.content
            }
            enCours = t
            defer { enCours = nil }
            do {
                return try await t.value.trimmingCharacters(in: .whitespacesAndNewlines)
            } catch {
                if interrompu || error is CancellationError { interrompu = false; return "" }
                if error is LanguageModelSession.GenerationError {
                    session = nil       // contexte plein, garde-fou…: la conversation repart de zéro au tour suivant
                }
                throw ErreurCerveau(.fournisseur, "Apple Intelligence : " + masquerSecrets(error.localizedDescription))
            }
        }
        #endif
        throw ErreurCerveau(.indisponible, Self.disponibilite().raison)
    }

    #if canImport(FoundationModels)
    @available(macOS 26.0, iOS 26.0, *)
    private func sessionPour(_ outils: Outils) throws -> LanguageModelSession {
        if let b = session, b.outils == ObjectIdentifier(outils), let s = b.valeur as? LanguageModelSession { return s }
        let liste: [any Tool] = try outils.definitions.map { try OutilOrsoApple($0, outils: outils) }
        let consignesTexte = consignes
        let s = LanguageModelSession(model: SystemLanguageModel.default, tools: liste) { consignesTexte }
        session = BoiteSessionApple(s, outils: ObjectIdentifier(outils))
        return s
    }
    #endif

    public func preciser(_ texte: String) async { precisions.append(texte) }
    public func interrompre() async { interrompu = true; enCours?.cancel() }
    public func fermer() async { enCours?.cancel(); session = nil; precisions = [] }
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
