import Foundation

// Assistant d'installation (port de app/assistant.py, version « dans l'app ») : état de chaque étape lu par
// la fenêtre d'installation (mac/bienvenue.swift, GET /mac/etat) et liste fixe d'actions (POST /mac/action).
// Clés attendues par la fenêtre : ecran, relancer, claude_installe, claude_connecte, claude_avance, voix,
// voix_avance, connexion, tailscale, souci, lien_iphone, telephones (gardées telles quelles).
// Claude Code : installé par le programme officiel d'Anthropic, connexion par sa propre page (`claude auth
// login`) ; Orso ne lit jamais de jeton et ne tape jamais de mot de passe.

/// Ce qui dépend de macOS (autorisations, ouvrir une adresse, relancer l'app). Faux en test.
public protocol SondesAssistant: AnyObject, Sendable {
    /// (enregistrement de l'écran, accessibilité), lus à l'instant.
    func permissions() -> (ecran: Bool, acces: Bool)
    func demanderEcran()
    func demanderAccessibilite()
    func ouvrir(_ adresse: String)
    /// Relance l'app entière (macOS n'applique l'autorisation d'écran qu'à ce prix).
    func relancer()
}

public final class AssistantInstallationOrso: AssistantInstallation, @unchecked Sendable {
    static let REGLAGES = "x-apple.systempreferences:com.apple.preference.security?Privacy_"
    let dossier: URL
    let jeton: String
    let port: Int
    let modelesLivres: URL
    let sondes: SondesAssistant
    let lanceur: Lanceur
    let telechargeur: Telechargeur
    let environnement: [String: String]
    let demarreAvecEcran: Bool
    private let v = NSLock()
    private var claudeAvance: String?
    private var voixAvance: String?
    private var connecte: (quand: Date, oui: Bool)?

    public init(dossier: URL, jeton: String, port: Int = 8765, modelesLivres: URL, sondes: SondesAssistant,
                lanceur: Lanceur = LanceurSysteme(), telechargeur: Telechargeur = TelechargeurURLSession(),
                environnement: [String: String] = ProcessInfo.processInfo.environment) {
        self.dossier = dossier; self.jeton = jeton; self.port = port; self.modelesLivres = modelesLivres; self.sondes = sondes
        self.lanceur = lanceur; self.telechargeur = telechargeur; self.environnement = environnement
        demarreAvecEcran = sondes.permissions().ecran
    }

    var modelesTelecharges: URL { dossier.appendingPathComponent("modeles", isDirectory: true) }

    func trouverClaude() -> String? { trouverExecutable("claude", environnement: environnement) }

    /// Environnement sans aucune clé (comme pour les agents).
    var environnementPropre: [String: String] {
        environnement.filter { k, _ in !["ANTHROPIC_", "CLAUDE_CODE", "CLAUDECODE", "OPENAI_", "GEMINI_"].contains { k.hasPrefix($0) } }
    }

    /// `claude auth status` : seulement « connecté ou non », jamais le compte lui-même. Vrai gardé, faux revérifié toutes les 10 s.
    func claudeConnecte(_ exe: String) async -> Bool {
        if let c = v.withLock({ connecte }), c.oui || Date().timeIntervalSince(c.quand) < 10 { return c.oui }
        let r = await lanceur.executer(CommandeLancee(executable: exe, arguments: ["auth", "status"], environnement: environnementPropre,
                                                      dossier: nil), delai: 30)
        let j = (try? JSONSerialization.jsonObject(with: Data(r.sortie.utf8))) as? [String: Any]
        let oui = (j?["loggedIn"] as? Bool) ?? false
        v.withLock { connecte = (Date(), oui) }
        return oui
    }

    /// État du réseau privé intégré (écrit par ReseauPrive) : {etat, lien, nom, https, reglage, souci}.
    func reseau() -> [String: Any] {
        guard let d = try? Data(contentsOf: dossier.appendingPathComponent("reseau/etat.json")),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [:] }
        return j
    }

    public static func adresse(_ r: [String: Any]) -> String? {
        guard (r["https"] as? Bool) == true, let nom = r["nom"] as? String, !nom.isEmpty else { return nil }
        return "https://\(nom)"
    }

    public func etat(telephones: Int) async -> ValeurJSON {
        let (ecran, acces) = sondes.permissions()
        let r = reseau()
        let connexion = (r["etat"] as? String) == "NeedsLogin" ? r["lien"] as? String : nil
        let base = AssistantInstallationOrso.adresse(r)
        let souci = connexion != nil ? "Connecte Orso à ton compte Tailscale."
            : ((r["souci"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (base == nil ? "Démarrage du réseau privé…" : ""))
        let exe = trouverClaude()
        let ok = exe != nil ? await claudeConnecte(exe!) : false
        let voix = Oreille.installes(modelesLivres) || Oreille.installes(modelesTelecharges)
        let (ca, va) = v.withLock { (claudeAvance, voixAvance) }
        func t(_ s: String?) -> ValeurJSON { s.map { .texte($0) } ?? .nul }
        var e: [String: ValeurJSON] = [
            "ecran": .booleen(ecran), "accessibilite": .booleen(acces), "relancer": .booleen(ecran && !demarreAvecEcran),
            "tailscale_installe": true, "tailscale": .booleen(base != nil), "https": t(r["reglage"] as? String),
            "souci": .texte(souci), "claude_installe": .booleen(exe != nil), "claude_connecte": .booleen(ok), "ia": true,
            "voix": .booleen(voix), "voix_avance": t(va), "demarrage": false, "lanceur": false, "app": true,
            "connexion": t(connexion), "claude_avance": t(ca), "telephones": .nombre(Double(telephones))]
        if let b = base { e["lien_iphone"] = .texte("\(b)/#\(jeton)") }      // l'app Orso dessine le code QR elle-même
        return .objet(e)
    }

    /// Liste fixe d'actions ; toute autre est refusée.
    public func action(_ quoi: String) async throws {
        switch quoi {
        case "ecran":
            sondes.demanderEcran()
            sondes.ouvrir(AssistantInstallationOrso.REGLAGES + "ScreenCapture")
        case "accessibilite":
            sondes.demanderAccessibilite()
            sondes.ouvrir(AssistantInstallationOrso.REGLAGES + "Accessibility")
        case "tailscale":
            if let lien = reseau()["lien"] as? String, (reseau()["etat"] as? String) == "NeedsLogin" { sondes.ouvrir(lien) }   // page officielle de Tailscale
        case "https":
            if let l = reseau()["reglage"] as? String, !l.isEmpty { sondes.ouvrir(l) }
        case "claude":
            if let exe = trouverClaude() {
                // page de connexion officielle d'Anthropic dans le navigateur : l'utilisateur se connecte lui-même
                v.withLock { connecte = nil }
                Task { _ = await lanceur.executer(CommandeLancee(executable: exe, arguments: ["auth", "login"], environnement: environnementPropre,
                                                                 dossier: nil), delai: 900) }
            } else if v.withLock({ claudeAvance == nil }) {
                v.withLock { claudeAvance = "Installation de Claude Code…" }
                Task { await installerClaude() }
            }
        case "voix":
            let deja = v.withLock { () -> Bool in
                if let a = voixAvance, !a.hasPrefix("Échec") { return true }
                voixAvance = "Téléchargement…"
                return false
            }
            if !deja { Task { await telechargerVoix() } }
        case "relancer":
            sondes.relancer()
        default:
            throw ErreurOutil("action inconnue")
        }
    }

    /// Programme officiel d'Anthropic, sans modification : chacun se connecte avec son propre compte.
    func installerClaude() async {
        let r = await lanceur.executer(CommandeLancee(executable: "/bin/bash", arguments: ["-c", "curl -fsSL https://claude.ai/install.sh | bash"],
                                                      environnement: environnementPropre, dossier: nil), delai: 600)
        if r.code == 0, trouverClaude() != nil {
            v.withLock { claudeAvance = nil }
            try? await action("claude")          // enchaîne sur la connexion
        } else {
            v.withLock { claudeAvance = "Échec : " + String(r.sortie.suffix(150)) }
        }
    }

    func telechargerVoix() async {
        do {
            try await ModelesVoix.installer(dans: modelesTelecharges, telechargeur: telechargeur) { [weak self] t in
                self?.v.withLock { self?.voixAvance = t }
            }
            v.withLock { voixAvance = nil }
        } catch {
            v.withLock { voixAvance = "Échec : " + String(String(describing: error).prefix(150)) }
        }
    }

    var avances: (claude: String?, voix: String?) { v.withLock { (claudeAvance, voixAvance) } }
}
