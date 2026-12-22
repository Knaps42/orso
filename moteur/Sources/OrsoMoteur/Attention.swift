import Foundation

/// Décide si une phrase s'adresse à Orso.
///
/// Règle (corrige le défaut constaté le 21/12 : il fallait redire « Orso » à chaque phrase) :
/// - hors conversation : il faut le nom (« Orso, … » ou « …, Orso »), ou une demande claire faite à
///   l'ordinateur (« ouvre Netflix ») ; l'un ou l'autre ouvre la conversation ;
/// - conversation ouverte : TOUTE phrase passe, sans nom ni formule de commande, et prolonge la
///   conversation. L'empreinte vocale ne filtre plus les phrases ; elle sert seulement à rendre un
///   « oui » sûr et à écarter une autre voix quand ta voix est connue (voir Oreille).
/// - la conversation reste ouverte tant qu'une tâche tourne (`occupe`) et SESSION secondes après ;
/// - une fois ta voix apprise (`voixConnue`), seule une phrase de ta voix reconnue (`voixSure`) ou qui nomme
///   « Orso » PROLONGE la conversation : une vidéo ou une autre personne qui parle dans la pièce passe encore
///   pendant la conversation, mais ne la garde plus ouverte 15 min de plus.
public final class Attention {
    /// La conversation reste ouverte 15 min après le dernier échange (3 min avant : trop court, il fallait redire « Orso »).
    public static let SESSION: TimeInterval = 900

    let cible: String
    let variantes: Set<String>
    public var horloge: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    public private(set) var finSession: TimeInterval = 0
    /// Une tâche est en cours : tout ce que tu dis est pour Orso (correction, ajout, « stop »).
    public var occupe = false

    public init(nom: String = "Orso") {
        let n = simple(nom)
        cible = prononciation(n)
        variantes = [n]
    }

    public func ouvrirSession(_ secondes: TimeInterval = SESSION) {
        finSession = max(finSession, horloge() + secondes)
    }
    public func fermerSession() { finSession = 0 }
    public var enSession: Bool { occupe || horloge() < finSession }

    func longueurNom(_ mots: ArraySlice<String>) -> Int {
        guard let premier = mots.first else { return 0 }
        if prononciation(premier) == cible || variantes.contains(simple(premier)) { return 1 }
        if mots.count > 1, prononciation(premier + mots[mots.index(after: mots.startIndex)]) == cible { return 2 }
        return 0
    }

    /// (mots à retirer au début, reste simplifié) si la phrase commence par le nom, sinon nil.
    public func couper(_ texte: String) -> (Int, String)? {
        let mots = motsNets(texte)
        var k = 0
        while k < mots.count && AMORCES.contains(mots[k]) { k += 1 }
        var n = longueurNom(mots[k...])
        // liaison après l'amorce : « dit Rorso », « dis Zorso »
        if n == 0, k > 0, k < mots.count, let c = mots[k].first, "rtz".contains(c),
           prononciation(String(mots[k].dropFirst())) == cible { n = 1 }
        guard n > 0 else { return nil }
        let reste = mots[(k + n)...].joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ,.:!?"))
        return (k + n, reste)
    }

    public struct Avis: Equatable {
        public var pourMoi: Bool
        public var phrase: String
        public var nomme: Bool
        public var finSession = false
    }

    public static let INTERJECTION = Motif(#"(?:thank you(?: so much)?|thanks|thank|yeah|yep|wow|damn|nice|cool|good|great|oh(?: my god)?|oh yeah|ah|haha|hahaha|lol|merci(?: beaucoup)?|trop bien|waouh|ouah|putain|oh putain|mdr|bravo)"#)

    /// Une phrase qui s'adresse visiblement à un assistant : demande, question, consigne à la 2ᵉ personne.
    public static let ADRESSEE = Motif(#"^(?:(?:oui|ouais|ok|bon|alors|euh|et|mais|allez)[ ,]+)*(?:est-ce que |dis-moi|dis moi|explique|montre|aide-moi|aide moi|"#
        + #"tu |t'|peux-tu|pourrais-tu|qu'est-ce|c'est quoi|quel |quelle |quels |quelles |comment |pourquoi |combien |ou est|ou sont|quand |"#
        + #"il faut que tu|je veux que tu|je voudrais|j'aimerais|fais |regarde|lis |cherche|trouve|ouvre|ferme|lance|mets|va )"#)

    /// `voixSure` : la voix reconnue est la tienne. Alors une phrase qui s'adresse à un assistant passe SANS
    /// « Orso » et ouvre la conversation (comme Skydive) ; une autre voix ou une phrase qui ne lui parle pas reste ignorée.
    public func analyser(_ texte: String, voixSure: Bool = false, voixConnue: Bool = false) -> Avis {
        // sans empreinte apprise, on ne peut pas savoir qui parle : toute phrase pour Orso prolonge (comme avant)
        let prolonge = voixSure || !voixConnue
        let brut = texte.trimmingCharacters(in: .whitespacesAndNewlines)
        let s = simple(brut)
        let net = brut.trimmingCharacters(in: CharacterSet(charactersIn: " .!?"))
        if FINS_DE_SESSION.contains(s) {
            fermerSession()
            return Avis(pourMoi: false, phrase: "", nomme: false, finSession: true)
        }
        if let (k, reste) = couper(brut) {
            if FINS_DE_SESSION.contains(simple(reste)) {
                fermerSession()
                return Avis(pourMoi: false, phrase: "", nomme: true, finSession: true)
            }
            if reste.isEmpty {                  // « Orso ? » seul : il répond présent, la conversation s'ouvre
                ouvrirSession()
                return Avis(pourMoi: true, phrase: "", nomme: true)
            }
            let question = brut.hasSuffix("?") || Motif(#"-(?:tu|vous)\b"#).trouve(reste)
            if !enSession && TIERS.debut(reste) && !question
                && !(reste.hasPrefix("tu ") || reste.hasPrefix("t'") || reste.hasPrefix("est-ce")) {
                return Avis(pourMoi: false, phrase: "", nomme: true)     // « Orso est sympa » : on parle de lui
            }
            ouvrirSession()
            let phrase = brut.split(separator: " ").dropFirst(k).joined(separator: " ")
                .trimmingCharacters(in: CharacterSet(charactersIn: " ,.:!?"))
            return Avis(pourMoi: true, phrase: phrase, nomme: true)
        }
        let mots = motsNets(brut)
        for n in [1, 2] where mots.count > n && longueurNom(mots[(mots.count - n)...]) == n {   // « …, Orso »
            let avant = mots.dropLast(n).joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?"))
            if ORDRE.debut(avant) || ORDI.debut(avant) || enSession {
                ouvrirSession()
                let phrase = brut.split(separator: " ").dropLast(n).joined(separator: " ")
                    .trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?"))
                return Avis(pourMoi: true, phrase: phrase, nomme: true)
            }
        }
        // Bruit de fond pendant une conversation (vidéo, autre personne) : une interjection seule ne lui est pas adressée.
        // (« Thank you » d'une vidéo recevait « De rien ».) « oui », « ok », « non » restent : ils répondent à Orso.
        if enSession && Attention.INTERJECTION.entier(s) {
            return Avis(pourMoi: false, phrase: net, nomme: false)
        }
        if enSession && !s.isEmpty {
            if prolonge { ouvrirSession() }
            return Avis(pourMoi: true, phrase: net, nomme: false)
        }
        if voixSure && (Attention.ADRESSEE.debut(s) || (brut.hasSuffix("?") && !TIERS.debut(s))) {
            ouvrirSession()
            return Avis(pourMoi: true, phrase: net, nomme: false)
        }
        if ORDI.debut(s) && s.split(separator: " ").count <= 60 {
            if prolonge { ouvrirSession() }
            return Avis(pourMoi: true, phrase: net, nomme: false)
        }
        return Avis(pourMoi: false, phrase: "", nomme: false)
    }
}
