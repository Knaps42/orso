import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Remontée ANONYME des irritants (audit quotidien), seulement si ~/.pilote-mac/remontee_ok existe (case
// « Aider à améliorer Orso », décochée par défaut). Toutes les heures et à la fermeture du moteur, le journal
// irritants.jsonl depuis le dernier envoi devient des COMPTES par type : {type, n, duree_ms? (médiane, latences),
// cause? (code court d'une liste blanche)}. Le champ `detail` n'est JAMAIS envoyé : seule une cause courte en est
// déduite, et seulement si elle figure dans la liste blanche (retours/liste_blanche.json, la même côté serveur).
// Le lot porte aussi un identifiant aléatoire renouvelé chaque mois, la version d'Orso, la puce (intel/apple)
// et le numéro majeur de macOS. Rien d'autre. Détail exact : docs/REMONTEE_ANONYME.md.
// État : ~/.pilote-mac/remontee.json (0600) {dernier_envoi, id_anonyme, mois_id}.

public final class Remontee: @unchecked Sendable {
    public static let ADRESSE = URL(string: "https://orso-retours.vercel.app/api/irritants")!
    public static let INTERVALLE: TimeInterval = 3600
    public static let MAX_EVENEMENTS = 200
    public static let FICHIER_OK = "remontee_ok"
    public static let FICHIER_ETAT = "remontee.json"

    /// Causes permises par type (même liste que retours/liste_blanche.json ; « @outils » = noms des outils).
    public static let TYPES: [String: [String]] = [
        "ignoree": ["autre_voix", "echo", "nom_mal_compris", "voix_pas_apprise", "fragment", "pas_adressee"],
        "phrase_coupee": [], "outil_echec": ["@outils", "ordre_local", "ouverture_anticipee"], "bloque": ["@outils"],
        "refus": [], "abandon": ["apres_essai", "definitif"], "correction": [], "repetition": ["demande", "canal_essai"],
        "latence": ["action", "mot"], "latence_coup": ["coup", "resume"], "latence_tours": [], "erreur_cerveau": [],
        "plantage_moteur": [], "voix_repli": ["empreinte_perimee", "micro_sans_traitement"], "signalement": [],
        "precoce_divergente": [], "echo": [], "accord_relance": [], "nom_mal_compris": [], "pas_pour_moi": [],
        "voix_inscription": ["phrases_differentes", "abandonnee", "annulee"], "voix_apprise": [], "bulle_excuse": [],
        "reponse_longue": [], "capture_audit": [], "attente_vide": [],
        "mode_rapide": ["absent", "nonConnecte", "confidentialite", "budget", "reseau", "fournisseur", "interrompu",
                        "configuration", "indisponible"],
    ]
    public static let OUTILS: [String] = ["agir", "agir_sur", "attendre_changement", "boutons", "chercher", "demander_accord",
                                          "ecrire_fichier", "ignorer", "mode_rapide", "ouvrir", "ranger", "regarder",
                                          "se_souvenir", "terminal", "voir", "zoomer"]
    public static let AVEC_DUREE: Set<String> = ["latence", "latence_coup", "latence_tours"]

    public struct Evenement: Codable, Equatable, Sendable {
        public var type: String
        public var n: Int
        public var duree_ms: Int?
        public var cause: String?
    }

    struct Lot: Codable {
        var id_anonyme: String
        var version: String
        var puce: String
        var macos: Int
        var evenements: [Evenement]
    }

    struct Etat: Codable, Equatable {
        var dernier_envoi: String?
        var id_anonyme: String
        var mois_id: String
    }

    public enum Resultat: Equatable, Sendable { case nonConsentie, rien, envoye, echec(Int?), enCours }

    /// Envoi HTTP : renvoie le statut, nil si le réseau a échoué. Remplaçable pour les essais.
    public typealias Envoi = @Sendable (URLRequest) async -> Int?

    let dossier: URL
    let adresse: URL
    let horloge: @Sendable () -> Date
    let envoi: Envoi
    let puce: String
    let macos: Int
    private let v = NSLock()
    private var version = "inconnue"
    private var enCours = false

    public init(dossier: URL, adresse: URL = Remontee.ADRESSE, horloge: @escaping @Sendable () -> Date = { Date() },
                puce: String = Remontee.pucePropre(), macos: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
                envoi: Envoi? = nil) {
        self.dossier = dossier
        self.adresse = adresse
        self.horloge = horloge
        self.puce = puce
        self.macos = min(99, max(10, macos))
        self.envoi = envoi ?? Remontee.envoiURLSession
    }

    public static func pucePropre() -> String {
        #if arch(arm64)
        return "apple"
        #else
        return "intel"
        #endif
    }

    /// Version d'Orso : « 0.91 » ; tout autre texte devient « inconnue ».
    public func reglerVersion(_ x: String) {
        let ok = x.range(of: #"^\d{1,4}(\.\d{1,4}){0,3}$"#, options: .regularExpression) != nil
        v.withLock { version = ok ? x : "inconnue" }
    }

    // MARK: - consentement

    public static func consentie(_ dossier: URL) -> Bool {
        FileManager.default.fileExists(atPath: dossier.appendingPathComponent(FICHIER_OK).path)
    }

    /// Case « Aider à améliorer Orso » : crée ou supprime remontee_ok. Le retrait oublie aussi l'identifiant.
    /// Au consentement, l'envoi commence à partir de maintenant (rien d'antérieur ne part).
    public static func reglerConsentement(_ oui: Bool, dossier: URL, maintenant: Date = Date()) {
        let fm = FileManager.default
        let ok = dossier.appendingPathComponent(FICHIER_OK), etat = dossier.appendingPathComponent(FICHIER_ETAT)
        if oui {
            try? fm.createDirectory(at: dossier, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if !fm.fileExists(atPath: ok.path) {
                _ = fm.createFile(atPath: ok.path, contents: Data(), attributes: [.posixPermissions: 0o600])
                try? fm.removeItem(at: etat)
                _ = Remontee(dossier: dossier).etatCourant(maintenant)
            }
        } else {
            try? fm.removeItem(at: ok)
            try? fm.removeItem(at: etat)
        }
    }

    // MARK: - état et identifiant anonyme

    static func mois(_ d: Date) -> String {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        let x = c.dateComponents([.year, .month], from: d)
        return String(format: "%04d-%02d", x.year ?? 0, x.month ?? 0)
    }

    var fichierEtat: URL { dossier.appendingPathComponent(Remontee.FICHIER_ETAT) }

    func lireEtat() -> Etat? {
        guard let d = try? Data(contentsOf: fichierEtat) else { return nil }
        return try? JSONDecoder().decode(Etat.self, from: d)
    }

    func ecrireEtat(_ e: Etat) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        guard let d = try? enc.encode(e) else { return }
        try? FileManager.default.createDirectory(at: dossier, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? ecrireFichierPrive(d, fichierEtat)
    }

    /// État lu (créé au besoin, départ = maintenant) ; l'identifiant change à chaque nouveau mois (UTC).
    func etatCourant(_ maintenant: Date) -> Etat {
        let m = Remontee.mois(maintenant)
        var e = lireEtat() ?? Etat(dernier_envoi: Irritants.format().string(from: maintenant), id_anonyme: Remontee.nouvelID(), mois_id: m)
        if e.mois_id != m || !Remontee.estUUID(e.id_anonyme) { e.id_anonyme = Remontee.nouvelID(); e.mois_id = m }
        ecrireEtat(e)
        return e
    }

    static func nouvelID() -> String { UUID().uuidString.lowercased() }
    static func estUUID(_ s: String) -> Bool {
        s.range(of: #"^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$"#, options: .regularExpression) != nil
    }

    // MARK: - agrégat (jamais de texte)

    /// Cause courte déduite du détail, seulement si elle est dans la liste blanche du type ; sinon nil.
    public static func cause(_ type: String, _ detail: String) -> String? {
        let d = detail
        var c: String?
        switch type {
        case "ignoree":
            let raisons: [(String, String)] = [("raison : autre voix", "autre_voix"), ("raison : écho d'Orso", "echo"),
                ("raison : nom mal compris", "nom_mal_compris"), ("raison : sans le nom, voix pas encore apprise", "voix_pas_apprise"),
                ("raison : bout de phrase sans suite", "fragment"), ("raison : pas adressée à Orso", "pas_adressee")]
            c = raisons.first { d.hasPrefix($0.0) }?.1
        case "outil_echec", "bloque":
            if d.hasPrefix("ordre local :") { c = "ordre_local" }
            else if d.hasPrefix("ouverture anticipée :") { c = "ouverture_anticipee" }
            else if let r = d.range(of: " : ") { c = String(d[..<r.lowerBound]) }
        case "abandon":
            c = d.hasPrefix("après un essai") ? "apres_essai" : d.hasPrefix("définitif") ? "definitif" : nil
        case "repetition":
            c = d.hasPrefix("canal d'essai") ? "canal_essai" : d.hasPrefix("même demande") ? "demande" : nil
        case "latence":
            c = d.contains("1re action") ? "action" : d.contains("1er mot") ? "mot" : nil
        case "latence_coup":
            c = d.hasPrefix("résumé de la tâche") ? "resume" : "coup"
        case "voix_repli":
            c = d.contains("empreinte vocale") ? "empreinte_perimee" : d.contains("micro sans traitement") ? "micro_sans_traitement" : nil
        case "voix_inscription":
            c = d.hasPrefix("inscription ratée") ? "phrases_differentes" : d.contains("abandonnée") ? "abandonnee"
                : d.contains("annulée") ? "annulee" : nil
        case "mode_rapide":
            if let a = d.firstIndex(of: "("), let b = d[a...].firstIndex(of: ")") { c = String(d[d.index(after: a)..<b]) }
        default: c = nil
        }
        guard let x = c, causesPermises(type).contains(x) else { return nil }
        return x
    }

    static func causesPermises(_ type: String) -> Set<String> {
        Set((TYPES[type] ?? []).flatMap { $0 == "@outils" ? OUTILS : [$0] })
    }

    /// Durée en millisecondes pour les latences (le nombre de secondes écrit par le moteur), sinon nil.
    public static func duree(_ type: String, _ detail: String) -> Int? {
        guard AVEC_DUREE.contains(type) else { return nil }
        let motif: String
        switch type {
        case "latence_tours": motif = #"réflexion de l'IA (\d+(?:\.\d+)?) s"#
        case "latence_coup" where detail.hasPrefix("résumé de la tâche"): motif = #"moyenne (\d+(?:\.\d+)?) s"#
        default: motif = #"^(\d+(?:\.\d+)?) s"#
        }
        guard let re = try? NSRegularExpression(pattern: motif),
              let m = re.firstMatch(in: detail, range: NSRange(detail.startIndex..., in: detail)),
              let r = Range(m.range(at: 1), in: detail), let s = Double(detail[r]), s.isFinite, s >= 0, s <= 3600 else { return nil }
        return Int((s * 1000).rounded())
    }

    /// Lignes du journal entre `depuis` (exclu) et `jusqua` (inclus) → comptes par (type, cause).
    /// Les essais (« (essai) ») et les types hors liste blanche ne partent pas.
    public static func agreger(_ lignes: [[String: Any]], depuis: Date?, jusqua: Date) -> [Evenement] {
        let f = Irritants.format()
        var groupes: [String: (type: String, cause: String?, n: Int, durees: [Int])] = [:]
        for l in lignes {
            guard let type = l["type"] as? String, TYPES[type] != nil,
                  let ts = (l["ts"] as? String).flatMap(f.date(from:)), ts <= jusqua, depuis.map({ ts > $0 }) ?? true else { continue }
            let detail = l["detail"] as? String ?? ""
            if detail.contains("(essai)") { continue }
            let c = cause(type, detail)
            let cle = type + "|" + (c ?? "")
            var g = groupes[cle] ?? (type, c, 0, [])
            g.n += 1
            if let d = duree(type, detail) { g.durees.append(d) }
            groupes[cle] = g
        }
        return groupes.values.sorted { $0.n != $1.n ? $0.n > $1.n : ($0.type, $0.cause ?? "") < ($1.type, $1.cause ?? "") }
            .prefix(MAX_EVENEMENTS)
            .map { Evenement(type: $0.type, n: min($0.n, 100_000), duree_ms: mediane($0.durees), cause: $0.cause) }
    }

    static func mediane(_ l: [Int]) -> Int? {
        guard !l.isEmpty else { return nil }
        let t = l.sorted(), m = t.count / 2
        return t.count % 2 == 1 ? t[m] : (t[m - 1] + t[m] + 1) / 2
    }

    /// Le lot prêt à partir (nil si pas consenti ou rien à envoyer), avec la borne de fin et l'état.
    func preparer(_ maintenant: Date) -> (corps: Data, borne: Date, etat: Etat)? {
        guard Remontee.consentie(dossier) else { return nil }
        let etat = etatCourant(maintenant)
        let depuis = etat.dernier_envoi.flatMap(Irritants.format().date(from:))
        let lignes = Irritants(dossier).lire()
        let evenements = Remontee.agreger(lignes, depuis: depuis, jusqua: maintenant)
        guard !evenements.isEmpty else { return nil }
        var lot = Lot(id_anonyme: etat.id_anonyme, version: v.withLock { version }, puce: puce, macos: macos, evenements: evenements)
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        while let corps = try? enc.encode(lot) {          // 16 Ko au plus (limite du serveur) : les plus rares d'abord retirés
            if corps.count <= 16 * 1024 { return (corps, maintenant, etat) }
            lot.evenements.removeLast()
            if lot.evenements.isEmpty { return nil }
        }
        return nil
    }

    /// Envoie maintenant ce qui s'est accumulé depuis le dernier envoi. En cas d'échec, rien n'est perdu
    /// (le prochain essai reprend au même point, dans la limite des 7 jours du journal).
    @discardableResult
    public func envoyerMaintenant() async -> Resultat {
        guard Remontee.consentie(dossier) else { return .nonConsentie }
        guard v.withLock({ () -> Bool in if enCours { return false }; enCours = true; return true }) else { return .enCours }
        defer { v.withLock { enCours = false } }
        let maintenant = horloge()
        guard let p = preparer(maintenant) else {
            if Remontee.consentie(dossier) {      // rien à dire : on avance quand même la borne
                var e = etatCourant(maintenant); e.dernier_envoi = Irritants.format().string(from: maintenant); ecrireEtat(e)
            }
            return .rien
        }
        var r = URLRequest(url: adresse, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 10)
        r.httpMethod = "POST"
        r.httpShouldHandleCookies = false
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("Orso", forHTTPHeaderField: "User-Agent")
        r.httpBody = p.corps
        let statut = await envoi(r)
        guard statut == 200 else { return .echec(statut) }
        // le consentement a pu être retiré pendant l'envoi : ne rien recréer dans ce cas
        guard Remontee.consentie(dossier) else { return .envoye }
        var e = p.etat
        e.dernier_envoi = Irritants.format().string(from: p.borne)
        ecrireEtat(e)
        return .envoye
    }

    /// À la fermeture : envoie, mais n'attend pas plus de `secondes` (l'arrêt de l'app est borné à 3 s).
    /// Si la réponse n'arrive pas à temps, la borne n'avance pas : le prochain lancement renverra ces comptes.
    public func envoyerAvantFermeture(auPlus secondes: TimeInterval = 2) async {
        final class Une: @unchecked Sendable {
            let v = NSLock(); var k: CheckedContinuation<Void, Never>?
            func finir() { v.withLock { let x = k; k = nil; return x }?.resume() }
        }
        let une = Une()
        await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in
            une.v.withLock { une.k = k }
            Task { _ = await self.envoyerMaintenant(); une.finir() }
            Task { try? await Task.sleep(nanoseconds: UInt64(max(0, secondes) * 1e9)); une.finir() }
        }
    }

    /// Toutes les heures tant que la tâche vit (le premier envoi une heure après le démarrage).
    public func boucle() async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: UInt64(Remontee.INTERVALLE * 1e9))
            if Task.isCancelled { break }
            _ = await envoyerMaintenant()
        }
    }

    /// Envoi réel : session éphémère, sans cookie ni cache, 10 s au plus.
    static let envoiURLSession: Envoi = { requete in
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 10
        c.timeoutIntervalForResource = 10
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let session = URLSession(configuration: c)
        defer { session.finishTasksAndInvalidate() }
        return await withCheckedContinuation { (k: CheckedContinuation<Int?, Never>) in
            session.dataTask(with: requete) { _, reponse, erreur in
                k.resume(returning: erreur == nil ? (reponse as? HTTPURLResponse)?.statusCode : nil)
            }.resume()
        }
    }
}
