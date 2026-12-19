// Orso : l'app de barre des menus. Elle lance le moteur (Python embarqué) et le réseau privé (Tailscale intégré),
// les relance s'ils s'arrêtent, et s'ouvre à chaque ouverture de session. Tout le reste vit dans le moteur.
import AppKit
import ServiceManagement

final class Orso: NSObject, NSApplicationDelegate {
    var item: NSStatusItem!
    var moteur: Process?
    var reseau: Process?
    var quitte = false
    var chutes: [Date] = []
    var chutesReseau: [Date] = []
    let res = Bundle.main.resourceURL!
    let support = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".pilote-mac")
    var etatReseau: URL { support.appendingPathComponent("reseau/etat.json") }

    func applicationDidFinishLaunching(_ note: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let chemin = Bundle.main.bundlePath
        if !chemin.hasPrefix("/Applications/") && !chemin.hasPrefix(NSHomeDirectory() + "/Applications/") {
            // ouvert depuis le .dmg ou Téléchargements : macOS isolerait l'app et oublierait ses autorisations
            alerte("Glisse d'abord Orso dans le dossier Applications, puis ouvre-le depuis là.")
            NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications"))
            NSApp.terminate(nil)
            return
        }
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let b = item.button {
            b.image = NSImage(systemSymbolName: "waveform.circle.fill", accessibilityDescription: "Orso")
            b.image?.isTemplate = true
            b.toolTip = "Orso"
        }
        construireMenu()
        try? FileManager.default.createDirectory(at: support.appendingPathComponent("reseau"),
                                                 withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        if #available(macOS 13.0, *), SMAppService.mainApp.status != .enabled {
            try? SMAppService.mainApp.register()        // s'ouvre à chaque ouverture de session
        }
        // un moteur resté d'une session précédente (app forcée à quitter) garderait le port : on l'arrête
        let reste = Process()
        reste.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        reste.arguments = ["-f", res.appendingPathComponent("python/bin/python3").path + " .*pilote_mac.py --discret"]
        try? reste.run()
        reste.waitUntilExit()
        lancerReseau()
        lancerMoteur()
        if !UserDefaults.standard.bool(forKey: "dejaOuvert") {   // premier lancement : l'assistant de réglage
            UserDefaults.standard.set(true, forKey: "dejaOuvert")
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self.ouvrirAssistant() }
        }
    }

    func construireMenu() {
        let m = NSMenu()
        let titre = NSMenuItem(title: "Orso est là", action: nil, keyEquivalent: "")
        titre.isEnabled = false
        m.addItem(titre)
        m.addItem(.separator())
        m.addItem(NSMenuItem(title: "Réglages et lien iPhone…", action: #selector(ouvrirAssistant), keyEquivalent: ","))
        m.addItem(NSMenuItem(title: "Redémarrer Orso", action: #selector(redemarrer), keyEquivalent: "r"))
        m.addItem(.separator())
        m.addItem(NSMenuItem(title: "Quitter Orso", action: #selector(quitter), keyEquivalent: "q"))
        for i in m.items { i.target = self }
        item.menu = m
    }

    func environnement() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["ORSO_APP"] = "1"
        env["ORSO_RESEAU_ETAT"] = etatReseau.path
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        env["PATH"] = "\(NSHomeDirectory())/.local/bin:/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        return env
    }

    func journal(_ nom: String) -> FileHandle? {
        let url = support.appendingPathComponent(nom)
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        let h = try? FileHandle(forWritingTo: url)
        h?.seekToEndOfFile()
        return h
    }

    func lancerMoteur() {
        guard !quitte, moteur?.isRunning != true else { return }
        let app = res.appendingPathComponent("app")
        let p = Process()
        p.executableURL = res.appendingPathComponent("python/bin/python3")
        p.arguments = [app.appendingPathComponent("pilote_mac.py").path, "--discret"]
        p.currentDirectoryURL = app
        p.environment = environnement()
        if let j = journal("orso.log") {
            p.standardOutput = j
            p.standardError = j
        }
        p.terminationHandler = { [weak self] q in
            DispatchQueue.main.async { self?.moteurArrete(q.terminationStatus) }
        }
        do { try p.run(); moteur = p } catch { alerte("Orso ne démarre pas : \(error.localizedDescription)") }
    }

    func moteurArrete(_ code: Int32) {
        if quitte { return }
        if code == 76 { relancerApp(); return }        // autorisation d'écran reçue : macOS exige de relancer l'app
        let actif = support.appendingPathComponent("actif")
        if code == 0 && !FileManager.default.fileExists(atPath: actif.path) {   // « Orso, éteins-toi »
            quitter()
            return
        }
        chutes = chutes.filter { $0.timeIntervalSinceNow > -600 } + [Date()]
        if chutes.count > 4 {
            alerte("Orso s'est arrêté plusieurs fois de suite. Le détail est dans ~/.pilote-mac/orso.log.")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.lancerMoteur() }
    }

    func lancerReseau() {
        guard !quitte, reseau?.isRunning != true else { return }
        chutesReseau = chutesReseau.filter { $0.timeIntervalSinceNow > -600 } + [Date()]
        if chutesReseau.count > 6 { return }       // l'assistant affichera « réseau privé indisponible »
        let p = Process()
        p.executableURL = res.appendingPathComponent("orso-reseau")
        p.arguments = ["--dossier", support.appendingPathComponent("reseau/tailscale").path,
                       "--etat", etatReseau.path, "--port", "8765", "--nom", "orso"]
        if let j = journal("reseau.log") {
            p.standardOutput = j
            p.standardError = j
        }
        p.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                guard let s = self, !s.quitte else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { s.lancerReseau() }
            }
        }
        do { try p.run(); reseau = p } catch {
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) { self.lancerReseau() }
        }
    }

    // Un second lancement du moteur trouve le premier, et ouvre l'assistant dans le navigateur (avec sa clé).
    @objc func ouvrirAssistant() {
        let app = res.appendingPathComponent("app")
        let p = Process()
        p.executableURL = res.appendingPathComponent("python/bin/python3")
        p.arguments = [app.appendingPathComponent("pilote_mac.py").path, "--ouvrir-assistant"]
        p.currentDirectoryURL = app
        p.environment = environnement()
        try? p.run()
    }

    @objc func redemarrer() {
        chutes = []
        chutesReseau = []
        if moteur?.isRunning == true {
            moteur?.terminate()      // le gardien ci-dessus le relance aussitôt
        } else {
            lancerMoteur()
        }
        if reseau?.isRunning != true { lancerReseau() }
    }

    func relancerApp() {
        quitte = true
        moteur?.terminate()
        reseau?.terminate()
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.createsNewApplicationInstance = true
        let ici = Bundle.main.bundleURL
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            NSWorkspace.shared.openApplication(at: ici, configuration: cfg) { _, _ in
                DispatchQueue.main.async { NSApp.terminate(nil) }
            }
        }
    }

    @objc func quitter() {
        quitte = true
        moteur?.terminate()
        reseau?.terminate()
        NSApp.terminate(nil)
    }

    func applicationWillTerminate(_ note: Notification) {
        quitte = true
        moteur?.terminate()
        reseau?.terminate()
    }

    func alerte(_ texte: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "Orso"
        a.informativeText = texte
        a.runModal()
    }
}

let app = NSApplication.shared
let delegue = Orso()
app.delegate = delegue
app.run()
