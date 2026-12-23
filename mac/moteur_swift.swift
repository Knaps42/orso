// Branchement du moteur d'Orso, en Swift, dans l'app (le seul moteur : plus de Python depuis la bascule).
// S'il ne démarre pas : message dans la bulle, détail dans ~/.pilote-mac/orso.log, nouvel essai, jamais de boucle.
import AppKit

/// Ce que le moteur annonce s'affiche dans la bulle de l'app (mêmes messages que l'ancien moteur envoyait
/// par UDP) ; la voix d'Orso passe par la synthèse vocale du Mac.
final class VoyantBulle: Voyant, @unchecked Sendable {
    let bulle: Bulle
    let voix = VoixMac()

    init(bulle: Bulle) { self.bulle = bulle }

    func annoncer(_ a: Annonce) {
        let m: [String: Any]
        switch a {
        case .toi(let t): m = ["etat": "reflechit", "texte": t, "sorte": "toi"]
        case .pense(let t): m = ["etat": "reflechit", "texte": t, "sorte": "pense"]
        case .action(let t): m = ["etat": "agit", "texte": t]
        case .reponse(let t): m = ["bulle": t, "qui": "claude"]
        case .systeme(let t): m = ["bulle": t, "qui": "systeme"]
        case .accord(_, let t): m = ["etat": "accord", "texte": t]
        case .etat(let e): m = ["etat": e]
        }
        DispatchQueue.main.async { self.bulle.recevoir(m) }
    }

    func dire(_ texte: String) { voix.dire(texte) }

    /// Ce que la bulle montre (elle est exclue des captures : le cerveau l'apprend par là).
    var bulleAffichee: BulleAffichee? { bulle.resume }
    func cacherBulle() { DispatchQueue.main.async { self.bulle.cacher() } }
}

extension Orso {
    /// Le jeton partagé avec l'iPhone et Siri : celui de l'installation existante, ou un nouveau.
    func jetonMoteur() -> String {
        if let j = EtatOrso.jeton(), j.count >= 32 { return j }
        var octets = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, octets.count, &octets)
        let j = Data(octets).base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let f = support.appendingPathComponent("jeton")
        FileManager.default.createFile(atPath: f.path, contents: Data(j.utf8), attributes: [.posixPermissions: 0o600])
        return j
    }

    func lancerMoteurSwift() {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let m = MoteurOrso(dossier: support, modeles: res.appendingPathComponent("modeles"),
                           ressources: res.appendingPathComponent("web"), bulle: VoyantBulle(bulle: bulle),
                           jeton: jetonMoteur(), version: version)
        moteurSwift = m
        if observateurRelance == nil {          // une seule fois, même après un nouvel essai
            observateurRelance = NotificationCenter.default.addObserver(forName: Notification.Name("OrsoRelancer"), object: nil,
                                                                        queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.relancerApp() }
            }
        }
        Task {
            do {
                try await m.demarrer()
                await MainActor.run { self.essaisMoteur = 0; self.rafraichirCerveaux() }
            } catch {
                if let j = self.journal("orso.log") {
                    j.write(Data("\(Date()) moteur : démarrage impossible : \(error)\n".utf8))
                    try? j.close()
                }
                await m.arreter()
                await MainActor.run { self.moteurEnPanne(error) }
            }
        }
    }

    /// Repli : on le dit clairement (bulle + orso.log), on réessaie trois fois (port 8765 encore pris par une
    /// version qui se ferme, modèle en cours d'installation…), puis on laisse « Redémarrer Orso » à l'utilisateur.
    func moteurEnPanne(_ error: Error) {
        moteurSwift = nil
        essaisMoteur += 1
        let encore = essaisMoteur <= 3 && !quitte
        let suite = encore ? "Je réessaie dans 20 s." : "Menu Orso > « Redémarrer Orso » pour réessayer."
        bulle.recevoir(["bulle": "Orso ne démarre pas (\(error.localizedDescription)). Détail dans ~/.pilote-mac/orso.log. \(suite)",
                        "qui": "systeme"])
        guard encore else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            guard let s = self, !s.quitte, s.moteurSwift == nil else { return }
            s.lancerMoteurSwift()
        }
    }

    /// Arrêt propre, borné à 3 s (mise à jour, sortie, relance).
    func arreterMoteurSwift() {
        guard let m = moteurSwift else { return }
        moteurSwift = nil
        let fini = DispatchSemaphore(value: 0)
        Task.detached { await m.arreter(); fini.signal() }
        _ = fini.wait(timeout: .now() + 3)
    }
}
