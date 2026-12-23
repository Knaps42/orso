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
    /// Jumeau rapide pour les tâches temps réel (jeux, réflexes) : même fournisseur, modèle plus léger (Claude Code :
    /// Haiku). Démarré à la demande, gardé chaud par le Pilote tant que la conversation dure. nil : pas de jumeau.
    public var rapide: Cerveau?
    public init(_ cerveau: Cerveau, cout: CoutCerveau, vitesse: VitesseCerveau = .moyenne, tachesLongues: Bool = true,
                rapide: Cerveau? = nil) {
        self.cerveau = cerveau; self.cout = cout; self.vitesse = vitesse; self.tachesLongues = tachesLongues; self.rapide = rapide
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

/// Une ligne du menu « Cerveau » de l'app.
public struct LigneCerveau: Sendable, Equatable {
    public var id: String
    public var nom: String
    public var disponible: Bool
    /// Pourquoi il n'est pas utilisable (vide s'il l'est) ; « choisi par toi » n'y figure pas.
    public var raison: String
    public var choisi: Bool
    /// Où partent les données : « reste sur le Mac », « ton iPhone » ou le fournisseur.
    public var destinataire: String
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
    /// Cerveau choisi par l'utilisateur (voix ou menu) ; nil = choix automatique.
    public private(set) var choisi: String?
    /// Enregistre le choix (cerveaux.json).
    let surChoix: (@Sendable (String?) -> Void)?
    /// Cerveaux détectés mais pas activables tels quels (clé d'API présente sans activation…), pour le menu.
    var inactifs: [LigneCerveau]
    private var dernierRepliAnnonce: String?
    /// Quand aucune IA d'une famille demandée n'est utilisable : l'installe ou la connecte (accord donné en la
    /// choisissant). Rend la phrase à dire, ou nil si cette famille n'est pas au catalogue.
    var installateur: (@Sendable (FamilleCerveau) async -> String?)?

    public func reglerInstallateur(_ f: (@Sendable (FamilleCerveau) async -> String?)?) { installateur = f }
    /// Réponse à une confirmation d'installation demandée à la voix (« J'installe ChatGPT ? » → « oui ») : rend la
    /// phrase à dire, ou nil si la phrase n'y répond pas.
    var confirmateur: (@Sendable (String) async -> String?)?
    public func reglerConfirmateur(_ f: (@Sendable (String) async -> String?)?) { confirmateur = f }
    /// Augmente à chaque choix fait (menu, voix, installation finie) : une installation en cours s'arrête si
    /// l'utilisateur a choisi autre chose entre-temps.
    public private(set) var numeroChoix = 0

    public init(_ entrees: [EntreeRouteur], ordre: [String] = [], politique: PolitiqueDonnees = PolitiqueLocaleStricte(),
                demanderAccord: (@Sendable (String) async -> Bool)? = nil, annoncer: (@Sendable (String) -> Void)? = nil,
                confirmationParAppelant: Bool = false, choisi: String? = nil, surChoix: (@Sendable (String?) -> Void)? = nil,
                inactifs: [LigneCerveau] = []) {
        self.entrees = entrees; self.ordre = ordre; self.politique = politique
        self.demanderAccord = demanderAccord; self.annoncer = annoncer; self.confirmationParAppelant = confirmationParAppelant
        self.choisi = choisi; self.surChoix = surChoix; self.inactifs = inactifs
    }

    public func changerOrdre(_ o: [String]) { ordre = o }
    public func ajouter(_ e: EntreeRouteur) { entrees.removeAll { $0.cerveau.identifiant == e.cerveau.identifiant }; entrees.append(e) }

    func classement(_ b: BesoinTache) -> [EntreeRouteur] {
        func rang(_ e: EntreeRouteur) -> [Int] {
            let id = e.cerveau.identifiant
            let elu = id == choisi ? 0 : 1
            let pref = ordre.firstIndex(of: id) ?? Int.max / 2
            let distant = e.cerveau.fournisseurDistant == nil ? 0 : 1
            let longue = (!b.courte && !e.tachesLongues) ? 1 : 0
            // tâche courte (intention, résumé, reformulation, réponse brève) : le petit modèle local d'abord
            let petit = (b.courte && e.tachesLongues) ? 1 : 0
            return b.courte ? [elu, pref, distant, petit, e.vitesse.rawValue, e.cout.rawValue]
                            : [elu, pref, longue, distant, e.cout.rawValue, e.vitesse.rawValue]
        }
        return entrees.enumerated().sorted { a, c in
            let (ra, rc) = (rang(a.element), rang(c.element))
            return ra == rc ? a.offset < c.offset : ra.lexicographicallyPrecedes(rc)
        }.map(\.element)
    }

    public func choisir(_ b: BesoinTache, silencieux: Bool = false) async throws -> ChoixCerveau {
        var ecartes: [String] = []
        var retenus: [Cerveau] = []
        var premier: (EntreeRouteur, Bool)?
        for e in classement(b) {
            let c = e.cerveau
            if b.images && !c.prend_images { ecartes.append("\(c.nomAffiche) : ne lit pas les images"); continue }
            let niveaux = b.niveaux.union(b.images ? [.d3] : [])
            let d = await politique.decider(DemandeDonnees(fournisseur: c.fournisseurDistant, niveaux: niveaux,
                                                           finalite: "choix du cerveau", tache: b.tache))
            if case .refuser(let r) = d { if premier == nil { ecartes.append("\(c.nomAffiche) : \(r)") }; continue }
            if premier != nil {
                // remplaçant possible en cas d'échec : sondé seulement au moment du repli
                if case .confirmer = d {} else {
                    retenus.append(CerveauGarde(c, politique: politique, tache: b.tache, demanderAccord: demanderAccord,
                                                confirmationParAppelant: confirmationParAppelant))
                }
                continue
            }
            guard await c.disponible() else { ecartes.append("\(c.nomAffiche) : \(await raisonDe(c) ?? "indisponible")"); continue }
            var accorde: Set<NiveauDonnees> = []
            if case .confirmer(let r) = d, !confirmationParAppelant {
                guard let demander = demanderAccord, await demander("\(r) (\(c.nomAffiche))") else {
                    ecartes.append("\(c.nomAffiche) : accord non donné"); continue
                }
                accorde = niveaux
            }
            premier = (e, !ecartes.isEmpty)
            retenus.append(CerveauGarde(c, politique: politique, tache: b.tache, demanderAccord: demanderAccord,
                                        accordeDejaPour: accorde, confirmationParAppelant: confirmationParAppelant))
        }
        guard let (e, repli) = premier else {
            throw ErreurCerveau(.indisponible, "Aucun cerveau utilisable pour cette tâche. " + ecartes.joined(separator: " ; ") + ".")
        }
        let c = e.cerveau
        if silencieux {
            // simple vérification d'état (« une IA est-elle joignable ? ») : rien à annoncer
        } else if let elu = choisi, elu != c.identifiant, let nomElu = entrees.first(where: { $0.cerveau.identifiant == elu })?.cerveau.nomAffiche {
            let cle = elu + ">" + c.identifiant
            if dernierRepliAnnonce != cle {
                dernierRepliAnnonce = cle
                let pourquoi = ecartes.first { $0.hasPrefix(nomElu) }.map { String($0.dropFirst(nomElu.count + 3)) } ?? "indisponible"
                annoncer?("\(nomElu) n'est pas utilisable (\(pourquoi)) : j'utilise \(c.nomAffiche).")
            }
        } else if repli, c.fournisseurDistant != nil, dernierRepliAnnonce != "repli>" + c.identifiant {
            // une seule fois (avant : répété à chaque vérification, toutes les secondes)
            dernierRepliAnnonce = "repli>" + c.identifiant
            annoncer?("J'utilise \(c.nomAffiche) : les cerveaux préférés ne sont pas utilisables pour cette tâche.")
        }
        let cerveau = CerveauAvecRepli(retenus, politique: politique, tache: b.tache, annoncer: annoncer)
        return ChoixCerveau(cerveau: cerveau, repli: repli, ecartes: ecartes)
    }

    /// Même forme que `SourceCerveaux.cerveauPour(tache:)` d'Agent/ (le Pilote obtient lui-même les accords).
    public func cerveauPour(tache texte: String) async -> Cerveau? {
        let courte = texte.count < 80 && !texte.contains("\n")
        return try? await choisir(BesoinTache(niveaux: [.d1, .d2], courte: courte), silencieux: texte.isEmpty).cerveau
    }

    /// Le jumeau rapide du cerveau `principal` (mode rapide : jeux, réflexes, interfaces qui bougent), placé derrière la
    /// politique, ou nil. Une délégation n'élargit jamais les autorisations : même famille, MÊME destinataire que le
    /// principal, et seulement si la politique permet déjà ce destinataire (un refus ou un accord à demander en plein
    /// jeu : le principal continue seul). Aucun autre fournisseur n'est essayé à sa place.
    public func cerveauRapide(pour principal: Cerveau) async -> Cerveau? {
        guard let e = entrees.first(where: { $0.cerveau.identifiant == principal.identifiant }), let r = e.rapide,
              r.fournisseurDistant == principal.fournisseurDistant else { return nil }
        let d = await politique.decider(DemandeDonnees(fournisseur: r.fournisseurDistant, niveaux: [.d1, .d2],
                                                       finalite: "mode rapide (même fournisseur que la conversation)"))
        switch d {
        case .refuser: return nil
        case .confirmer where !confirmationParAppelant: return nil
        default: break
        }
        guard await r.disponible() else { return nil }
        return CerveauGarde(r, politique: politique, demanderAccord: demanderAccord, confirmationParAppelant: confirmationParAppelant)
    }

    /// Texte court sans outils (intention, résumé, reformulation) par une IA LOCALE seulement : modèle d'Apple
    /// du Mac, puis iPhone (sur l'appareil), puis modèle local. nil si aucune : l'appelant fait sans IA.
    public func texteLocal(_ consigne: String, instructions: String = "Réponds en français, très brièvement.") async -> String? {
        for e in classement(BesoinTache(courte: true)) where e.cerveau.fournisseurDistant == nil {
            let c = e.cerveau
            guard await c.disponible() else { continue }
            if let a = c as? CerveauApple, let r = try? await a.texteCourt(consigne, instructions: instructions) { return r }
            if c is CerveauApple { continue }
            if let r = try? await c.tour([.texte(instructions + "\n\n" + consigne)], outils: OutilsVides(), surTexte: { _ in }) {
                await c.fermer()
                return r
            }
        }
        return nil
    }

    // MARK: menu et choix

    /// Tous les cerveaux connus, pour le menu de l'app. Un cerveau refusé par la politique n'est pas sondé.
    public func liste() async -> [LigneCerveau] {
        var r: [LigneCerveau] = []
        for e in entrees {
            let c = e.cerveau
            let d = await politique.decider(DemandeDonnees(fournisseur: c.fournisseurDistant, niveaux: [.d1, .d2], finalite: "état"))
            var raison = ""
            if case .refuser(let m) = d { raison = "Confidentialité : " + m }
            else if let m = await raisonDe(c) { raison = m }
            let dest = c.fournisseurDistant.map { "envoyé à \(nomDestinataire($0))" }
                ?? (c.identifiant == "iphone-apple" ? "ton iPhone (sur l'appareil)" : "reste sur le Mac")
            r.append(LigneCerveau(id: c.identifiant, nom: c.nomAffiche, disponible: raison.isEmpty, raison: raison,
                                  choisi: c.identifiant == choisi, destinataire: dest))
        }
        return r + inactifs
    }

    /// Pour les réglages (ancienne forme, gardée).
    public func etat() async -> [EtatCerveau] {
        await liste().filter { l in entrees.contains { $0.cerveau.identifiant == l.id } }.map {
            EtatCerveau(identifiant: $0.id, nom: $0.nom, destinataire: $0.destinataire, autorise: $0.raison.isEmpty ? "autorisé" : $0.raison,
                        disponible: $0.disponible)
        }
    }

    /// Choix depuis le menu ou la voix ; nil = automatique. Enregistré (cerveaux.json). Rend la phrase à dire.
    @discardableResult
    public func choisirCerveau(_ id: String?) async -> String {
        guard let id else {
            numeroChoix += 1
            choisi = nil
            dernierRepliAnnonce = nil
            surChoix?(nil)
            return "D'accord : je choisis moi-même l'IA selon la tâche (local d'abord)."
        }
        guard let e = entrees.first(where: { $0.cerveau.identifiant == id }) else {
            if let l = inactifs.first(where: { $0.id == id }) { return "\(l.nom) n'est pas utilisable : \(l.raison)" }
            return "Je ne connais pas ce cerveau."
        }
        numeroChoix += 1
        choisi = id
        dernierRepliAnnonce = nil
        surChoix?(id)
        let c = e.cerveau
        var phrase = "C'est noté : j'utilise \(c.nomAffiche)"
        let d = await politique.decider(DemandeDonnees(fournisseur: c.fournisseurDistant, niveaux: [.d1, .d2], finalite: "choix"))
        switch d {
        case .refuser(let m): phrase += ". Mais pour l'instant : \(m) ; dis « autorise \(c.fournisseurDistant.map(nomDestinataire) ?? c.nomAffiche) » ou change de mode."
        case .confirmer: phrase += " (je te demanderai ton accord avant d'envoyer)."
        case .autoriser:
            if let m = await raisonDe(c) { phrase += ". Attention : \(m) En attendant, je prends le suivant." } else { phrase += "." }
        }
        return phrase
    }

    /// « Utilise ChatGPT », « passe au modèle local », « quelle IA utilises-tu ? » : rend la phrase à dire,
    /// ou nil si ce n'est pas une commande de choix.
    public func commandeCerveau(_ phrase: String) async -> String? {
        if let c = confirmateur, let r = await c(phrase) { return r }
        guard let cmd = CommandeCerveau.analyser(phrase) else { return nil }
        switch cmd {
        case .automatique:
            return await choisirCerveau(nil)
        case .lequel:
            if let id = choisi, let e = entrees.first(where: { $0.cerveau.identifiant == id }) {
                return "J'utilise \(e.cerveau.nomAffiche), choisi par toi. Dis « choix automatique » pour me laisser choisir."
            }
            let dispo = await liste().filter(\.disponible).map(\.nom)
            return dispo.isEmpty ? "Aucune IA n'est utilisable pour l'instant : je fais les commandes locales."
                : "Je choisis selon la tâche, local d'abord. Disponibles : " + dispo.joined(separator: ", ") + "."
        case .choisir(let f):
            let famille = classement(BesoinTache()).filter { FamilleCerveau.de($0.cerveau.identifiant) == f }
            var utilisable = false
            for e in famille where await raisonDe(e.cerveau) == nil { utilisable = true; break }
            if !utilisable, let installer = installateur, let phrase = await installer(f) { return phrase }
            guard !famille.isEmpty else {
                if let l = inactifs.first(where: { FamilleCerveau.de($0.id) == f }) { return "\(l.nom) : \(l.raison)" }
                return "Je n'ai pas \(f.nomParle) sur ce Mac : \(f.conseil)."
            }
            var cible = famille[0]
            for e in famille where await raisonDe(e.cerveau) == nil { cible = e; break }
            return await choisirCerveau(cible.cerveau.identifiant)
        }
    }
}

func nomDestinataire(_ f: String) -> String {
    ["anthropic": "Anthropic", "openai": "OpenAI", "google": "Google", "grok": "xAI", "mistral": "Mistral", "deepseek": "DeepSeek",
     "groq": "Groq", "openrouter": "OpenRouter", "perplexity": "Perplexity",
     "qwen": "Qwen (Alibaba)", "github": "GitHub (Microsoft)", "apple-pcc": "Apple (Private Cloud Compute)"][f] ?? f
}

/// Aucun outil (textes courts).
final class OutilsVides: Outils, @unchecked Sendable {
    let definitions: [DefinitionOutil] = []
    func appeler(_ nom: String, argumentsJSON: String) async throws -> [Bloc] { [.texte("Aucun outil ici.")] }
}
