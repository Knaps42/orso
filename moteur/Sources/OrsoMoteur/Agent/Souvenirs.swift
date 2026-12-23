import Foundation

// Mémoire de conversation d'Orso, entièrement locale (~/.pilote-mac, fichiers 0600, textes caviardés) :
//  1. le fil en cours (fil.json) : 30 derniers échanges, tâche en cours, dernière appli/page/résultat ;
//     sauvegardé à chaque échange, rechargé au démarrage : une mise à jour ou un redémarrage n'efface plus rien ;
//  2. un résumé de chaque conversation à sa fermeture (conversations.json) : sujet, décisions, modifié, à faire ;
//  3. une recherche locale (BM25, Swift pur) dans tout l'historique (résumés + échanges archivés).
// Ce qui part vers un cerveau reste soumis à la politique (D2) par le Pilote.

public struct Echange: Codable, Equatable, Sendable {
    public var qui: String          // « toi » ou « orso »
    public var texte: String
    public var date: Date
}

public struct ContexteEcran: Codable, Equatable, Sendable {
    public var appli: String?
    public var page: String?
    public var resultat: String?
}

public struct Fil: Codable, Equatable, Sendable {
    public var id: String
    public var debut: Date
    public var dernier: Date
    public var echanges: [Echange] = []
    public var tache: String?
    public var ecran: ContexteEcran = ContexteEcran()
    /// Le résumé de cette conversation a déjà été archivé (à refaire si elle continue).
    public var resumeFait = false
}

public struct Conversation: Codable, Equatable, Sendable {
    public var id: String
    public var debut: Date
    public var fin: Date
    public var resume: String
    public var echanges: [Echange]
}

/// Un passage retrouvé par la recherche.
public struct Passage: Equatable, Sendable {
    public var texte: String
    public var date: Date
    public var score: Double
    public var conversation: String
}

public final class Souvenirs: @unchecked Sendable {
    public static let MAX_ECHANGES = 30
    public static let REPRISE: TimeInterval = 30 * 60      // un fil de moins de 30 min reprend tel quel
    public static let MAX_CONVERSATIONS = 300

    let dossier: URL
    var horloge: @Sendable () -> Date
    public private(set) var fil: Fil
    public private(set) var conversations: [Conversation] = []

    var fichierFil: URL { dossier.appendingPathComponent("fil.json") }
    var fichierConversations: URL { dossier.appendingPathComponent("conversations.json") }

    public init(_ dossier: URL, horloge: @escaping @Sendable () -> Date = { Date() }) {
        self.dossier = dossier
        self.horloge = horloge
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        let maintenant = horloge()
        fil = Fil(id: hexAleatoire(), debut: maintenant, dernier: maintenant)
        if let data = try? Data(contentsOf: fichierConversations), let c = try? d.decode([Conversation].self, from: data) { conversations = c }
        if let data = try? Data(contentsOf: fichierFil), let f = try? d.decode(Fil.self, from: data) { fil = f }
    }

    // MARK: stockage

    func ecrire<T: Encodable>(_ v: T, _ f: URL) {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        e.outputFormatting = [.withoutEscapingSlashes]
        if let d = try? e.encode(v) { try? ecrireFichierPrive(d, f) }
    }
    func sauverFil() { ecrire(fil, fichierFil) }
    func sauverConversations() { ecrire(conversations, fichierConversations) }

    // MARK: le fil

    /// Le fil a-t-il servi récemment (moins de 30 min) ?
    public func filRecent(_ maintenant: Date) -> Bool {
        !fil.echanges.isEmpty && maintenant.timeIntervalSince(fil.dernier) < Souvenirs.REPRISE
    }

    public func noter(_ qui: String, _ texte: String) {
        let t = String(caviarder(texte.trimmingCharacters(in: .whitespacesAndNewlines)).prefix(1500))
        guard !t.isEmpty else { return }
        let m = horloge()
        fil.echanges.append(Echange(qui: qui, texte: t, date: m))
        if fil.echanges.count > Souvenirs.MAX_ECHANGES { fil.echanges.removeFirst(fil.echanges.count - Souvenirs.MAX_ECHANGES) }
        fil.dernier = m
        fil.resumeFait = false
        sauverFil()
    }

    /// Retire le dernier échange s'il est bien cette phrase (une réplique de film jugée « pas pour Orso »).
    public func retirerDerniere(qui: String, _ texte: String) {
        let t = String(caviarder(texte.trimmingCharacters(in: .whitespacesAndNewlines)).prefix(1500))
        guard let i = fil.echanges.lastIndex(where: { $0.qui == qui }), fil.echanges[i].texte == t else { return }
        fil.echanges.remove(at: i)
        sauverFil()
    }

    public func noterTache(_ t: String?) {
        fil.tache = t.map { String(caviarder($0).prefix(300)) }
        sauverFil()
    }

    public func noterEcran(appli: String?, page: String?, resultat: String?) {
        fil.ecran = ContexteEcran(appli: appli.map { String(caviarder($0).prefix(80)) }, page: page.map { String(caviarder($0).prefix(120)) },
                                  resultat: resultat.map { String(caviarder($0).prefix(200)) })
        sauverFil()
    }

    /// Le fil tel qu'on le redonne à une nouvelle session de cerveau (sans la dernière phrase, déjà dans la demande).
    public func texteFil(saufDernier: Bool = true) -> String {
        var e = fil.echanges
        if saufDernier, e.last?.qui == "toi" { e.removeLast() }
        guard !e.isEmpty else { return "" }
        var lignes = e.map { ($0.qui == "toi" ? "Utilisateur : " : "Orso : ") + $0.texte }
        if let t = fil.tache { lignes.append("Tâche en cours : \(t)") }
        let ecran = [fil.ecran.appli.map { "appli \($0)" }, fil.ecran.page.map { "page « \($0) »" },
                     fil.ecran.resultat.map { "résultat : \($0)" }].compactMap { $0 }
        if !ecran.isEmpty { lignes.append("Dernier état : " + ecran.joined(separator: ", ")) }
        return lignes.joined(separator: "\n")
    }

    // MARK: résumés

    /// Résumé local (extractif) : sujet, décisions, modifié, à faire — sans IA.
    public func resumeLocal() -> String {
        let toi = fil.echanges.filter { $0.qui == "toi" }.map(\.texte)
        let orso = fil.echanges.filter { $0.qui == "orso" }.map(\.texte)
        let sujet = toi.first.map { String($0.prefix(160)) } ?? "(rien)"
        let decisions = toi.dropFirst().suffix(4).map { String($0.prefix(120)) }
        let modifie = orso.filter { MODIFIE.trouve(simple($0)) }.suffix(3).map { String($0.prefix(140)) }
        var afaire: [String] = []
        if let t = fil.tache { afaire.append(t) }
        if let q = orso.last, q.hasSuffix("?") { afaire.append("répondre à : " + String(q.prefix(140))) }
        if let r = orso.last, ABANDON.trouve(simple(r)) { afaire.append("reprendre : " + String(r.prefix(140))) }
        return ["Sujet : " + sujet,
                "Décisions : " + (decisions.isEmpty ? "aucune" : decisions.joined(separator: " ; ")),
                "Modifié : " + (modifie.isEmpty ? "rien de signalé" : modifie.joined(separator: " ; ")),
                "À faire : " + (afaire.isEmpty ? "rien" : afaire.joined(separator: " ; ")),
                fil.ecran.appli.map { "Dernière appli : " + $0 + (fil.ecran.page.map { " — " + $0 } ?? "") } ?? ""]
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// Archive la conversation en cours avec ce résumé (remplace un résumé précédent de la même conversation).
    public func archiver(resume: String) {
        guard !fil.echanges.isEmpty else { return }
        let c = Conversation(id: fil.id, debut: fil.debut, fin: fil.dernier, resume: String(caviarder(resume).prefix(2000)), echanges: fil.echanges)
        conversations.removeAll { $0.id == c.id }
        conversations.append(c)
        if conversations.count > Souvenirs.MAX_CONVERSATIONS { conversations.removeFirst(conversations.count - Souvenirs.MAX_CONVERSATIONS) }
        fil.resumeFait = true
        sauverConversations()
        sauverFil()
    }

    /// Nouveau fil (l'ancien a été archivé, ou oublié).
    public func nouveauFil() {
        let m = horloge()
        fil = Fil(id: hexAleatoire(), debut: m, dernier: m)
        sauverFil()
    }

    /// « Oublie ça » : la conversation en cours disparaît, sans résumé.
    public func oublierFil() {
        conversations.removeAll { $0.id == fil.id }
        sauverConversations()
        nouveauFil()
    }

    /// « Efface ma mémoire » : fil et historique effacés pour de bon (fichiers supprimés).
    public func toutEffacer() {
        conversations = []
        try? FileManager.default.removeItem(at: fichierConversations)
        try? FileManager.default.removeItem(at: fichierFil)
        let m = horloge()
        fil = Fil(id: hexAleatoire(), debut: m, dernier: m)
    }

    // MARK: recherche (BM25)

    struct Document { var texte: String; var date: Date; var conversation: String; var mots: [String] }

    func documents() -> [Document] {
        var docs: [Document] = []
        for c in conversations {
            docs.append(Document(texte: c.resume, date: c.fin, conversation: c.id, mots: Souvenirs.mots(c.resume)))
            // échanges par paires (phrase de l'utilisateur + réponse d'Orso)
            var i = 0
            while i < c.echanges.count {
                let morceau = c.echanges[i..<min(i + 2, c.echanges.count)]
                let t = morceau.map { ($0.qui == "toi" ? "Utilisateur : " : "Orso : ") + $0.texte }.joined(separator: "\n")
                docs.append(Document(texte: t, date: morceau.last!.date, conversation: c.id, mots: Souvenirs.mots(t)))
                i += 2
            }
        }
        return docs
    }

    static let VIDES: Set<String> = ["le", "la", "les", "un", "une", "des", "de", "du", "et", "au", "aux", "en", "dans", "pour", "sur",
        "par", "avec", "ce", "cet", "cette", "ces", "mon", "ma", "mes", "ton", "ta", "tes", "son", "sa", "ses", "que", "qui", "quoi",
        "ou", "est", "sont", "je", "tu", "il", "elle", "on", "nous", "vous", "ils", "elles", "me", "te", "se", "lui", "ne", "pas",
        "plus", "fait", "faire", "ca", "qu", "c", "l", "d", "j", "n", "s", "t", "m", "y", "a", "orso", "utilisateur", "moi", "toi",
        "etait", "faisait", "disait", "souviens", "rappelles", "reviens", "revenons", "tout", "bien", "oui", "non"]

    static func mots(_ t: String) -> [String] {
        simple(t).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
            .filter { $0.count >= 2 && !VIDES.contains($0) }
    }

    /// Les `k` passages les plus pertinents (BM25, k1 = 1,2, b = 0,75), dans l'historique archivé.
    public func chercher(_ requete: String, k: Int = 3) -> [Passage] {
        let q = Array(Set(Souvenirs.mots(requete)))
        let docs = documents()
        guard !q.isEmpty, !docs.isEmpty else { return [] }
        let n = Double(docs.count)
        let moyenne = docs.map { Double($0.mots.count) }.reduce(0, +) / n
        var df: [String: Int] = [:]
        for d in docs { for m in Set(d.mots) where q.contains(m) { df[m, default: 0] += 1 } }
        var notes: [(Double, Document)] = []
        for d in docs {
            var tf: [String: Int] = [:]
            for m in d.mots where q.contains(m) { tf[m, default: 0] += 1 }
            var s = 0.0
            for (m, f) in tf {
                let nd: Double = Double(df[m] ?? 0)
                let idf: Double = log(1.0 + (n - nd + 0.5) / (nd + 0.5))
                let ff: Double = Double(f)
                let longueur: Double = Double(d.mots.count) / max(moyenne, 1.0)
                let norme: Double = ff + 1.2 * (0.25 + 0.75 * longueur)
                s += idf * ff * 2.2 / norme
            }
            if s > 0 { notes.append((s, d)) }
        }
        var vus = Set<String>()
        return notes.sorted { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1.date > $1.1.date }
            .filter { vus.insert($0.1.texte).inserted }
            .prefix(k).map { Passage(texte: String($0.1.texte.prefix(400)), date: $0.1.date, score: $0.0, conversation: $0.1.conversation) }
    }

    /// La dernière conversation archivée (« reviens à ce qu'on faisait »).
    public var derniere: Conversation? { conversations.last }
}

/// « reviens à ce qu'on faisait », « tu te souviens de… » : on puise dans l'historique.
public let SOUVIENS = Motif(#"(?:reviens|revenons|retourne|retournons|on reprend|reprenons)\b.*\b(?:ce qu'on|la ou on|ou on en|ce que)|"#
    + #"\btu te (?:souviens|rappelles)|\bsouviens-toi|\brappelle-toi\b|\bon en etait ou|\bou on en etait|\bla derniere fois\b|\bl'autre jour\b"#)
/// Orso rend la main (« je n'y arrive pas »…).
let ABANDON = Motif(#"je n'y arrive pas|je n'arrive pas|je ne peux pas|je n'ai pas (?:reussi|pu)|impossible (?:de|d')|je prefere te le dire|"#
    + #"je ne parviens pas|ca ne marche pas|echec|je bloque|je suis bloque"#)
let MODIFIE = Motif(#"\b(?:modifie|change|enregistre|ecrit|envoye|publie|supprime|ajoute|remplace|mis a jour|reordonne|deplace|ferme|ouvert)\b"#)
