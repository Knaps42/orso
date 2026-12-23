import Foundation

/// Décide si une phrase s'adresse à Orso.
///
/// Règle (corrige le défaut constaté le 21/12 : il fallait redire « Orso » à chaque phrase) :
/// - hors conversation : il faut le nom (« Orso, … » ou « …, Orso »), ou TA voix reconnue (empreinte apprise)
///   dans une phrase qui s'adresse à un assistant ; l'un ou l'autre ouvre la conversation. Sans le nom et avant
///   que ta voix soit apprise, rien n'est lancé (la télé disait « ouvre … ») : la phrase est seulement notée ;
/// - le nom est souvent mal transcrit (« Or so », « Orsa », « Ours », « Or saute », « as », « os ») : les variantes
///   sûres passent comme « Orso », les variantes faibles seulement seules (« oui ? », puis 8 s pour la demande) ou
///   suivies d'une demande, et jamais « de confiance » (elles n'apprennent pas ta voix) ;
/// - conversation ouverte : TOUTE phrase passe, sans nom ni formule de commande, et prolonge la conversation ;
/// - la conversation reste ouverte tant qu'une tâche tourne (`occupe`) et SESSION secondes après ;
/// - une fois ta voix apprise (`voixConnue`), seule une phrase de ta voix reconnue (`voixSure`) ou qui nomme
///   « Orso » PROLONGE la conversation : une vidéo ou une autre personne qui parle dans la pièce passe encore
///   pendant la conversation, mais ne la garde plus ouverte 15 min de plus.
public final class Attention {
    /// La conversation reste ouverte 15 min après le dernier échange (3 min avant : trop court, il fallait redire « Orso »).
    public static let SESSION: TimeInterval = 900
    /// Un nom faible tout seul (« as », « os », « ours ») : « Oui ? », puis 8 s seulement pour dire la demande
    /// (un « os » de la télé n'ouvre pas 15 min d'écoute).
    public static let OUI_FAIBLE: TimeInterval = 8
    /// Après le raccourci ⌘⌘, la première phrase entendue dans ce délai peut servir à apprendre ta voix.
    public static let APRES_RACCOURCI: TimeInterval = 20

    /// Sûreté d'un nom reconnu en début de phrase.
    public enum ForceNom: Equatable { case fort, faible }

    let cible: String
    let cibleLarge: String
    let variantes: Set<String>
    public var horloge: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    public private(set) var finSession: TimeInterval = 0
    /// Une tâche est en cours : tout ce que tu dis est pour Orso (correction, ajout, « stop »).
    public var occupe = false
    /// La conversation a été ouverte par toi à coup sûr : ton nom bien reconnu, ou le raccourci ⌘⌘.
    /// Seules ses phrases peuvent servir à apprendre ta voix (jamais une conversation ouverte par une vidéo).
    public private(set) var confiance = false
    /// Heure du dernier raccourci ⌘⌘ dont la première phrase n'a pas encore été entendue.
    var raccourciT: TimeInterval?

    public init(nom: String = "Orso") {
        let n = simple(nom)
        cible = prononciation(n)
        cibleLarge = squeletteLarge(n)
        variantes = [n]
    }

    public func ouvrirSession(_ secondes: TimeInterval = SESSION, confiance c: Bool = false) {
        if !enSession { confiance = false }
        confiance = confiance || c
        finSession = max(finSession, horloge() + secondes)
    }
    public func fermerSession() { finSession = 0; confiance = false; raccourciT = nil }

    /// Le raccourci ⌘⌘ : c'est forcément toi, devant le Mac. Conversation de confiance, et la PREMIÈRE phrase qui suit
    /// (dans APRES_RACCOURCI secondes) peut servir à apprendre ta voix.
    public func raccourci() {
        ouvrirSession(confiance: true)
        raccourciT = horloge()
    }

    /// Vrai si cette phrase est la première après ⌘⌘ (consommé : vrai une seule fois).
    public func prendreRaccourci() -> Bool {
        defer { raccourciT = nil }
        guard let r = raccourciT else { return false }
        return horloge() - r <= Attention.APRES_RACCOURCI
    }
    public var enSession: Bool { occupe || horloge() < finSession }
    public var sessionDeConfiance: Bool { enSession && confiance }

    /// Nombre de mots du nom au début de `mots` et sa sûreté ; nil si la phrase ne commence pas par le nom.
    /// Fort : « Orso », « Orsault », « Or so », « Orsa », « Hors-so »… Faible : « Ours », « Ourso », « Or saute »,
    /// « as », « os » (transcriptions ratées vues sur le Mac de l'utilisateur).
    func nomAuDebut(_ mots: ArraySlice<String>) -> (Int, ForceNom)? {
        guard let premier = mots.first else { return nil }
        // « Or ça » (vu avec Parakeet) : « ça » simplifié en « ca » se prononce « sa »
        let second = mots.count > 1 ? mots[mots.index(after: mots.startIndex)].replacingOccurrences(of: "^ca$", with: "sa", options: .regularExpression) : nil
        // « Hors de question… » : « hors » tout seul sonne comme le nom mais est un mot courant → faible
        if variantes.contains(simple(premier)) || (prononciation(premier) == cible && !MOTS_COURANTS.contains(premier)) { return (1, .fort) }
        if let s = second, prononciation(premier + s) == cible { return (2, .fort) }
        if squeletteLarge(premier) == cibleLarge { return (1, .faible) }
        if let s = second, squeletteLarge(premier + s) == cibleLarge { return (2, .faible) }
        if NOMS_COURTS.contains(premier) { return (1, .faible) }
        return nil
    }

    func longueurNom(_ mots: ArraySlice<String>) -> Int {
        guard let (n, f) = nomAuDebut(mots), f == .fort else { return 0 }
        return n
    }

    /// Le reste de la phrase est une demande faite à un assistant (ce qui rend un nom faible acceptable).
    static func demande(_ reste: String, question: Bool) -> Bool {
        var s = simple(reste)
        if s.isEmpty { return false }
        // la reconnaissance entend souvent « mets » comme « mais » : « mais de la musique » = « mets de la musique »
        s = Motif(#"^(?:mais|mai|met|mes) (?=(?:de|du|des|la|le|les|un|une|ca|moi|en|plus|moins) )"#).remplacer(s, par: "mets ")
        if Attention.ADRESSEE.debut(s) || ORDI.debut(s) || ORDRE.debut(s) || estArret(s) { return true }
        return question && (!TIERS.debut(s) || s.hasPrefix("tu ") || s.hasPrefix("t'") || s.hasPrefix("est-ce"))
    }

    /// (mots à retirer, reste simplifié, sûreté du nom) si la phrase commence par le nom, sans juger le reste.
    func reperer(_ texte: String) -> (Int, String, ForceNom)? {
        let mots = motsNets(texte)
        var k = 0
        while k < mots.count && AMORCES.contains(mots[k]) { k += 1 }
        var trouve = nomAuDebut(mots[k...])
        // liaison après l'amorce : « dit Rorso », « dis Zorso »
        if trouve == nil, k > 0, k < mots.count, let c = mots[k].first, "rtz".contains(c),
           prononciation(String(mots[k].dropFirst())) == cible { trouve = (1, .fort) }
        guard let (n, force) = trouve else { return nil }
        let reste = mots[(k + n)...].joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ,.:!?"))
        return (k + n, reste, force)
    }

    /// (mots à retirer au début, reste simplifié) si la phrase commence par le nom, sinon nil.
    /// Un nom faible (« Ours », « as »…) ne compte que seul (« oui ? ») ou suivi d'une demande ; « as-tu… »,
    /// « as tu vu… » restent le verbe avoir.
    public func couper(_ texte: String) -> (Int, String)? {
        guard let (n, reste, force) = reperer(texte) else { return nil }
        if force == .faible {
            let mots = motsNets(texte)
            let court = n >= 1 && mots[n - 1] == "as"          // « as tu » = « as-tu » (verbe avoir)
            if court && (reste.hasPrefix("tu ") || reste == "tu" || reste.hasPrefix("t'") || reste.hasPrefix("-tu")) { return nil }
            if !reste.isEmpty && !Attention.demande(reste, question: texte.trimmingCharacters(in: .whitespaces).hasSuffix("?")) { return nil }
        }
        return (n, reste)
    }

    /// Le nom bien reconnu (pas une variante faible) : sert à juger qu'une empreinte est périmée.
    public func nomFort(_ texte: String) -> Bool {
        guard let (_, _, f) = reperer(texte) else { return false }
        return f == .fort
    }

    /// La phrase commence par un mot proche du nom (variante faible, ou squelette à une lettre de « orso »).
    func procheDuNom(_ texte: String) -> Bool {
        if let (n, reste, f) = reperer(texte) {
            // « as tu vu… » : le verbe avoir, pas un nom raté
            let court = f == .faible && n >= 1 && motsNets(texte)[n - 1] == "as"
            return !(court && (reste == "tu" || reste.hasPrefix("tu ") || reste.hasPrefix("t'")))
        }
        let mots = motsNets(texte)
        var k = 0
        while k < mots.count && AMORCES.contains(mots[k]) { k += 1 }
        guard k < mots.count else { return false }
        let m = squeletteLarge(mots[k])
        return m.count >= 3 && distance(m, cibleLarge) <= 1
    }

    public struct Avis: Equatable {
        public var pourMoi: Bool
        public var phrase: String
        public var nomme: Bool
        public var finSession = false
        /// Refusée alors qu'elle commence par un mot proche du nom (« Ours… », « as… ») : pour l'audit.
        public var nomProche = false
        /// Sans le nom, avant que ta voix soit apprise : rien n'est lancé, la phrase est seulement notée.
        public var sansNomAvantVoix = false
        /// Le nom est bien reconnu (« Orso » ou une variante sûre, au début ou à la fin) : seules ces phrases
        /// peuvent servir à apprendre ta voix avant qu'elle soit inscrite.
        public var nomFort = false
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
            // un nom faible (« Ours, … », « as ») ouvre la conversation, mais pas « de confiance » quand il est seul
            let fort = nomFort(brut)
            if FINS_DE_SESSION.contains(simple(reste)) {
                fermerSession()
                return Avis(pourMoi: false, phrase: "", nomme: true, finSession: true)
            }
            if reste.isEmpty {                  // « Orso ? » seul : il répond présent, la conversation s'ouvre
                // nom faible seul (« as », « os ») : 8 s pour dire la demande, jamais « de confiance »
                if fort { ouvrirSession(confiance: true) } else { ouvrirSession(Attention.OUI_FAIBLE) }
                return Avis(pourMoi: true, phrase: "", nomme: true, nomFort: fort)
            }
            let question = brut.hasSuffix("?") || Motif(#"-(?:tu|vous)\b"#).trouve(reste)
            if !enSession && TIERS.debut(reste) && !question
                && !(reste.hasPrefix("tu ") || reste.hasPrefix("t'") || reste.hasPrefix("est-ce")
                     || Motif(#"^il (?:faut|faudrait) que tu\b"#).debut(reste)) {
                return Avis(pourMoi: false, phrase: "", nomme: true)     // « Orso est sympa » : on parle de lui
            }
            ouvrirSession(confiance: fort)      // un nom faible ne rend jamais la conversation « de confiance »
            let phrase = brut.split(separator: " ").dropFirst(k).joined(separator: " ")
                .trimmingCharacters(in: CharacterSet(charactersIn: " ,.:!?"))
            return Avis(pourMoi: true, phrase: phrase, nomme: true, nomFort: fort)
        }
        let mots = motsNets(brut)
        for n in [1, 2] where mots.count > n && longueurNom(mots[(mots.count - n)...]) == n {   // « …, Orso »
            let avant = mots.dropLast(n).joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?"))
            if ORDRE.debut(avant) || ORDI.debut(avant) || enSession {
                ouvrirSession(confiance: true)
                let phrase = brut.split(separator: " ").dropLast(n).joined(separator: " ")
                    .trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?"))
                return Avis(pourMoi: true, phrase: phrase, nomme: true, nomFort: true)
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
        // Hors conversation, sans le nom : seule TA voix reconnue lance quelque chose (écoute permanente sans mot
        // d'appel). La télé, une vidéo ou une autre personne restent ignorées, même pour « ouvre Netflix ».
        // Avant que ta voix soit apprise : rien n'est lancé, la phrase est seulement notée (pour l'audit).
        let adressee = Attention.ADRESSEE.debut(s) || ORDI.debut(s) || (brut.hasSuffix("?") && !TIERS.debut(s))
        let nbMots = s.split(separator: " ").count
        if voixSure && adressee && nbMots <= 60 {
            ouvrirSession()
            return Avis(pourMoi: true, phrase: net, nomme: false)
        }
        var refus = Avis(pourMoi: false, phrase: "", nomme: false)
        let premier = motsNets(brut).first ?? ""
        refus.nomProche = procheDuNom(brut) && nbMots <= (NOMS_COURTS.contains(premier) ? 6 : 12)
        refus.sansNomAvantVoix = !voixConnue && adressee && !refus.nomProche
        return refus
    }
}
