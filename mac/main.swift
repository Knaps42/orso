// Orso : l'app de barre des menus. Elle lance le moteur (Python embarqué) et le réseau privé (Tailscale intégré),
// les relance s'ils s'arrêtent, et s'ouvre à chaque ouverture de session. Tout le reste vit dans le moteur.
import AppKit
import AVFoundation
import Speech
import IOKit.pwr_mgt
import Security
import ServiceManagement

final class Orso: NSObject, NSApplicationDelegate {
    var item: NSStatusItem!
    var moteur: Process?
    var reseau: Process?
    var moteurSwift: MoteurOrso?
    // tuyaux gardés ouverts vers les processus enfants : si l'app disparaît (même tuée), ils se ferment et les
    // enfants s'arrêtent d'eux-mêmes. Plus d'orphelins qui bloquent la mise à jour.
    var tuyauMoteur: Pipe?
    var tuyauReseau: Pipe?
    var quitte = false
    var chutes: [Date] = []
    var chutesReseau: [Date] = []
    let bienvenue = FenetreBienvenue()
    let ecoute = Ecoute()
    let bulle = Bulle()
    let maj = MiseAJour()
    var minuterieEcoute: Timer?
    var moniteurs: [Any] = []
    var assertionEcran: IOPMAssertionID = 0
    var assertionActivite: IOPMAssertionID = 0
    var minuterieEveil: Timer?
    var eveilActif: Bool {
        // par défaut : écran jamais éteint, donc jamais verrouillé tout seul (macOS bloque tout clic sur un Mac
        // verrouillé, Orso compris). Se désactive dans le menu d'Orso.
        get { UserDefaults.standard.object(forKey: "eveil") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "eveil") }
    }
    var dernierOption = Date.distantPast
    var dernierEchap = Date.distantPast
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
            // l'ourson d'Orso (modèle noir : macOS le colore selon la barre des menus, clair ou sombre)
            if let p = Bundle.main.url(forResource: "barre", withExtension: "png"), let img = NSImage(contentsOf: p) {
                img.size = NSSize(width: 18, height: 18)
                b.image = img
            } else {
                b.image = NSImage(systemSymbolName: "waveform.circle.fill", accessibilityDescription: "Orso")
            }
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
        let reseauReste = Process()        // idem pour le réseau privé d'une session précédente
        reseauReste.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        reseauReste.arguments = ["-x", "orso-reseau"]
        try? reseauReste.run()
        reseauReste.waitUntilExit()
        nettoyerAncienPilote()
        oublierAnciennesAutorisations()
        if avecMoteurSwift {
            lancerMoteurSwift()        // tout dans l'app : voix, pilotage, serveur, réseau privé
        } else {
            lancerReseau()
            lancerMoteur()
        }
        bienvenue.etat.relancerApp = { [weak self] in self?.relancerApp() }
        installerRaccourcis()
        // les pop-ups de macOS s'affichent d'elles-mêmes au premier lancement : il n'y a qu'à cliquer « OK »
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { _ in
                DispatchQueue.main.async { if !Ecoute.autorisee && Ecoute.dicteeLocaleApple { Ecoute.demanderAutorisation { _ in } } }
            }
        } else if SFSpeechRecognizer.authorizationStatus() == .notDetermined && Ecoute.dicteeLocaleApple {
            Ecoute.demanderAutorisation { _ in }
        }
        // la bulle d'Orso à l'écran (déplaçable), animée par la voix captée
        bulle.niveauMicro = { [weak self] in
            guard let s = self else { return 0 }
            return CGFloat(s.moteurSwift.map { $0.niveauMicro } ?? s.ecoute.niveauInstant)
        }
        bulle.demarrer()
        // mise à jour automatique (versions signées par le même certificat seulement), jamais au milieu d'une tâche
        maj.auRepos = { [weak self] in self?.bulle.e.etat == "repos" }
        maj.annoncer = { [weak self] t in self?.bulle.recevoir(["bulle": t, "qui": "systeme"]) }
        maj.avantDeQuitter = { [weak self] in
            guard let s = self else { return }
            s.quitte = true
            s.ecoute.arreter()
            s.bulle.arreter()
            s.moteur?.terminate()
            s.reseau?.terminate()
            s.arreterMoteurSwift()
        }
        maj.demarrer()
        // la dictée démarre dès que le micro et la reconnaissance vocale sont autorisés, et se relance si elle tombe
        minuterieEcoute = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            guard let s = self, !s.quitte, !s.avecMoteurSwift else { return }     // le moteur Swift écoute lui-même
            if s.microCoupe {       // coupé par le menu ou à la voix : le micro est vraiment fermé (plus de point orange)
                if s.ecoute.enMarche { s.ecoute.arreter() }
                return
            }
            if !s.ecoute.enMarche && s.moteur?.isRunning == true { s.ecoute.demarrer() }
        }
        appliquerEveil()
        // tant qu'il manque une autorisation ou le compte Claude, la fenêtre de bienvenue s'ouvre au lancement
        bienvenue.etat.rafraichir()
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
            self.bienvenue.etat.rafraichir()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                if !self.bienvenue.etat.essentiel { self.bienvenue.montrer() }
            }
        }
    }

    func construireMenu() {
        let m = NSMenu()
        let titre = NSMenuItem(title: "Orso est là", action: nil, keyEquivalent: "")
        titre.isEnabled = false
        m.addItem(titre)
        m.addItem(.separator())
        m.addItem(NSMenuItem(title: "Parler à Orso   (⌘ droite deux fois)", action: #selector(parler), keyEquivalent: ""))
        m.addItem(NSMenuItem(title: "Réglages et iPhone…", action: #selector(ouvrirAssistant), keyEquivalent: ","))
        let eveil = NSMenuItem(title: "Garder le Mac réveillé (accès à distance)", action: #selector(basculerEveil(_:)), keyEquivalent: "")
        eveil.state = eveilActif ? .on : .off
        m.addItem(eveil)
        let micro = NSMenuItem(title: "Couper le micro", action: #selector(basculerMicro(_:)), keyEquivalent: "")
        micro.state = microCoupe ? .on : .off
        m.addItem(micro)
        m.addItem(NSMenuItem(title: "Confidentialité : " + Orso.modeConfidentialite(), action: #selector(expliquerConfidentialite), keyEquivalent: ""))
        m.addItem(NSMenuItem(title: "Rechercher une mise à jour (version \(maj.versionActuelle))", action: #selector(chercherMaj), keyEquivalent: ""))
        m.addItem(NSMenuItem(title: "Redémarrer Orso", action: #selector(redemarrer), keyEquivalent: "r"))
        m.addItem(.separator())
        m.addItem(NSMenuItem(title: "Quitter Orso", action: #selector(quitter), keyEquivalent: "q"))
        for i in m.items { i.target = self }
        item.menu = m
    }

    // macOS reconnaît une app non signée par Apple à son empreinte exacte : après une mise à jour, l'interrupteur
    // « Orso » des Réglages pointe encore vers l'ancienne version et ne sert plus à rien, même activé.
    // On efface ces entrées périmées pour que la pop-up revienne et vise la bonne version.
    // L'ancienne version en scripts (« Pilote Mac ») se relançait dans Terminal grâce à un agent de démarrage.
    // Orso l'arrête et l'efface une fois pour toutes : plus jamais de Terminal qui s'ouvre tout seul.
    func nettoyerAncienPilote() {
        let maison = FileManager.default.homeDirectoryForCurrentUser
        let uid = getuid()
        for label in ["com.pilote-mac.gardien", "local.pilote-mac"] {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            p.arguments = ["bootout", "gui/\(uid)/\(label)"]
            p.standardError = FileHandle.nullDevice
            try? p.run()
            p.waitUntilExit()
            try? FileManager.default.removeItem(at: maison.appendingPathComponent("Library/LaunchAgents/\(label).plist"))
        }
        let k = Process()      // un ancien moteur lancé depuis Terminal tournerait encore
        k.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        k.arguments = ["-f", ".pilote-mac/app/.venv/bin/python"]
        try? k.run()
        k.waitUntilExit()
        for vieux in ["Applications/Pilote Mac.command", ".pilote-mac/bin/pilote-fond.command", ".pilote-mac/app"] {
            try? FileManager.default.removeItem(at: maison.appendingPathComponent(vieux))
        }
    }

    func signeParCertificat() -> Bool {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let c = code else { return false }
        var statique: SecStaticCode?
        guard SecCodeCopyStaticCode(c, [], &statique) == errSecSuccess, let st = statique else { return false }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(st, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let d = info as? [String: Any] else { return false }
        return (d[kSecCodeInfoCertificates as String] as? [Any])?.isEmpty == false
    }

    func oublierAnciennesAutorisations() {
        // signé avec le certificat maison : même identité d'une version à l'autre, les autorisations restent valables
        let version = signeParCertificat() ? "certificat"
            : "adhoc-" + (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?")
        let avant = UserDefaults.standard.string(forKey: "versionAutorisations")
        guard avant != version else { return }
        if avant != nil || FileManager.default.fileExists(atPath: support.appendingPathComponent("jeton").path) {
            for service in ["Accessibility", "ScreenCapture", "Microphone"] {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
                p.arguments = ["reset", service, "app.orso.mac"]
                try? p.run()
                p.waitUntilExit()
            }
        }
        UserDefaults.standard.set(version, forKey: "versionAutorisations")
    }

    func environnement() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["ORSO_APP"] = "1"
        env["ORSO_VERSION_APP"] = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        env["ORSO_ECOUTE"] = "apple"       // c'est l'app qui écoute (annulation d'écho), voir ecoute.swift
        env["ORSO_VOYANT"] = "app:\(Bulle.port)"   // c'est l'app qui dessine la bulle, voir bulle.swift
        if let r = Bundle.main.resourceURL { env["ORSO_MODELES"] = r.appendingPathComponent("modeles").path }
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
        let tuyau = Pipe()
        p.standardInput = tuyau
        tuyauMoteur = tuyau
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
                       "--etat", etatReseau.path, "--port", "8765", "--nom", "orso", "--garde-stdin"]
        if let j = journal("reseau.log") {
            p.standardOutput = j
            p.standardError = j
        }
        let tuyau = Pipe()
        p.standardInput = tuyau
        tuyauReseau = tuyau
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

    // Comme Skydive : ⌘ droite deux fois ouvre (ou ferme) la conversation, sans dire « Orso ».
    // (⌥ deux fois est pris par l'app Claude.)
    // Échap deux fois arrête tout. Rien n'est intercepté : on observe seulement les touches.
    func installerRaccourcis() {
        let gerer: (NSEvent) -> Void = { [weak self] e in
            guard let s = self else { return }
            if e.type == .flagsChanged && e.keyCode == 54 && e.modifierFlags.contains(.command) {
                if Date().timeIntervalSince(s.dernierOption) < 0.4 {
                    s.dernierOption = .distantPast
                    s.envoyerSession("basculer")
                } else {
                    s.dernierOption = Date()
                }
            } else if e.type == .keyDown && e.keyCode == 53 {
                if Date().timeIntervalSince(s.dernierEchap) < 1.0 {
                    s.dernierEchap = .distantPast
                    s.envoyerSession("stop")
                } else {
                    s.dernierEchap = Date()
                }
            } else if e.type == .keyDown {
                s.dernierOption = .distantPast
            }
        }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown], handler: gerer) {
            moniteurs.append(g)
        }
        if let l = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown], handler: { e in gerer(e); return e }) {
            moniteurs.append(l)
        }
    }

    // Accès à distance : un Mac verrouillé ne se pilote plus (macOS bloque tout, par sécurité, et personne ne peut taper
    // le mot de passe à ta place). Orso empêche donc l'écran de s'éteindre et l'économiseur de démarrer, qui sont ce
    // qui verrouille le Mac quand on ne le touche pas. Un verrouillage voulu (⌃⌘Q) reste possible.
    func reseauConnecte() -> Bool {
        guard let d = try? Data(contentsOf: etatReseau),
              let e = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return false }
        return (e["etat"] as? String) == "Running"
    }

    func appliquerEveil() {
        minuterieEveil?.invalidate()
        if assertionEcran != 0 { IOPMAssertionRelease(assertionEcran); assertionEcran = 0 }
        guard eveilActif else { return }
        IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                    IOPMAssertionLevel(kIOPMAssertionLevelOn), "Orso : accès à distance" as CFString, &assertionEcran)
        let tic = { [weak self] in
            guard let s = self else { return }
            IOPMAssertionDeclareUserActivity("Orso : accès à distance" as CFString, kIOPMUserActiveLocal, &s.assertionActivite)
        }
        tic()
        minuterieEveil = Timer.scheduledTimer(withTimeInterval: 50, repeats: true) { _ in tic() }
    }

    static let dossierOrso = NSHomeDirectory() + "/.pilote-mac"
    var microCoupe: Bool { FileManager.default.fileExists(atPath: Orso.dossierOrso + "/micro_coupe") }

    @objc func basculerMicro(_ item: NSMenuItem) {
        let f = Orso.dossierOrso + "/micro_coupe"
        if microCoupe {
            try? FileManager.default.removeItem(atPath: f)
            bulle.recevoir(["bulle": "Micro rallumé.", "qui": "systeme"])
        } else {
            try? FileManager.default.createDirectory(atPath: Orso.dossierOrso, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: f, contents: nil)
            ecoute.arreter()
            bulle.recevoir(["bulle": "Micro coupé : je n'entends plus rien.", "qui": "systeme"])
        }
        item.state = microCoupe ? .on : .off
    }

    static func modeConfidentialite() -> String {
        guard let d = FileManager.default.contents(atPath: dossierOrso + "/confidentialite.json"),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let mode = j["mode"] as? String else { return "Local strict" }
        return ["local_strict": "Local strict", "cloud_ponctuel": "au cas par cas", "cloud_autorise": "Claude autorisé"][mode] ?? "Local strict"
    }

    @objc func expliquerConfidentialite() {
        bulle.recevoir(["bulle": "Dis « mode local strict », « demande-moi avant d'utiliser Claude » ou « autorise Claude ». "
                        + "Les captures d'écran demandent toujours ton accord, sauf si tu dis « autorise les captures ».", "qui": "systeme"])
    }

    @objc func basculerEveil(_ item: NSMenuItem) {
        eveilActif.toggle()
        item.state = eveilActif ? .on : .off
        appliquerEveil()
    }

    @objc func parler() {
        envoyerSession("ouvrir")
    }

    func envoyerSession(_ quoi: String) {
        if let m = moteurSwift { m.session(quoi); return }
        guard let j = EtatOrso.jeton(), let url = URL(string: "http://127.0.0.1:8765/session") else { return }
        var r = URLRequest(url: url, timeoutInterval: 10)
        r.httpMethod = "POST"
        r.setValue("Bearer \(j)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try? JSONSerialization.data(withJSONObject: ["quoi": quoi])
        URLSession.shared.dataTask(with: r).resume()
    }

    @objc func ouvrirAssistant() {
        bienvenue.montrer()
    }

    @objc func redemarrer() {
        if avecMoteurSwift {
            try? FileManager.default.removeItem(at: support.appendingPathComponent("relance"))     // demandé : pas de délai de garde
            relancerApp()
            return
        }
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
        guard !quitte else { return }
        let marque = support.appendingPathComponent("relance")       // jamais deux relances en 2 minutes
        if let d = (try? FileManager.default.attributesOfItem(atPath: marque.path))?[.modificationDate] as? Date,
           Date().timeIntervalSince(d) < 120 { return }
        FileManager.default.createFile(atPath: marque.path, contents: nil)
        quitte = true
        moteur?.terminate()
        reseau?.terminate()
        arreterMoteurSwift()
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.createsNewApplicationInstance = true
        let ici = Bundle.main.bundleURL
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            NSWorkspace.shared.openApplication(at: ici, configuration: cfg) { _, _ in
                DispatchQueue.main.async { NSApp.terminate(nil) }
            }
        }
    }

    @objc func chercherMaj() { maj.verifier() }

    @objc func quitter() {
        quitte = true
        ecoute.arreter()
        bulle.arreter()
        moteur?.terminate()
        reseau?.terminate()
        arreterMoteurSwift()
        NSApp.terminate(nil)
    }

    func applicationWillTerminate(_ note: Notification) {
        quitte = true
        moteur?.terminate()
        reseau?.terminate()
        arreterMoteurSwift()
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

extension Orso: NSMenuItemValidation {
    // le micro et le mode peuvent changer à la voix : le menu se remet à jour à chaque ouverture
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(basculerMicro(_:)) { item.state = microCoupe ? .on : .off }
        if item.action == #selector(expliquerConfidentialite) { item.title = "Confidentialité : " + Orso.modeConfidentialite() }
        return true
    }
}
