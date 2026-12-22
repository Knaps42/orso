import Foundation

// Politique de confidentialité d'Orso : la barrière unique avant toute sortie de données.
// Port fidèle de app/confidentialite.py (spécification : docs/CAHIER_DES_CHARGES_PRIVACY_FIRST.md).
// La confidentialité est un filtre bloquant appliqué AVANT le routage et AVANT toute émission réseau.
//
// Classes : D0 public, D1 opérationnel, D2 personnel (demandes, texte des fenêtres, sorties du terminal),
// D3 sensible (audio, empreinte vocale, captures, presse-papiers, fichiers privés). Les secrets ne sont
// JAMAIS transmissibles, quel que soit le mode.
// Modes : local_strict (défaut), cloud_ponctuel (accord par tâche), cloud_autorise (fournisseurs activés,
// D3 avec un consentement distinct).
//
// Nouveau (21/12/2026, décision de l'utilisateur) : les captures pour Claude sont autorisées une fois pour
// toutes. Au démarrage, un fichier existant où « anthropic » n'a pas les captures les reçoit UNE fois
// (marqueur `migrations` dans le fichier), sans toucher au mode.

public enum ClasseDonnees: String, Codable, Hashable, Sendable, CaseIterable {
    case d0 = "D0", d1 = "D1", d2 = "D2", d3 = "D3", secret = "secret"
}

public enum ModeConfidentialite: String, Codable, Sendable, CaseIterable {
    case localStrict = "local_strict", cloudPonctuel = "cloud_ponctuel", cloudAutorise = "cloud_autorise"
    public var nom: String {
        switch self {
        case .localStrict: return "Local strict"
        case .cloudPonctuel: return "Cloud au cas par cas"
        case .cloudAutorise: return "Cloud autorisé"
        }
    }
}

public enum Verdict: String, Sendable { case allow, deny, requireConfirmation = "require_confirmation" }

public struct Decision: Equatable, Sendable {
    public var verdict: Verdict
    public var raison: String
    public var ok: Bool { verdict == .allow }
}

/// Destinataires réels connus. Un CLI qui tourne sur le Mac n'est pas une inférence locale.
public struct Fournisseur: Sendable {
    public var nom: String, distant: Bool, via: String
}
public let FOURNISSEURS: [String: Fournisseur] = [
    "anthropic": Fournisseur(nom: "Claude (Anthropic)", distant: true, via: "Claude Code (CLI local, inférence chez Anthropic)"),
    "openai": Fournisseur(nom: "OpenAI", distant: true, via: "API ou Codex"),
    "google": Fournisseur(nom: "Gemini (Google)", distant: true, via: "API ou Gemini CLI"),
    "grok": Fournisseur(nom: "xAI Grok", distant: true, via: "API"),
    "ollama": Fournisseur(nom: "Ollama", distant: false, via: "modèle local"),
    "apple": Fournisseur(nom: "Apple Foundation Models", distant: false, via: "modèle sur l'appareil"),
]
public func nomFournisseur(_ f: String) -> String { FOURNISSEURS[f]?.nom ?? f }

public struct DemandeTransfert: Sendable {
    public var fournisseur: String
    public var classes: Set<ClasseDonnees>
    public var finalite: String
    public var tache: String?
    /// nil : déduit de FOURNISSEURS (inconnu = distant)
    public var distant: Bool?
    public init(_ fournisseur: String, _ classes: Set<ClasseDonnees>, finalite: String = "agent Mac", tache: String? = nil, distant: Bool? = nil) {
        self.fournisseur = fournisseur; self.classes = classes; self.finalite = finalite; self.tache = tache; self.distant = distant
    }
    public var estDistant: Bool { distant ?? FOURNISSEURS[fournisseur]?.distant ?? true }
}

/// Ce qu'une tâche (ou un agent délégué) a le droit d'envoyer. Une délégation ne peut qu'en retirer.
public struct Droits: Equatable, Sendable {
    public var fournisseurs: Set<String>
    public var classes: Set<ClasseDonnees>
    public init(_ fournisseurs: Set<String> = [], _ classes: Set<ClasseDonnees> = []) { self.fournisseurs = fournisseurs; self.classes = classes }
    public func deleguer(fournisseurs f: Set<String>? = nil, classes c: Set<ClasseDonnees>? = nil) -> Droits {
        Droits(f.map { fournisseurs.intersection($0) } ?? fournisseurs, c.map { classes.intersection($0) } ?? classes)
    }
    public func couvre(_ d: DemandeTransfert) -> Bool { fournisseurs.contains(d.fournisseur) && d.classes.isSubset(of: classes) }
}

public struct ReglageFournisseur: Equatable, Sendable {
    public var classes: [ClasseDonnees]
    public var captures: Bool
    public init(classes: [ClasseDonnees] = [.d1, .d2], captures: Bool = false) { self.classes = classes; self.captures = captures }
}

/// Utilisée depuis une seule file (le Pilote). `@unchecked` : le Pilote est un acteur qui la possède.
public final class Politique: @unchecked Sendable {
    public static let MIGRATION_CAPTURES = "captures_claude_2026_12"

    public var fichier: URL?
    public private(set) var mode: ModeConfidentialite
    public var fournisseurs: [String: ReglageFournisseur]
    public private(set) var origine: String
    var ponctuels: [String: Set<ClasseDonnees>] = [:]      // "fournisseur\u{0}tache" -> classes
    var migrations: [String] = []
    /// Vrai si la migration des captures vient d'être appliquée à ce démarrage (à annoncer une fois).
    public private(set) var capturesMigrees = false

    public init(fichier: URL? = nil, mode: ModeConfidentialite = .localStrict, fournisseurs: [String: ReglageFournisseur] = [:],
                origine: String = "défaut") {
        self.fichier = fichier; self.mode = mode; self.fournisseurs = fournisseurs; self.origine = origine
    }

    // MARK: stockage

    /// Lit `dossier/confidentialite.json`. Sans fichier : Local strict, sauf si l'utilisateur a déjà validé
    /// l'étape « Claude » de l'installation (texte seulement).
    public static func charger(_ dossier: URL, claudeDejaChoisi: Bool = false) -> Politique {
        let f = dossier.appendingPathComponent("confidentialite.json")
        let p = Politique(fichier: f)
        if let data = try? Data(contentsOf: f), let d = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let m = d["mode"] as? String, let mode = ModeConfidentialite(rawValue: m) { p.mode = mode }
            for (k, v) in (d["fournisseurs"] as? [String: Any]) ?? [:] where FOURNISSEURS[k] != nil {
                let v = v as? [String: Any] ?? [:]
                let classes = ((v["classes"] as? [String]) ?? []).compactMap(ClasseDonnees.init(rawValue:)).filter { [.d1, .d2, .d3].contains($0) }
                p.fournisseurs[k] = ReglageFournisseur(classes: classes, captures: (v["captures"] as? Bool) ?? false)
            }
            p.origine = String(((d["origine"] as? String) ?? "fichier").prefix(200))
            p.migrations = (d["migrations"] as? [String]) ?? []
            if !p.migrations.contains(MIGRATION_CAPTURES) {
                if var a = p.fournisseurs["anthropic"], !a.captures {
                    a.captures = true                       // décision de l'utilisateur : une fois pour toutes
                    p.fournisseurs["anthropic"] = a
                    p.capturesMigrees = true
                }
                p.migrations.append(MIGRATION_CAPTURES)
                p.enregistrer()
            }
            return p
        }
        if claudeDejaChoisi {
            p.mode = .cloudAutorise
            p.fournisseurs = ["anthropic": ReglageFournisseur(classes: [.d1, .d2], captures: false)]
            p.origine = "étape « Claude » de l'installation validée par l'utilisateur"
        }
        p.migrations = [MIGRATION_CAPTURES]        // fichier neuf : rien à migrer
        p.enregistrer()
        return p
    }

    public func enregistrer() {
        guard let f = fichier else { return }
        var four: [String: Any] = [:]
        for (k, v) in fournisseurs { four[k] = ["classes": v.classes.map(\.rawValue), "captures": v.captures] }
        let d: [String: Any] = ["mode": mode.rawValue, "fournisseurs": four, "origine": origine,
                                "modifie": Int(Date().timeIntervalSince1970), "migrations": migrations]
        guard let data = try? JSONSerialization.data(withJSONObject: d, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? ecrireFichierPrive(data, f)
    }

    // MARK: réglages (par l'utilisateur uniquement)

    public func choisirMode(_ m: ModeConfidentialite, origine: String = "utilisateur") {
        mode = m; self.origine = origine
        ponctuels.removeAll()
        if m == .cloudAutorise && fournisseurs.isEmpty { fournisseurs = ["anthropic": ReglageFournisseur()] }
        enregistrer()
    }

    public func autoriserCaptures(_ fournisseur: String = "anthropic", _ oui: Bool = true) {
        var f = fournisseurs[fournisseur] ?? ReglageFournisseur()
        f.captures = oui
        fournisseurs[fournisseur] = f
        origine = "utilisateur"
        enregistrer()
    }

    /// Accord donné pour UNE tâche (cloud ponctuel, ou capture). Jamais persistant.
    public func accorderPonctuel(_ fournisseur: String, tache: String, _ classes: Set<ClasseDonnees>) {
        ponctuels[fournisseur + "\u{0}" + tache, default: []].formUnion(classes)
    }

    public func oublierTache(_ tache: String) {
        ponctuels = ponctuels.filter { !$0.key.hasSuffix("\u{0}" + tache) }
    }

    // MARK: décision

    public func decider(_ d: DemandeTransfert, droits: Droits? = nil) -> Decision {
        if !d.estDistant { return Decision(verdict: .allow, raison: "traitement local") }
        if d.classes.contains(.secret) { return Decision(verdict: .deny, raison: "les secrets ne sortent jamais du Mac") }
        if let dr = droits, !dr.couvre(d) {
            return Decision(verdict: .deny, raison: "une délégation ne peut pas élargir les droits de la tâche parente")
        }
        if mode == .localStrict { return Decision(verdict: .deny, raison: "mode Local strict : aucun envoi vers un service distant") }
        let nom = nomFournisseur(d.fournisseur)
        let accorde = d.tache.flatMap { ponctuels[d.fournisseur + "\u{0}" + $0] } ?? []
        if d.classes.isSubset(of: accorde) { return Decision(verdict: .allow, raison: "accord donné pour cette tâche (\(nom))") }
        if mode == .cloudPonctuel {
            return Decision(verdict: .requireConfirmation, raison: "mode au cas par cas : accord requis pour envoyer à \(nom)")
        }
        guard let reglage = fournisseurs[d.fournisseur] else {
            return Decision(verdict: .deny, raison: "\(nom) n'est pas activé dans les réglages de confidentialité")
        }
        var permis = Set(reglage.classes).union([.d0])
        if reglage.captures { permis.insert(.d3) }
        let manque = d.classes.subtracting(permis).subtracting(accorde)
        if manque.isEmpty { return Decision(verdict: .allow, raison: "\(nom) autorisé pour ces données") }
        if manque == [.d3] {
            return Decision(verdict: .requireConfirmation, raison: "données sensibles (D3) : accord distinct requis pour \(nom)")
        }
        return Decision(verdict: .deny, raison: "\(nom) n'est pas autorisé pour \(manque.map(\.rawValue).sorted().joined(separator: ", "))")
    }

    public func resume() -> String {
        guard mode == .cloudAutorise, !fournisseurs.isEmpty else { return mode.nom }
        let f = fournisseurs.keys.sorted().map { nomFournisseur($0) + (fournisseurs[$0]!.captures ? " + captures" : "") }
        return mode.nom + " (" + f.joined(separator: ", ") + ")"
    }

    public func etat() -> [String: Any] {
        var four: [String: Any] = [:]
        for (k, v) in fournisseurs { four[k] = ["classes": v.classes.map(\.rawValue), "captures": v.captures] }
        return ["mode": mode.rawValue, "nom": mode.nom, "fournisseurs": four, "origine": origine]
    }
}

// MARK: - caviardage

private let MOTIFS_CAVIARDAGE: [(Motif, String)] = [
    (Motif(#"\bsk-(?:ant-)?[A-Za-z0-9_\-]{12,}"#), "[clé]"),
    (Motif(#"\b(?:ghp|gho|ghs|ghu|github_pat)_[A-Za-z0-9_]{16,}"#), "[jeton]"),
    (Motif(#"\bxox[abprs]-[A-Za-z0-9\-]{10,}"#), "[jeton]"),
    (Motif(#"\bAKIA[0-9A-Z]{16}\b"#), "[clé]"),
    (Motif(#"(?i)\b(bearer|token|jeton|password|mot de passe|passwd|secret|api[_-]?key|cle)\s*[:=]\s*\S+"#), "$1=[masqué]"),
    (Motif(#"(?i)\bauthorization:\s*\S+(?:\s+\S+)?"#), "authorization: [masqué]"),
    // à l'oral : « mon mot de passe est X », « le code c'est 4821 », « mon pin est 0000 »
    (Motif(#"(?i)\b(mot de passe|mdp|password|passcode|code pin|code secret|code de (?:validation|verification|vérification|confirmation|securite|sécurité|connexion|acces|accès)|code|pin)\s+(?:est|c'est|c’est|is|=|:)\s*(?:le\s+|la\s+)?[^\s,.;!?]+"#), "$1 [masqué]"),
    (Motif(#"eyJ[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{5,}"#), "[jeton]"),
    (Motif(#"\b(?:\d[ \-]?){13,19}\b"#), "[numéro]"),
    (Motif(#"\b[A-Z]{2}\d{2}(?:\s?[A-Z0-9]{4}){3,7}\b"#), "[iban]"),
    (Motif(#"[\w.+\-]+@[\w\-]+\.[\w.\-]+"#), "[email]"),
    (Motif(#"/Users/[^/\s'"]+"#), "~"),
    (Motif(#"/home/[^/\s'"]+"#), "~"),
    (Motif(#"\b[A-Fa-f0-9]{40,}\b"#), "[empreinte]"),
]

/// Retire secrets, numéros de carte ou de compte, e-mails et chemins personnels d'un texte.
public func caviarder(_ texte: String) -> String {
    MOTIFS_CAVIARDAGE.reduce(texte) { $1.0.remplacer($0, par: $1.1) }
}

/// Contenu (transcriptions, réponses) au journal seulement sur activation explicite et temporaire :
/// fichier `diagnostic` ou canal d'essai ouvert par l'utilisateur, tous deux périmés au bout de 48 h.
public func diagnosticActif(_ dossier: URL, maintenant: Date = Date(), duree: TimeInterval = 48 * 3600) -> Bool {
    ["diagnostic", "canal"].contains { nom in
        guard let a = try? FileManager.default.attributesOfItem(atPath: dossier.appendingPathComponent(nom).path),
              let m = a[.modificationDate] as? Date else { return false }
        return maintenant.timeIntervalSince(m) < duree
    }
}

/// Journal local caviardé (équivalent de `installer_journal` + `FormatCaviarde`) : fichier en 0600.
public final class Journal: @unchecked Sendable {
    let fichier: URL
    let verrou = NSLock()
    public init(_ fichier: URL) {
        self.fichier = fichier
        if !FileManager.default.fileExists(atPath: fichier.path) {
            try? FileManager.default.createDirectory(at: fichier.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            _ = FileManager.default.createFile(atPath: fichier.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
    }
    public func ecrire(_ ligne: String, niveau: String = "INFO") {
        let f = ISO8601DateFormatter()
        let texte = caviarder("\(f.string(from: Date())) \(niveau) \(ligne)") + "\n"
        verrou.lock(); defer { verrou.unlock() }
        guard let h = try? FileHandle(forWritingTo: fichier) else { return }
        defer { try? h.close() }
        _ = try? h.seekToEnd()
        try? h.write(contentsOf: Data(texte.utf8))
    }
}

/// Écrit un fichier de façon atomique, lisible par l'utilisateur seul (0600, dossier 0700).
func ecrireFichierPrive(_ data: Data, _ f: URL) throws {
    let fm = FileManager.default
    try fm.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let tmp = f.deletingPathExtension().appendingPathExtension("tmp")
    try data.write(to: tmp)
    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmp.path)
    guard rename(tmp.path, f.path) == 0 else { throw CocoaError(.fileWriteUnknown) }      // remplacement atomique
}
