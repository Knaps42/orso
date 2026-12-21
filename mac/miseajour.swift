// Mise à jour automatique d'Orso, sans personne devant le Mac et sans prendre l'écran.
// 1. Regarde les versions publiées sur GitHub (dépôt public Knaps42/orso).
// 2. Télécharge le .dmg de cette puce (Intel ou Apple silicon), le monte en lecture seule, copie Orso.app à côté.
// 3. N'installe que si la nouvelle app est signée par le même certificat qu'Orso (sinon : refusée, rien ne change).
//    Même signature = les autorisations de macOS (écran, accessibilité, micro) restent valables.
// 4. Attend qu'Orso soit au repos (jamais au milieu d'une tâche), remplace l'app et se relance.
// Canal « essai » (versions de test) si ~/.pilote-mac/canal_maj contient « essai » ; sinon versions stables seulement.
// L'état est écrit dans ~/.pilote-mac/maj.json pour le diagnostic.
import AppKit
import Foundation
import Security

final class MiseAJour {
    static let depot = "Knaps42/orso"
    private let dossier = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".pilote-mac")
    private var minuterie: Timer?
    private var enCours = false
    private var prete: URL?                         // nouvelle app vérifiée, en attente d'un moment calme
    private var etat: [String: Any] = [:]
    /// Orso est-il libre (pas de tâche en cours) ? Fourni par l'app.
    var auRepos: () -> Bool = { true }
    /// Avant de quitter pour se remplacer : arrêter proprement moteur, réseau, écoute.
    var avantDeQuitter: () -> Void = {}
    var annoncer: (String) -> Void = { _ in }

    var versionActuelle: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }
    private var puce: String {
        var info = utsname(); uname(&info)
        let machine = withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
        return machine == "arm64" ? "Apple-Silicon" : "Intel"
    }
    private var canalEssai: Bool {
        (try? String(contentsOf: dossier.appendingPathComponent("canal_maj"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) == "essai"
    }

    func demarrer() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { self.verifier() }
        minuterie = Timer.scheduledTimer(withTimeInterval: 30 * 60, repeats: true) { [weak self] _ in self?.verifier() }
        // une version prête attend qu'Orso ait fini ce qu'il fait
        Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            guard let s = self else { return }
            // demande de vérification immédiate (fichier déposé par le diagnostic ou le menu)
            let maintenant = s.dossier.appendingPathComponent("maj_maintenant")
            if FileManager.default.fileExists(atPath: maintenant.path) {
                try? FileManager.default.removeItem(at: maintenant)
                s.verifier()
            }
            guard let app = s.prete, s.auRepos() else { return }
            s.prete = nil
            s.installer(app)
        }
    }

    /// « 0.42 » < « 0.43 » < « 1.0.2 » : comparaison nombre par nombre.
    static func plusRecente(_ a: String, que b: String) -> Bool {
        let na = a.split(separator: ".").map { Int($0) ?? 0 }, nb = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(na.count, nb.count) {
            let x = i < na.count ? na[i] : 0, y = i < nb.count ? nb[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    func verifier() {
        guard !enCours, prete == nil else { return }
        enCours = true
        noter(["verifie_le": ISO8601DateFormatter().string(from: Date()), "version": versionActuelle,
               "canal": canalEssai ? "essai" : "stable"])
        var r = URLRequest(url: URL(string: "https://api.github.com/repos/\(MiseAJour.depot)/releases?per_page=15")!,
                           timeoutInterval: 30)
        r.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        URLSession.shared.dataTask(with: r) { [weak self] data, _, err in
            guard let s = self else { return }
            guard let d = data, let liste = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] else {
                return s.finir(erreur: "GitHub injoignable : \(err?.localizedDescription ?? "réponse illisible")")
            }
            let essai = s.canalEssai
            var meilleure: (version: String, url: URL, taille: Int)?
            for rel in liste where (rel["draft"] as? Bool) != true {
                if (rel["prerelease"] as? Bool) == true && !essai { continue }
                let tag = (rel["tag_name"] as? String) ?? ""
                let v = tag.replacingOccurrences(of: "essai-", with: "").replacingOccurrences(of: "v", with: "")
                guard MiseAJour.plusRecente(v, que: meilleure?.version ?? s.versionActuelle) else { continue }
                for a in (rel["assets"] as? [[String: Any]]) ?? [] {
                    if let nom = a["name"] as? String, nom.hasSuffix("-\(s.puce).dmg"),
                       let lien = a["browser_download_url"] as? String, let u = URL(string: lien) {
                        meilleure = (v, u, (a["size"] as? Int) ?? 0)
                    }
                }
            }
            guard let m = meilleure else { return s.finir(erreur: nil, message: "à jour") }
            s.noter(["trouvee": m.version])
            s.telecharger(m.url, version: m.version, taille: m.taille)
        }.resume()
    }

    private func telecharger(_ url: URL, version: String, taille: Int) {
        URLSession.shared.downloadTask(with: url) { [weak self] fichier, _, err in
            guard let s = self else { return }
            guard let f = fichier else { return s.finir(erreur: "téléchargement : \(err?.localizedDescription ?? "?")") }
            let attrs = try? FileManager.default.attributesOfItem(atPath: f.path)
            if taille > 0, (attrs?[.size] as? Int) != taille { return s.finir(erreur: "téléchargement incomplet") }
            let cache = s.dossier.appendingPathComponent("maj")
            try? FileManager.default.removeItem(at: cache)
            try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
            let dmg = cache.appendingPathComponent("Orso.dmg")
            do { try FileManager.default.moveItem(at: f, to: dmg) } catch { return s.finir(erreur: "copie : \(error)") }
            s.preparer(dmg, version: version)
        }.resume()
    }

    /// Monte le .dmg en lecture seule, copie l'app à côté d'Applications, vérifie la signature, démonte.
    private func preparer(_ dmg: URL, version: String) {
        let point = dossier.appendingPathComponent("maj/volume")
        try? FileManager.default.createDirectory(at: point, withIntermediateDirectories: true)
        guard lancer("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", point.path, dmg.path]) == 0
        else { return finir(erreur: "impossible d'ouvrir le .dmg") }
        defer { _ = lancer("/usr/bin/hdiutil", ["detach", point.path, "-force"]) }
        let source = point.appendingPathComponent("Orso.app")
        let cible = URL(fileURLWithPath: "/Applications/.Orso-maj.app")
        try? FileManager.default.removeItem(at: cible)
        guard lancer("/usr/bin/ditto", [source.path, cible.path]) == 0 else { return finir(erreur: "copie de l'app impossible") }
        guard memeSignature(cible) else {
            try? FileManager.default.removeItem(at: cible)
            return finir(erreur: "version \(version) refusée : signature différente de celle d'Orso")
        }
        try? FileManager.default.removeItem(at: dmg)
        noter(["prete": version])
        DispatchQueue.main.async {
            self.enCours = false
            self.prete = cible
            self.annoncer("Nouvelle version \(version) prête, je l'installe dès que j'ai fini.")
        }
    }

    /// La nouvelle app doit satisfaire l'exigence de signature d'Orso lui-même (même certificat, même identifiant).
    private func memeSignature(_ app: URL) -> Bool {
        var moi: SecCode?, moiStatique: SecStaticCode?, exigence: SecRequirement?, nouvelle: SecStaticCode?
        guard SecCodeCopySelf([], &moi) == errSecSuccess, let m = moi,
              SecCodeCopyStaticCode(m, [], &moiStatique) == errSecSuccess, let ms = moiStatique,
              SecCodeCopyDesignatedRequirement(ms, [], &exigence) == errSecSuccess, let e = exigence,
              SecStaticCodeCreateWithPath(app as CFURL, [], &nouvelle) == errSecSuccess, let n = nouvelle
        else { return false }
        let drapeaux = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        return SecStaticCodeCheckValidity(n, drapeaux, e) == errSecSuccess
    }

    /// Un petit script attend qu'Orso soit fermé, met la nouvelle app à la place et la rouvre.
    private func installer(_ nouvelle: URL) {
        let actuelle = Bundle.main.bundleURL.path
        let ancienne = dossier.appendingPathComponent("maj/Orso-precedent.app").path
        let script = """
        while kill -0 \(getpid()) 2>/dev/null; do sleep 0.3; done
        rm -rf "\(ancienne)"
        mv "\(actuelle)" "\(ancienne)" && mv "\(nouvelle.path)" "\(actuelle)" || mv "\(ancienne)" "\(actuelle)"
        open "\(actuelle)"
        sleep 20; rm -rf "\(ancienne)"
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script]
        do { try p.run() } catch { return finir(erreur: "installation : \(error)") }
        noter(["installee_le": ISO8601DateFormatter().string(from: Date())])
        annoncer("Je me mets à jour, je reviens dans quelques secondes.")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            self.avantDeQuitter()
            NSApp.terminate(nil)
        }
    }

    @discardableResult
    private func lancer(_ outil: String, _ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: outil)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }

    private func finir(erreur: String?, message: String? = nil) {
        var d: [String: Any] = ["erreur": erreur ?? NSNull()]
        if let m = message { d["resultat"] = m }
        noter(d)
        DispatchQueue.main.async { self.enCours = false }
    }

    private func noter(_ d: [String: Any]) {
        DispatchQueue.main.async {
            for (k, v) in d { self.etat[k] = v }
            if let data = try? JSONSerialization.data(withJSONObject: self.etat, options: [.prettyPrinted]) {
                try? data.write(to: self.dossier.appendingPathComponent("maj.json"), options: .atomic)
            }
        }
    }
}
