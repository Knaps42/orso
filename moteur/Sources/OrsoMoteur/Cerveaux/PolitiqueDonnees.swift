import Foundation

// Contrat minimal entre les cerveaux et la politique de confidentialité.
// La VRAIE politique (modes Local strict / au cas par cas / Cloud autorisé, accords, délégations) est
// portée par Agent/ (`Politique`). Ici, seulement ce dont le routeur et les cerveaux ont besoin pour
// refuser AVANT toute émission. Les valeurs brutes reprennent celles d'Agent/ (« D0 »… « secret »), donc
// l'adaptateur est immédiat.

/// Classe des données envoyées (cahier privacy-first).
public enum NiveauDonnees: String, Sendable, Hashable, CaseIterable, Codable {
    case d0 = "D0", d1 = "D1", d2 = "D2", d3 = "D3", secret = "secret"
}

/// Une demande de transfert vers un fournisseur.
public struct DemandeDonnees: Sendable, Equatable {
    /// Clé du fournisseur réel (« anthropic », « openai », « google », « grok », « mistral »…), ou nil si local.
    public var fournisseur: String?
    public var niveaux: Set<NiveauDonnees>
    public var finalite: String
    public var tache: String?
    public init(fournisseur: String?, niveaux: Set<NiveauDonnees>, finalite: String, tache: String? = nil) {
        self.fournisseur = fournisseur; self.niveaux = niveaux; self.finalite = finalite; self.tache = tache
    }
    public var distante: Bool { fournisseur != nil }
}

public enum DecisionDonnees: Sendable, Equatable {
    case autoriser
    case refuser(String)
    /// Accord explicite de l'utilisateur requis (cloud au cas par cas, captures…).
    case confirmer(String)
    public var raison: String {
        switch self {
        case .autoriser: return "autorisé"
        case .refuser(let r), .confirmer(let r): return r
        }
    }
}

/// La politique telle que la voient les cerveaux. Implémentée par Agent/ (vraie politique) ; un faux en test.
public protocol PolitiqueDonnees: Sendable {
    func decider(_ demande: DemandeDonnees) async -> DecisionDonnees
}

/// Politique par défaut quand rien n'est fourni : Local strict. Le local passe, tout le distant est refusé,
/// les secrets ne sortent jamais.
public struct PolitiqueLocaleStricte: PolitiqueDonnees {
    public init() {}
    public func decider(_ d: DemandeDonnees) async -> DecisionDonnees {
        if d.niveaux.contains(.secret) && d.distante { return .refuser("les secrets ne sortent jamais du Mac") }
        guard d.distante else { return .autoriser }
        return .refuser("mode Local strict : aucun envoi vers un service distant")
    }
}

/// Un cerveau distant gardé par la politique : chaque tour est vérifié AVANT d'atteindre le vrai cerveau
/// (aucun processus lancé, aucune requête émise si la réponse n'est pas « autoriser »).
public actor CerveauGarde: Cerveau {
    public nonisolated let identifiant: String
    public nonisolated let nomAffiche: String
    public nonisolated let fournisseurDistant: String?
    public nonisolated let prend_images: Bool
    let interne: Cerveau
    let politique: PolitiqueDonnees
    let tache: String?
    /// Appelé quand la politique exige un accord : renvoie vrai seulement si l'utilisateur a dit oui.
    let demanderAccord: (@Sendable (String) async -> Bool)?
    /// L'appelant obtient lui-même l'accord avant chaque tour (Pilote d'Agent/) : « accord requis » passe.
    let confirmationParAppelant: Bool
    private var accorde: Set<NiveauDonnees>

    public init(_ interne: Cerveau, politique: PolitiqueDonnees, tache: String? = nil,
                demanderAccord: (@Sendable (String) async -> Bool)? = nil,
                accordeDejaPour: Set<NiveauDonnees> = [], confirmationParAppelant: Bool = false) {
        self.interne = interne; self.politique = politique; self.tache = tache; self.demanderAccord = demanderAccord
        self.accorde = accordeDejaPour; self.confirmationParAppelant = confirmationParAppelant
        identifiant = interne.identifiant; nomAffiche = interne.nomAffiche
        fournisseurDistant = interne.fournisseurDistant; prend_images = interne.prend_images
    }

    public func disponible() async -> Bool { await interne.disponible() }

    public func tour(_ message: [Bloc], outils: Outils, surTexte: @escaping @Sendable (String) -> Void) async throws -> String {
        var niveaux = niveauxDonnees(de: message)
        if niveaux.contains(.d3) && !prend_images {
            throw ErreurCerveau(.configuration, "\(nomAffiche) ne lit pas les images. Rien n'a été envoyé.")
        }
        if niveaux.isSubset(of: accorde) { niveaux = [] }
        if !niveaux.isEmpty {
            let d = await politique.decider(DemandeDonnees(fournisseur: fournisseurDistant, niveaux: niveaux,
                                                           finalite: "tâche menée par \(nomAffiche)", tache: tache))
            switch d {
            case .autoriser: break
            case .refuser(let r):
                throw ErreurCerveau(.confidentialite, "Confidentialité : \(r). Rien n'a été envoyé.")
            case .confirmer where confirmationParAppelant: break
            case .confirmer(let r):
                guard let demander = demanderAccord, await demander("\(r) (\(nomAffiche))") else {
                    throw ErreurCerveau(.confidentialite, "Confidentialité : \(r). Rien n'a été envoyé.")
                }
                accorde.formUnion(niveaux)       // accord valable pour cette tâche seulement (ce garde)
            }
        }
        return try await interne.tour(message, outils: outils, surTexte: surTexte)
    }

    public func preciser(_ texte: String) async {
        // une précision est un texte personnel (D2) : seulement si D2 a déjà été autorisé pour ce cerveau
        if fournisseurDistant != nil, !accorde.contains(.d2) {
            let d = await politique.decider(DemandeDonnees(fournisseur: fournisseurDistant, niveaux: [.d1, .d2],
                                                           finalite: "précision pendant une tâche", tache: tache))
            switch d {
            case .autoriser: break
            case .confirmer where confirmationParAppelant: break
            default: return             // précision non transmise : pas d'accord pour du texte personnel
            }
        }
        await interne.preciser(texte)
    }
    public func interrompre() async { await interne.interrompre() }
    public func fermer() async { await interne.fermer() }
}

extension CerveauGarde: CerveauPrechauffable {
    /// Démarre le cerveau gardé s'il sait le faire (rien n'est envoyé : aucune donnée, la politique n'a rien à décider).
    public func prechauffer() async { await (interne as? CerveauPrechauffable)?.prechauffer() }
}
