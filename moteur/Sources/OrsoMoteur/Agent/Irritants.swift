import Foundation

// Journal des irritants pour l'audit quotidien : ~/.pilote-mac/irritants.jsonl (0600), une ligne JSON par
// anomalie {ts, type, detail, version}. Rien de secret : jamais la valeur d'un champ (mot de passe, code),
// textes caviardés et tronqués à 300 caractères. Les lignes de plus de 7 jours sont retirées.
//
// Types : ignoree, phrase_coupee, outil_echec, bloque, refus, abandon, correction, repetition, latence,
// erreur_cerveau, plantage_moteur, voix_repli, signalement, precoce_divergente, echo, accord_relance,
// nom_mal_compris (la phrase commençait par un mot proche de « Orso » — « Ours », « as »… — mais a été refusée),
// pas_pour_moi (« c'est pas moi / pas à toi » : déclenchement à tort ; ou l'IA a jugé la phrase non adressée à Orso —
// film, télé — et rien n'a été montré ni dit), voix_inscription, voix_apprise, latence_tours (réflexion de l'IA entre deux
// outils et durée de chaque outil, quand c'est lent), bulle_excuse (« je ne vois pas ma bulle » remplacé), reponse_longue
// (réponse de plus de 450 caractères sans détail demandé).
// capture_audit (remarque sur l'affichage : nom de la capture des fenêtres d'Orso dans ~/.pilote-mac/audit/ et
// leurs cadres ; voir AuditVisuel dans Mac/AffichageLogique.swift).
// `ignoree` : la raison et la longueur seulement (le texte entendu, souvent d'un tiers, seulement en diagnostic) ;
// `abandon` : la demande, jamais le contenu de la réponse. « Oublie tout » efface le fichier.

public final class Irritants: @unchecked Sendable {
    public static let DUREE: TimeInterval = 7 * 24 * 3600
    public static let MAX_DETAIL = 300

    let fichier: URL
    let horloge: @Sendable () -> Date
    private let v = NSLock()
    private var version = "?"
    private var dernierePurge = Date.distantPast

    public init(_ dossier: URL, horloge: @escaping @Sendable () -> Date = { Date() }) {
        fichier = dossier.appendingPathComponent("irritants.jsonl")
        self.horloge = horloge
    }

    public func reglerVersion(_ x: String) { v.withLock { version = x } }

    static func format() -> ISO8601DateFormatter {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }

    public func noter(_ type: String, _ detail: String) {
        let maintenant = horloge()
        let d = String(caviarder(detail.split(whereSeparator: { $0.isNewline }).joined(separator: " ")).prefix(Irritants.MAX_DETAIL))
        let ligne: [String: Any] = ["ts": Irritants.format().string(from: maintenant), "type": type, "detail": d,
                                    "version": v.withLock { version }]
        guard let data = try? JSONSerialization.data(withJSONObject: ligne, options: [.sortedKeys]) else { return }
        v.lock(); defer { v.unlock() }
        if maintenant.timeIntervalSince(dernierePurge) > 3600 { purgerVerrouille(maintenant) }
        let fm = FileManager.default
        if !fm.fileExists(atPath: fichier.path) {
            try? fm.createDirectory(at: fichier.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            _ = fm.createFile(atPath: fichier.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard let h = try? FileHandle(forWritingTo: fichier) else { return }
        defer { try? h.close() }
        _ = try? h.seekToEnd()
        try? h.write(contentsOf: data + Data("\n".utf8))
    }

    /// Retire les lignes de plus de 7 jours (fait au plus une fois par heure).
    func purgerVerrouille(_ maintenant: Date) {
        dernierePurge = maintenant
        guard let texte = try? String(contentsOf: fichier, encoding: .utf8) else { return }
        let f = Irritants.format()
        let gardees = texte.split(separator: "\n").filter { l in
            guard let j = try? JSONSerialization.jsonObject(with: Data(l.utf8)) as? [String: Any],
                  let ts = (j["ts"] as? String).flatMap(f.date(from:)) else { return false }
            return maintenant.timeIntervalSince(ts) < Irritants.DUREE
        }
        try? ecrireFichierPrive(Data((gardees.joined(separator: "\n") + (gardees.isEmpty ? "" : "\n")).utf8), fichier)
    }

    public func purger() { v.withLock { purgerVerrouille(horloge()) } }

    /// « Oublie tout » : le journal part avec le reste de la mémoire.
    public func toutEffacer() {
        v.withLock { try? FileManager.default.removeItem(at: fichier) }
    }

    /// Lignes du journal (pour les essais et l'audit).
    public func lire() -> [[String: Any]] {
        guard let texte = try? String(contentsOf: fichier, encoding: .utf8) else { return [] }
        return texte.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
    }

    /// Au démarrage du moteur : vrai si le précédent ne s'est pas arrêté proprement (plantage noté).
    @discardableResult
    public func demarrageMoteur() -> Bool {
        let marque = fichier.deletingLastPathComponent().appendingPathComponent("moteur_en_marche")
        let fm = FileManager.default
        let plante = fm.fileExists(atPath: marque.path)
        if plante { noter("plantage_moteur", "le moteur précédent ne s'est pas arrêté proprement (relancé)") }
        _ = fm.createFile(atPath: marque.path, contents: Data(Irritants.format().string(from: horloge()).utf8),
                          attributes: [.posixPermissions: 0o600])
        return plante
    }

    public func arretMoteur() {
        try? FileManager.default.removeItem(at: fichier.deletingLastPathComponent().appendingPathComponent("moteur_en_marche"))
    }
}

/// « non », « c'est pas ça », « tu as mal compris » : l'utilisateur corrige Orso.
let CORRECTION = Motif(#"^(?:non\b|nan\b|mais non|c'est pas ca|ce n'est pas ca|pas ca|pas comme ca|tu as mal compris|t'as mal compris|"#
    + #"tu n'as pas compris|t'as rien compris|je t'ai dit|j'ai dit|je te dis|arrete de|c'est faux|mauvais)"#)
/// « Orso, note ça comme un problème » : signalement pour l'audit.
let SIGNALEMENT = Motif(#"(?:note|marque|garde|enregistre) (?:ca|cela|ceci) comme (?:un )?(?:probleme|bug|souci|irritant)|"#
    + #"(?:signale|note) (?:un|le|ce) (?:probleme|bug|souci)|c'est un bug|ca c'est un probleme"#)
