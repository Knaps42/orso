import Foundation

// Choix d'un cerveau par tâche. Ordre des critères :
//   1. confidentialité : FILTRE bloquant, appliqué avant tout le reste (un fournisseur refusé n'est même
//      pas sondé : aucun processus lancé, aucune requête émise) ;
//   2. besoin de la tâche (images) ;
//   3. disponibilité réelle (installé, connecté, clé présente, serveur local qui répond) ;
//   4. ordre préféré de l'utilisateur, puis local d'abord, puis coût, puis vitesse (tâche courte).
// Aucun repli distant silencieux : un cerveau distant pris à la place d'un cerveau mieux classé doit être
// lui-même autorisé par la politique, et le repli est annoncé.
// (Nommé RouteurCerveaux : `Routeur` est déjà le routeur HTTP de Serveur/.)

public enum CoutCerveau: Int, Sendable, Comparable {
    case gratuit = 0, abonnement = 1, payant = 2
    public static func < (a: CoutCerveau, b: CoutCerveau) -> Bool { a.rawValue < b.rawValue }
}
public enum VitesseCerveau: Int, Sendable, Comparable {
    case rapide = 0, moyenne = 1, lente = 2
    public static func < (a: VitesseCerveau, b: VitesseCerveau) -> Bool { a.rawValue < b.rawValue }
}

public struct EntreeRouteur: Sendable {
    public var cerveau: Cerveau
    public var cout: CoutCerveau
    public var vitesse: VitesseCerveau
    /// Peut mener une tâche longue à plusieurs étapes (faux pour le petit modèle d'Apple).
    public var tachesLongues: Bool
    public init(_ cerveau: Cerveau, cout: CoutCerveau, vitesse: VitesseCerveau = .moyenne, tachesLongues: Bool = true) {
        self.cerveau = cerveau; self.cout = cout; self.vitesse = vitesse; self.tachesLongues = tachesLongues
    }
}

public struct BesoinTache: Sendable, Equatable {
    public var tache: String?
    public var niveaux: Set<NiveauDonnees>
    public var images: Bool
    /// Demande courte (question simple, décision rapide) : la vitesse compte avant le coût.
    public var courte: Bool
    public init(tache: String? = nil, niveaux: Set<NiveauDonnees> = [.d1, .d2], images: Bool = false, courte: Bool = false) {
        self.tache = tache; self.niveaux = niveaux; self.images = images; self.courte = courte
    }
}

public struct ChoixCerveau: Sendable {
    /// Le cerveau choisi, déjà placé derrière la politique (`CerveauGarde`).
    public var cerveau: Cerveau
    /// Un cerveau mieux classé a été écarté.
    public var repli: Bool
    /// Pourquoi les autres ont été écartés (sans contenu privé).
    public var ecartes: [String]
}

public struct EtatCerveau: Sendable, Equatable {
    public var identifiant: String, nom: String
    public var destinataire: String       // « reste sur le Mac » ou le fournisseur réel
    public var autorise: String           // décision de la politique pour du texte (D1, D2)
    public var disponible: Bool
}

public actor RouteurCerveaux {
    var entrees: [EntreeRouteur]
    var ordre: [String]
    let politique: PolitiqueDonnees
    let demanderAccord: (@Sendable (String) async -> Bool)?
    let annoncer: (@Sendable (String) -> Void)?
    /// Vrai quand l'appelant (le Pilote d'Agent/) obtient lui-même l'accord de l'utilisateur avant chaque
    /// tour : un « accord requis » n'écarte alors pas le cerveau. Un refus l'écarte toujours.
    let confirmationParAppelant: Bool

    public init(_ entrees: [EntreeRouteur], ordre: [String] = [], politique: PolitiqueDonnees = PolitiqueLocaleStricte(),
                demanderAccord: (@Sendable (String) async -> Bool)? = nil, annoncer: (@Sendable (String) -> Void)? = nil,
                confirmationParAppelant: Bool = false) {
        self.entrees = entrees; self.ordre = ordre; self.politique = politique
        self.demanderAccord = demanderAccord; self.annoncer = annoncer; self.confirmationParAppelant = confirmationParAppelant
    }

    public func changerOrdre(_ o: [String]) { ordre = o }
    public func ajouter(_ e: EntreeRouteur) { entrees.removeAll { $0.cerveau.identifiant == e.cerveau.identifiant }; entrees.append(e) }

    func classement(_ b: BesoinTache) -> [EntreeRouteur] {
        func rang(_ e: EntreeRouteur) -> [Int] {
            let pref = ordre.firstIndex(of: e.cerveau.identifiant) ?? Int.max / 2
            let distant = e.cerveau.fournisseurDistant == nil ? 0 : 1
            let longue = (!b.courte && !e.tachesLongues) ? 1 : 0
            return b.courte ? [pref, distant, e.vitesse.rawValue, e.cout.rawValue]
                            : [pref, longue, distant, e.cout.rawValue, e.vitesse.rawValue]
        }
        return entrees.enumerated().sorted { a, c in
            let (ra, rc) = (rang(a.element), rang(c.element))
            return ra == rc ? a.offset < c.offset : ra.lexicographicallyPrecedes(rc)
        }.map(\.element)
    }

    public func choisir(_ b: BesoinTache) async throws -> ChoixCerveau {
        var ecartes: [String] = []
        for e in classement(b) {
            let c = e.cerveau
            if b.images && !c.prend_images { ecartes.append("\(c.nomAffiche) : ne lit pas les images"); continue }
            let niveaux = b.niveaux.union(b.images ? [.d3] : [])
            let d = await politique.decider(DemandeDonnees(fournisseur: c.fournisseurDistant, niveaux: niveaux,
                                                           finalite: "choix du cerveau", tache: b.tache))
            if case .refuser(let r) = d { ecartes.append("\(c.nomAffiche) : \(r)"); continue }
            guard await c.disponible() else { ecartes.append("\(c.nomAffiche) : indisponible"); continue }
            var accorde: Set<NiveauDonnees> = []
            if case .confirmer(let r) = d, !confirmationParAppelant {
                guard let demander = demanderAccord, await demander("\(r) (\(c.nomAffiche))") else {
                    ecartes.append("\(c.nomAffiche) : accord non donné"); continue
                }
                accorde = niveaux
            }
            let repli = !ecartes.isEmpty
            if repli, c.fournisseurDistant != nil {
                annoncer?("J'utilise \(c.nomAffiche) : les cerveaux préférés ne sont pas utilisables pour cette tâche.")
            }
            let garde = CerveauGarde(c, politique: politique, tache: b.tache, demanderAccord: demanderAccord,
                                     accordeDejaPour: accorde, confirmationParAppelant: confirmationParAppelant)
            return ChoixCerveau(cerveau: garde, repli: repli, ecartes: ecartes)
        }
        throw ErreurCerveau(.indisponible, "Aucun cerveau utilisable pour cette tâche. " + ecartes.joined(separator: " ; ") + ".")
    }

    /// Même forme que `SourceCerveaux.cerveauPour(tache:)` d'Agent/ (le Pilote obtient lui-même les accords).
    public func cerveauPour(tache texte: String) async -> Cerveau? {
        let courte = texte.count < 80 && !texte.contains("\n")
        return try? await choisir(BesoinTache(niveaux: [.d1, .d2], courte: courte)).cerveau
    }

    /// Pour les réglages : chaque cerveau, son vrai destinataire, la décision de la politique, sa disponibilité.
    /// Un cerveau refusé par la politique n'est pas sondé.
    public func etat() async -> [EtatCerveau] {
        var r: [EtatCerveau] = []
        for e in entrees {
            let c = e.cerveau
            let d = await politique.decider(DemandeDonnees(fournisseur: c.fournisseurDistant, niveaux: [.d1, .d2], finalite: "état"))
            let dispo: Bool
            if case .refuser = d { dispo = false } else { dispo = await c.disponible() }
            r.append(EtatCerveau(identifiant: c.identifiant, nom: c.nomAffiche,
                                 destinataire: c.fournisseurDistant.map { "envoyé à \($0)" } ?? "reste sur le Mac",
                                 autorise: d.raison, disponible: dispo))
        }
        return r
    }
}
