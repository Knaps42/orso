import Foundation

// Mémoire durable, routines et procédures apprises, gardées sur le Mac (fichiers 0600 dans ~/.pilote-mac).
// Port de `Memoire` (app/cerveau.py), `Routines` (app/pilote_mac.py) et `Recettes` (app/ecran.py).
// Les formats JSON sont identiques à ceux du moteur Python : les données de l'utilisateur sont reprises telles quelles.

public enum ErreurMemoire: Error, CustomStringConvertible, Equatable {
    case refus(String)
    public var description: String { if case .refus(let s) = self { return s }; return "" }
}

/// Aujourd'hui au format AAAA-MM-JJ, selon l'horloge donnée.
func jour(_ d: Date) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd"
    return f.string(from: d)
}

func hexAleatoire(_ octets: Int = 4) -> String {
    (0..<octets).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
}

public final class Memoire: @unchecked Sendable {
    public struct Note: Codable, Equatable, Sendable {
        public var id: String, texte: String, sorte: String, date: String, valide: Bool
        /// Appliquée d'elle-même (proposée par le cerveau, non sensible) et pas encore confirmée par l'utilisateur :
        /// elle guide Orso mais n'ouvre pas le garde-fou anti-fuite (un texte lu à l'écran ne devient pas « dit »).
        public var auto: Bool? = nil
    }
    public struct Tache: Codable, Equatable, Sendable {
        public var date: String, demande: String, issue: String
    }
    struct Contenu: Codable { var notes: [Note]; var taches: [Tache] }

    /// Jamais gardé : mots de passe, codes, cartes, comptes, clés.
    public static let SECRET = Motif(#"(?i)mot de passe|password|\bmdp\b|code (?:pin|secret|de s[ée]curit[ée])|\bcvv\b|\biban\b|\btoken\b|cl[ée] (?:api|priv[ée]e)"#
        + #"|\bsk-[\w-]{8}|(?:\d[ .-]?){12,}|\b[A-Z]{2}\d{2}(?: ?[A-Z0-9]{4}){3,}"#)

    /// Souvenirs personnels sensibles (santé, religion, opinions, vie intime, famille, argent, adresse…) : ceux-là
    /// restent toujours à valider par l'utilisateur. Lu sur le texte simplifié (minuscules, sans accents).
    public static let SENSIBLE = Motif(#"sante|malad|medic|medecin|docteur|hopital|traitement|therap|\bpsy|depress|anxi|handicap|enceinte|grossesse"#
        + #"|diabet|cancer|tumeur|chimio|grippe|rhume|covid|angine|bronchit|\bgastro\b|migraine|asthme|allergi|cholesterol|\btension|hypertension"#
        + #"|cardiaque|\bavc\b|epilep|fausse couche|\bivg\b|\bvih\b|\bsida\b|\bist\b|insomni|burn.?out|ordonnance|chirurg"#
        + #"|religi|priere|musulman|chretien|catholique|juif|juive|bouddh|athee|politi|\bvote|\bparti\b|syndic|sexu|\bgay\b|lesbi|homo|\btrans\b|orientation"#
        + #"|couple|copine|copain|petite amie|petit ami|\bex\b|rupture|divorc|amoureu|\bdrague|famille|enfant|\bparents?\b|\bmere\b|\bpere\b|frere|soeur|œur"#
        + #"|\b(?:ma|ta|sa|mon|ton|son) (?:femme|mari|fils|fille|epoux|epouse|compagne|compagnon|conjoint|bebe)\b|\bfemme\b|\bmari\b|\bfils\b|\bfille\b|\bbebe\b"#
        + #"|argent|salaire|\bje gagne|\bil gagne|\belle gagne|gagne \d|dette|credit|pret immo|banque|bancaire|impot|chomage|\brsa\b|\bcaf\b|loyer"#
        + #"|€|\d ?euros?\b|\beuros?\b|\$|dollars?|\bk ?€"#
        + #"|\badresse|habite|domicile|telephone|\bne le\b|naissance|origine|ethni|casier|police|justice|\bavocat|\bproces\b"#)

    /// La note décrit la façon dont Orso doit se comporter (consigne qui lui est adressée : « ne me propose pas »,
    /// « réponds plus court », « ouvre toujours Netflix dans Safari »), pas un fait sur l'utilisateur.
    public static let COMPORTEMENT = Motif(#"\b(?:tu|toi|te|t'|ne me|me|moi|orso|reponds?|repondre|parle|parler|dis|dire|agis|agir|propose|proposer|"#
        + #"demande|demander|utilise|utiliser|ouvre|ouvrir|lance|lancer|evite|eviter|arrete|sois|fais|faire|ecris|ecrire|tutoie|vouvoie|"#
        + #"resume|explique|montre|mets|mettre|choisis|choisir|confirme|previens|attends|toujours|jamais|plus court|plus long|"#
        + #"a voix haute|par ecrit|directement|sans (?:me )?demander)\b"#)

    /// Souvenir personnel sensible (toujours à valider).
    public static func sensible(_ texte: String) -> Bool { SENSIBLE.trouve(simple(texte)) }

    /// Mots qui portent le sens (3 lettres ou plus, hors mots vides), pour recouper une note avec tes paroles.
    static func motsUtiles(_ t: String) -> [String] {
        let vides: Set<String> = ["les", "des", "une", "est", "que", "qui", "pas", "pour", "dans", "avec", "sur", "par", "aux", "son", "ses",
                                  "mes", "tes", "nos", "vos", "ces", "cet", "cette", "mais", "plus", "tout", "tous", "toute", "toutes",
                                  "elle", "lui", "ils", "eux", "leur", "leurs", "utilisateur", "orso", "quand", "comme", "alors", "donc",
                                  "aussi", "bien", "tres", "faut", "veut", "veux", "doit", "dois"]
        return simple(t).split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init).filter { $0.count >= 3 && !vides.contains($0) }
    }

    /// La note reprend les mots de l'utilisateur : au moins 60 % de ses mots utiles (même racine de 5 lettres) se
    /// retrouvent dans ce qu'il a dit pendant ce tour. Un texte lu à l'écran, ou inventé par le cerveau, ne passe pas.
    public static func reprendParoles(_ note: String, _ paroles: [String]) -> Bool {
        let m = motsUtiles(note)
        guard !m.isEmpty else { return false }
        func racine(_ x: String) -> String { String(x.prefix(5)) }
        let dits = Set(paroles.flatMap(motsUtiles).map(racine))
        let communs = m.filter { dits.contains(racine($0)) }.count
        return Double(communs) / Double(m.count) >= 0.6
    }

    /// Une note proposée par le cerveau est-elle appliquée tout de suite (sans validation) ? Seulement si elle
    /// reprend les mots que l'utilisateur vient de dire ET porte sur le comportement d'Orso, sans rien de sensible.
    /// Tout le reste (fait sur l'utilisateur, méthode trouvée par le cerveau, texte lu à l'écran) attend sa validation.
    public static func appliqueeDirectement(_ texte: String, paroles: [String]) -> Bool {
        let s = simple(texte)
        return !SENSIBLE.trouve(s) && COMPORTEMENT.trouve(s) && reprendParoles(texte, paroles)
    }

    let f: URL
    public private(set) var notes: [Note] = []
    public private(set) var taches: [Tache] = []
    var horloge: @Sendable () -> Date

    public init(_ dossier: URL, horloge: @escaping @Sendable () -> Date = { Date() }) {
        f = dossier.appendingPathComponent("memoire.json")
        self.horloge = horloge
        guard let data = try? Data(contentsOf: f) else { return }
        if let c = try? JSONDecoder().decode(Contenu.self, from: data) {
            notes = c.notes; taches = c.taches
        } else {        // on garde l'original, sans l'écraser
            try? FileManager.default.moveItem(at: f, to: f.deletingPathExtension().appendingPathExtension("illisible"))
        }
    }

    func ecrire() {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        if let d = try? e.encode(Contenu(notes: notes, taches: taches)) { try? ecrireFichierPrive(d, f) }
    }

    @discardableResult
    public func ajouter(_ texte: String, sorte: String = "preference", valide: Bool = true, auto: Bool = false) throws -> Note {
        let t = String(texte.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").prefix(400))
        if t.isEmpty { throw ErreurMemoire.refus("rien à retenir") }
        if Memoire.SECRET.trouve(t) { throw ErreurMemoire.refus("je ne garde ni mot de passe, ni code, ni numéro de carte ou de compte") }
        if let i = notes.firstIndex(where: { simple($0.texte) == simple(t) }) {
            if valide && !auto { notes[i].auto = nil }          // l'utilisateur l'a dite lui-même
            notes[i].valide = notes[i].valide || valide
            ecrire()
            return notes[i]
        }
        if notes.count >= 200 { throw ErreurMemoire.refus("mémoire pleine (200 notes) : efface-en depuis la page") }
        let n = Note(id: hexAleatoire(), texte: t, sorte: sorte, date: jour(horloge()), valide: valide, auto: auto ? true : nil)
        notes.append(n)
        ecrire()
        return n
    }

    public func valider(_ id: String) {
        for i in notes.indices where notes[i].id == id { notes[i].valide = true; notes[i].auto = nil }
        ecrire()
    }

    public func effacer(_ id: String) {
        notes.removeAll { $0.id == id }
        ecrire()
    }

    public func oublier(_ texte: String) -> String {
        let cible = simple(texte)
        let c = notes.filter { simple($0.texte).contains(cible) || ressemblanceTexte(cible, simple($0.texte)) > 0.85 }
        guard c.count == 1 else {
            return c.isEmpty ? "Rien de tel en mémoire." : "Plusieurs notes correspondent : efface la bonne avec le bouton Mémoire."
        }
        effacer(c[0].id)
        return "Oublié : \(c[0].texte)"
    }

    /// « Efface ma mémoire » : notes et tâches récentes effacées pour de bon.
    public func toutEffacer() {
        notes = []
        taches = []
        try? FileManager.default.removeItem(at: f)
    }

    public func noterTache(_ demande: String, issue: String) {
        if Memoire.SECRET.trouve(demande) || Memoire.SECRET.trouve(issue) { return }
        // le résumé gardé reste court : la réponse de l'IA peut décrire ce qui était à l'écran
        let i = String(Motif(#"\d(?:[ .-]?\d){5,}"#).remplacer(issue, par: "•••").prefix(160))
        taches = Array((taches + [Tache(date: jour(horloge()), demande: String(caviarder(demande).prefix(300)), issue: caviarder(i))]).suffix(50))
        ecrire()
    }

    /// Commandes de mémoire, sans IA. Renvoie un message, ou nil.
    public func gerer(_ phrase: String) -> String? {
        let m = Motif(#"(?is)^\s*(?:retiens|souviens-toi|souviens toi|rappelle-toi|n'oublie pas|n’oublie pas)\s+(?:que\s+|qu['’])(.+)$"#).groupes(phrase)
        if m.count > 1, let t = m[1] {
            do { return "Retenu : " + (try ajouter(t)).texte } catch { return "Pas retenu : \(error)." }
        }
        let o = Motif(#"(?is)^\s*oublie\s+(?:que\s+|qu['’])(.+)$"#).groupes(phrase)
        if o.count > 1, let t = o[1] { return oublier(t) }
        if ["que sais-tu", "que sais-tu de moi", "qu'est-ce que tu sais de moi", "ta memoire", "montre ta memoire"].contains(simple(phrase)) {
            let n = notes.filter(\.valide).map(\.texte)
            return "En mémoire : " + (n.isEmpty ? "rien pour l'instant" : n.joined(separator: " ; ")) + "."
        }
        return nil
    }

    /// Ce que le cerveau reçoit au début d'une conversation : notes validées les plus utiles et dernières tâches.
    public func contexte(_ demande: String) -> String {
        let mots4 = Motif(#"\w{4,}"#)
        let mots = Set(mots4.toutes(simple(demande)))
        let valides = notes.filter(\.valide).enumerated()
            .sorted { a, b in
                let na = mots.intersection(mots4.toutes(simple(a.element.texte))).count
                let nb = mots.intersection(mots4.toutes(simple(b.element.texte))).count
                return na != nb ? na > nb : a.offset < b.offset
            }.map(\.element)
        var b: [String] = []
        if !valides.isEmpty {
            b.append("Mémoire (préférences et méthodes à appliquer d'office) :\n" + valides.prefix(40).map { "- (\($0.sorte), \($0.date)) \($0.texte)" }.joined(separator: "\n"))
        }
        if !taches.isEmpty {
            b.append("Tâches récentes, pour information seulement :\n" + taches.suffix(8).map {
                "- \($0.date) : \($0.demande.prefix(120)) -> \($0.issue.prefix(120))" }.joined(separator: "\n"))
        }
        return b.joined(separator: "\n\n")
    }
}

/// Enchaînements nommés par l'utilisateur (« retiens la routine soirée : ouvre Netflix puis monte le son »).
public final class Routines: @unchecked Sendable {
    let f: URL
    public private(set) var d: [String: String] = [:]

    public init(_ fichier: URL) {
        f = fichier
        if let data = try? Data(contentsOf: f), let lu = try? JSONDecoder().decode([String: String].self, from: data) { d = lu }
    }

    func ecrire() {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? e.encode(d) { try? ecrireFichierPrive(data, f) }
    }

    public func gerer(_ phrase: String, _ ctx: ContexteLocal = ContexteLocal()) -> String? {
        let m = Motif(#"(?is)^\s*(?:retiens|apprends|enregistre)\s+la routine\s+(.{1,40}?)\s*(?::|\bcomme\b|=)\s*(.+)$"#).groupes(phrase)
        if m.count > 2, let n = m[1], let etapes = m[2] {
            let nom = simplifier(n)
            if nom.isEmpty || RESERVES.contains(nom) || APPLIS[nom] != nil || comprendre(nom, ctx) != nil || decouper(etapes, ctx).contains(where: { $0 == nil }) {
                return "Pas enregistré : nom déjà pris par une commande, ou étape non comprise."
            }
            d[nom] = etapes.trimmingCharacters(in: .whitespacesAndNewlines)
            ecrire()
            return "Routine « \(nom) » enregistrée."
        }
        let o = Motif(#"^(?:oublie|supprime) la routine (.+)$"#).groupes(simplifier(phrase))
        if o.count > 1, let nom = o[1] {
            guard d.removeValue(forKey: nom) != nil else { return "Aucune routine « \(nom) »." }
            ecrire()
            return "Routine « \(nom) » oubliée."
        }
        if ["mes routines", "liste les routines"].contains(simplifier(phrase)) {
            return "Routines : " + (d.isEmpty ? "aucune" : d.keys.sorted().joined(separator: ", "))
        }
        return nil
    }

    public func developper(_ phrase: String) -> String {
        d[Motif(#"^(?:(?:lance |fais )?(?:la )?routine )?"#).remplacer(simplifier(phrase), par: "")] ?? phrase
    }
}

// MARK: - procédures apprises

/// Une étape d'une procédure (même format que le moteur Python : clé « ax » pour le rôle).
public struct EtapeRecette: Codable, Equatable, Sendable {
    public var action: String
    public var texte: String?
    public var role: String?
    public var nom: String?
    public var occ: Int?
    public var appli: String?
    public var cible: String?
    enum CodingKeys: String, CodingKey { case action, texte, role = "ax", nom, occ, appli, cible }
    public init(action: String, texte: String? = nil, role: String? = nil, nom: String? = nil, occ: Int? = nil,
                appli: String? = nil, cible: String? = nil) {
        self.action = action; self.texte = texte; self.role = role; self.nom = nom; self.occ = occ; self.appli = appli; self.cible = cible
    }
}

let QUESTION_RECETTE = Motif(#"^(?:quel|quelle|quels|quelles|combien|est-ce|qu'est|qu est|ou est|ou sont|quand|comment|pourquoi|"#
    + #"qui |lis|dis-moi|dis moi|resume|explique|montre|regarde|verifie|cherche)\b|\?\s*$"#)
let DEMANDE_INFO = Motif(#"\b(?:dis[- ]moi|combien|quel(?:le)?s?|est-ce que|lis[- ]moi|resume[- ]moi|explique[- ]moi|"#
    + #"donne[- ]moi|qu'est-ce|que dit|qu'y a-t-il|verifie si)\b"#)
let SECRET_RECETTE = Motif(#"(?i)mot de passe|password|\bmdp\b|code|\bcvv\b|\biban\b|carte|token|cl[ée]"#)
let FENTES = try! NSRegularExpression(pattern: #"«\s*([^»]{1,300}?)\s*»|"([^"]{1,300})"|“([^”]{1,300})”|(\b\d+(?:[.,]\d+)?\b)"#)
let FENTE = Motif(#"⟦(\d+)⟧"#)

/// « écris « bonjour » à 9 h » -> (« écris ⟦0⟧ a ⟦1⟧ h », [« bonjour », « 9 »]).
public func modeleRecette(_ consigne: String) -> (String, [String]) {
    let c = consigne.trimmingCharacters(in: .whitespacesAndNewlines)
    var valeurs: [String] = []
    var sortie = ""
    var debut = c.startIndex
    for m in FENTES.matches(in: c, range: NSRange(c.startIndex..., in: c)) {
        guard let r = Range(m.range, in: c) else { continue }
        sortie += c[debut..<r.lowerBound]
        let v = (1..<m.numberOfRanges).lazy.compactMap { Range(m.range(at: $0), in: c).map { String(c[$0]) } }.first ?? ""
        valeurs.append(v)
        sortie += "⟦\(valeurs.count - 1)⟧"
        debut = r.upperBound
    }
    sortie += c[debut...]
    return (simple(sortie), valeurs)
}

/// Remplace dans t chaque valeur de la demande par sa fente, sur des mots entiers seulement.
func trouer(_ t: String, _ valeurs: [String]) -> String {
    var t = t
    for (i, v) in valeurs.enumerated().sorted(by: { $0.element.count > $1.element.count }) where !v.isEmpty {
        t = Motif(#"(?<!\w)"# + NSRegularExpression.escapedPattern(for: v) + #"(?!\w)"#)
            .remplacer(t, par: NSRegularExpression.escapedTemplate(for: "⟦\(i)⟧"))
    }
    return t
}

func remplir(_ t: String, _ valeurs: [String]) -> String {
    var sortie = "", debut = t.startIndex
    for m in FENTE.re.matches(in: t, range: NSRange(t.startIndex..., in: t)) {
        guard let r = Range(m.range, in: t), let g = Range(m.range(at: 1), in: t), let i = Int(t[g]), i < valeurs.count else { continue }
        sortie += t[debut..<r.lowerBound] + valeurs[i]
        debut = r.upperBound
    }
    return sortie + t[debut...]
}

/// Procédures qui ont marché, gardées d'elles-mêmes (en silence) et refaites sans IA la fois suivante.
public final class Recettes: @unchecked Sendable {
    public struct Recette: Codable, Equatable, Sendable {
        public var etapes: [EtapeRecette]
        public var appris: String
        public var rejoue: Int
    }
    let f: URL
    public private(set) var d: [String: Recette] = [:]
    var derniere: String?
    var attente: (String, Recette)?
    var horloge: @Sendable () -> Date

    public init(_ fichier: URL, horloge: @escaping @Sendable () -> Date = { Date() }) {
        f = fichier
        self.horloge = horloge
        if let data = try? Data(contentsOf: f), let lu = try? JSONDecoder().decode([String: Recette].self, from: data) { d = lu }
    }

    func ecrire() {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? e.encode(d) { try? ecrireFichierPrive(data, f) }
    }

    /// Prépare la procédure si elle est rejouable sans risque ; le Pilote la garde aussitôt (`retenir`).
    @discardableResult
    public func proposer(_ consigne: String, _ etapes: [EtapeRecette]) -> String? {
        let (cle, valeurs) = modeleRecette(consigne)
        attente = nil
        if etapes.isEmpty || QUESTION_RECETTE.trouve(cle) || DEMANDE_INFO.trouve(cle) || cle.count < 4 || etapes.count > 40 { return nil }
        var sortie: [EtapeRecette] = []
        for var e in etapes {
            if !["ouvrir", "touche", "attendre", "defiler"].contains(e.action) {
                // un élément sans nom, masqué, ou parmi des homonymes ne se retrouve pas de façon sûre
                guard let nom = e.nom, !nom.isEmpty, !nom.contains("•••"), (e.occ ?? 0) == 0 else { return nil }
                e.nom = trouer(nom, valeurs)
            }
            if e.action == "ouvrir", let c = e.cible { e.cible = trouer(c, valeurs) }
            if let t = e.texte, ["ecrire", "remplacer"].contains(e.action) {
                if SECRET_RECETTE.trouve(t) { return nil }
                e.texte = trouer(t, valeurs)
            }
            sortie.append(e)
        }
        attente = (cle, Recette(etapes: sortie, appris: jour(horloge()), rejoue: 0))
        return cle
    }

    @discardableResult
    public func retenir() -> String? {
        guard let (cle, r) = attente else { return nil }
        d[cle] = r
        derniere = cle
        attente = nil
        ecrire()
        return cle
    }

    public func trouver(_ consigne: String) -> (String, [EtapeRecette])? {
        let (cle, valeurs) = modeleRecette(consigne)
        guard let r = d[cle] else { return nil }
        var etapes: [EtapeRecette] = []
        for var e in r.etapes {
            for k in [\EtapeRecette.texte, \EtapeRecette.nom, \EtapeRecette.cible] {
                guard let v = e[keyPath: k] else { continue }
                if FENTE.re.matches(in: v, range: NSRange(v.startIndex..., in: v)).contains(where: { m in
                    Range(m.range(at: 1), in: v).flatMap { Int(v[$0]) }.map { $0 >= valeurs.count } ?? true }) { return nil }
                e[keyPath: k] = remplir(v, valeurs)
            }
            etapes.append(e)
        }
        return (cle, etapes)
    }

    public func reussi(_ cle: String) {
        guard d[cle] != nil else { return }
        d[cle]!.rejoue += 1
        ecrire()
    }

    public func gerer(_ phrase: String) -> String? {
        let s = simple(phrase)
        if ["retiens", "retiens cette procedure", "retiens la procedure", "garde la", "garde-la", "apprends la", "apprends-la"].contains(s) {
            if let cle = retenir() { return "Procédure « \(cle) » retenue : la prochaine fois, je la refais sans IA." }
            return "Rien à retenir pour l'instant."
        }
        if ["oublie cette procedure", "oublie la derniere procedure", "n'apprends pas ca"].contains(s) {
            if let v = derniere, d.removeValue(forKey: v) != nil {
                ecrire()
                derniere = nil
                return "Procédure « \(v) » oubliée."
            }
            return "Aucune procédure récente à oublier."
        }
        let m = Motif(#"^oublie la procedure (.+)$"#).groupes(s)
        if m.count > 1, let n = m[1] {
            let cle = modeleRecette(n).0
            guard d.removeValue(forKey: cle) != nil else { return "Aucune procédure « \(cle) »." }
            ecrire()
            return "Procédure « \(cle) » oubliée."
        }
        if ["mes procedures", "liste les procedures", "procedures apprises"].contains(s) {
            return "Procédures apprises : " + (d.isEmpty ? "aucune" : d.keys.sorted().joined(separator: "; "))
        }
        if ["oublie toutes les procedures", "efface les procedures"].contains(s) {
            d.removeAll()
            ecrire()
            return "Toutes les procédures apprises sont oubliées."
        }
        return nil
    }
}
