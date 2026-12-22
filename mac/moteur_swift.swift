// Branchement du moteur Swift (tout dans l'app, sans Python) pendant la migration.
// Tant que le fichier ~/.pilote-mac/moteur_swift n'existe pas, l'app garde l'ancien moteur Python.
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
}

extension Orso {
    /// Activé fichier par fichier, pour l'essayer sur le Mac sans rien casser : supprimer le fichier
    /// et redémarrer Orso rend l'ancien moteur.
    var avecMoteurSwift: Bool { FileManager.default.fileExists(atPath: support.appendingPathComponent("moteur_swift").path) }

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
        NotificationCenter.default.addObserver(forName: Notification.Name("OrsoRelancer"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.relancerApp() }
        }
        Task {
            do { try await m.demarrer() } catch {
                if let j = self.journal("orso.log") {
                    j.write(Data("\(Date()) moteur Swift : démarrage impossible : \(error)\n".utf8))
                    try? j.close()
                }
                await MainActor.run {
                    self.bulle.recevoir(["bulle": "Le nouveau moteur ne démarre pas : \(error). Je reviens à l'ancien.", "qui": "systeme"])
                    try? FileManager.default.removeItem(at: self.support.appendingPathComponent("moteur_swift"))
                    self.relancerApp()
                }
            }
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
