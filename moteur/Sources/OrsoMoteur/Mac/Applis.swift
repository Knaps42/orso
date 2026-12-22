#if os(macOS)
import AppKit

// Applis du Mac : installées, ouvertes, ouvrir, quitter, Spotlight (port de applis_installees,
// applis_ouvertes, quitter_appli, chercher_spotlight, appli_par_nom_affiche, Machine.ouvrir,
// Machine.attendre_premier_plan). Aucune commande système libre : uniquement `open`, `mdfind` et
// `lsappinfo`, avec des arguments séparés (jamais de shell).

enum Applis {
    static let maison = FileManager.default.homeDirectoryForCurrentUser.path

    /// Lance un outil du système et renvoie sa sortie (vide en cas d'échec ou après `delai` secondes).
    @discardableResult
    static func lancer(_ outil: String, _ arguments: [String], delai: Double = 15) -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: outil)
        p.arguments = arguments
        let sortie = Pipe()
        p.standardOutput = sortie
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return (-1, "") }
        let minuterie = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + delai, execute: minuterie)
        let donnees = sortie.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        minuterie.cancel()
        return (p.terminationStatus, String(decoding: donnees, as: UTF8.self))
    }

    static func installees() -> [String] {
        let fm = FileManager.default
        var noms: Set<String> = ["Safari", "Finder"]
        for d in ["/Applications", "/System/Applications", "/System/Applications/Utilities", maison + "/Applications"] {
            guard let contenu = try? fm.contentsOfDirectory(atPath: d) else { continue }
            for x in contenu {
                if x.hasSuffix(".app") { noms.insert(String(x.dropLast(4))); continue }
                var dossier: ObjCBool = false
                if fm.fileExists(atPath: d + "/" + x, isDirectory: &dossier), dossier.boolValue,
                   let sous = try? fm.contentsOfDirectory(atPath: d + "/" + x) {
                    for y in sous where y.hasSuffix(".app") { noms.insert(String(y.dropLast(4))) }
                }
            }
        }
        return noms.sorted()
    }

    /// {identifiant: nom} des applis au premier plan possible, lu à chaque fois (jamais figé).
    static func ouvertes() -> [String: String] { analyserLsappinfo(lancer("/usr/bin/lsappinfo", ["list"], delai: 10).1) }

    /// Quitte proprement une appli (comme cmd+Q) : elle demande elle-même s'il y a quelque chose à enregistrer.
    /// Jamais le Finder ni Orso.
    static func quitter(_ bid: String) -> Bool {
        if bid == "com.apple.finder" || bid.hasPrefix("app.orso") { return false }
        var ok = false
        for r in NSRunningApplication.runningApplications(withBundleIdentifier: bid) { ok = r.terminate() || ok }
        return ok
    }

    /// Recherche Spotlight dans le dossier personnel, comme cmd+espace : jamais de navigation dans les dossiers.
    static func chercher(_ quoi: String, sorte: String = "nom") -> [String] {
        guard let req = requeteSpotlight(quoi, sorte: sorte) else { return [] }
        return trierSpotlight(lancer("/usr/bin/mdfind", ["-onlyin", maison, req]).1, maison: maison)
    }

    /// Chemin d'une appli d'après le nom affiché dans la langue du Mac (« Réglages Système »), ou nil.
    static func parNomAffiche(_ nom: String) -> String? {
        let n = Motif(#"["\\*]"#).remplacer(nom, par: "").trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return nil }
        let req = "kMDItemContentType == \"com.apple.application-bundle\" && kMDItemDisplayName == \"\(n)*\"cd"
        let chemins = lancer("/usr/bin/mdfind", [req], delai: 10).1.split(separator: "\n").map(String.init).filter { $0.hasSuffix(".app") }
        return chemins.sorted { a, b in
            let sa = a.hasPrefix("/Applications") || a.hasPrefix("/System/Applications")
            let sb = b.hasPrefix("/Applications") || b.hasPrefix("/System/Applications")
            return sa != sb ? sa : a.count < b.count
        }.first
    }

    /// `open` : sans activer l'appli si `arrierePlan` (-g). Lève si introuvable.
    static func ouvrir(_ arguments: [String], arrierePlan: Bool) throws {
        let (code, _) = lancer("/usr/bin/open", (arrierePlan ? ["-g"] : []) + arguments)
        if code != 0 { throw ErreurMac.refus("introuvable sur ce Mac") }
    }

    /// Les pids des applis dont le nom ressemble à `nom` et qui ont une fenêtre normale.
    static func pidsNommes(_ nom: String) -> Set<pid_t> {
        let cible = Motif("[^a-z0-9]").remplacer(simple(nom), par: "")
        func pareil(_ t: String) -> Bool {
            let s = Motif("[^a-z0-9]").remplacer(simple(t), par: "")
            return !cible.isEmpty && !s.isEmpty && (s.contains(cible) || (s.count >= 4 && cible.contains(s)))
        }
        let liste = (CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]]) ?? []
        var pids = Set<pid_t>()
        for w in liste where (w[kCGWindowLayer as String] as? Int) == 0 && pareil(w[kCGWindowOwnerName as String] as? String ?? "") {
            if let p = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value { pids.insert(p) }
        }
        return pids
    }

    /// Après « ouvrir » : attend que l'appli ait une fenêtre. Si `devant`, la fait passer au premier plan
    /// (macOS 14+ : une appli ouverte depuis l'arrière-plan n'y passe pas toujours seule). Renvoie son pid.
    static func attendre(_ nom: String, avant: pid_t?, devant: Bool, delai: Double = 8, verifier: () throws -> Void) rethrows -> pid_t? {
        let debut = Date()
        var pousse = 0.0, relance = false
        while Date().timeIntervalSince(debut) < delai {
            try verifier()
            let siens = pidsNommes(nom)
            let actif = appliActive()?.pid
            let ecoule = Date().timeIntervalSince(debut)
            if devant {
                // c'est elle, ou une autre appli vient de passer devant (nom affiché différent : « Calculette »)
                if let a = actif, siens.contains(a) || (avant != nil && a != avant && a != getpid() && ecoule > 0.3) {
                    Thread.sleep(forTimeInterval: 0.4)          // la fenêtre finit de s'afficher
                    return a
                }
                if !siens.isEmpty && ecoule > 0.6 + pousse {
                    pousse += 1.5
                    for p in siens { _ = AX.ecrire(AXUIElementCreateApplication(p), "AXFrontmost", kCFBooleanTrue) }
                }
            } else if let p = siens.first {
                Thread.sleep(forTimeInterval: 0.4)
                return p
            }
            if siens.isEmpty && ecoule > 3 && !relance {
                relance = true          // lancée sans fenêtre : « rouvrir » en demande une
                try? ouvrir(["-a", nom], arrierePlan: !devant)
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return pidsNommes(nom).first
    }
}
#endif
