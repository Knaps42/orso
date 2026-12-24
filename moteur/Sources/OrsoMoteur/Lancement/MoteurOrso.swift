#if os(macOS)
import AppKit
import ApplicationServices
import CoreGraphics

// Le moteur d'Orso tout assemblé, pour l'app (mac/main.swift) :
//   let m = MoteurOrso(dossier: ~/.pilote-mac, modeles: modèles livrés, ressources: dossier de page.html et mac.html,
//                      bulle: voyant de l'app, jeton: jeton du téléphone, version: version de l'app)
//   try await m.demarrer() … m.etatJSON … m.niveauMicro … m.session("basculer") … await m.arreter()
// Tout reste sur le Mac sauf ce que la politique de confidentialité autorise (Agent/Confidentialite.swift).

extension MainsMac: MainsReprenables {}

/// Bulle de l'app pour l'affichage, voix d'Orso (Piper UPMC, repli sur la voix du Mac) pour parler.
final class BulleEtVoix: Voyant, @unchecked Sendable {
    let bulle: Voyant
    let voix: VoixOrso
    init(bulle: Voyant, voix: VoixOrso) { self.bulle = bulle; self.voix = voix }
    func annoncer(_ a: Annonce) { bulle.annoncer(a) }
    /// Phrase par phrase (le Pilote ne demande la voix que si la demande était orale et une question, ou si on l'a demandé).
    func dire(_ texte: String) { voix.direPhrases(decouperPhrases(texte)) }
    func taire() { voix.taire() }
    func interrompre(par entendu: String) { voix.interrompre(par: entendu) }
    var parle: Bool { voix.parle }
    var bulleAffichee: BulleAffichee? { bulle.bulleAffichee }
    func cacherBulle() { bulle.cacherBulle() }
}

/// Images de l'écran montré : capture continue allumée seulement quand un téléphone regarde.
final class SourceEcranOrso: SourceEcran, @unchecked Sendable {
    let source: SourceEcranMac
    private var veille: Task<Void, Never>?
    /// Pointeur de l'utilisateur et cibles d'Orso montrés sur l'image du téléphone (comme l'ancien moteur).
    let pointeur = DiffuseurPointeur(position: {
        let p = CGEvent(source: nil)?.location ?? .zero
        return Point(x: Double(p.x), y: Double(p.y))
    }, ecran: {
        let b = EcranMontre.partage.choisi().1
        return Rectangle(x: Double(b.minX), y: Double(b.minY), l: Double(b.width), h: Double(b.height))
    })
    init(_ s: SourceEcranMac) {
        source = s
        pointeur.surMouvement = { [weak s] in s?.reveiller() }
    }

    func imageCourante() -> (version: Int, image: (any ImageEcran)?) { source.imageCourante() }
    func nouveauFilmeur() -> (any Filmeur)? { FilmeurMac() }
    var ecrans: Int { max(CaptureEcran.ecrans().count, 1) }
    var points: Double { Double(EcranMontre.partage.choisi().1.height) }
    var verrouille: Bool {
        guard let d = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        if let b = d["CGSSessionScreenIsLocked"] as? Bool { return b }
        if let n = d["CGSSessionScreenIsLocked"] as? Int { return n != 0 }
        return false
    }

    func demarrer(telephones: Telephones) async {
        pointeur.demarrer(telephones)
        veille?.cancel()
        veille = Task { [source] in
            var allumee = false
            while !Task.isCancelled {
                let regardent = await telephones.regardent()
                if regardent != allumee {
                    allumee = regardent
                    if regardent { source.demarrer() } else { source.arreter() }
                }
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            if allumee { source.arreter() }
        }
    }

    func arreter() {
        veille?.cancel()
        pointeur.arreter()
        source.arreter()
    }
}

/// Presse-papiers, capture annotée pour Siri, adresse du réseau privé.
final class ServicesMacOrso: ServicesServeur, @unchecked Sendable {
    let mains: MainsMac
    let dossier: URL
    init(mains: MainsMac, dossier: URL) { self.mains = mains; self.dossier = dossier }

    func pressePapiers() async -> String {
        await MainActor.run { NSPasteboard.general.string(forType: .string) ?? "" }
    }

    func captureSiri(message: String, numeros: Bool) async -> Data? {
        if numeros { return try? await mains.captureNumerotee(message: message).jpeg }
        guard let c = try? await mains.capturer(zone: nil) else { return nil }
        return CaptureEcran.bandeau(c, message).jpeg
    }

    func adresseReseau() async -> String? {
        guard let d = try? Data(contentsOf: dossier.appendingPathComponent("reseau/etat.json")),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        return AssistantInstallationOrso.adresse(j)
    }
}

/// Autorisations et actions de l'assistant d'installation sur macOS.
final class SondesMac: SondesAssistant, @unchecked Sendable {
    func permissions() -> (ecran: Bool, acces: Bool) {
        (CGPreflightScreenCaptureAccess() || SondesMac.nomsDeFenetresVisibles(), AXIsProcessTrusted())
    }

    /// La réponse de CGPreflightScreenCaptureAccess reste figée dans le processus : le nom des fenêtres des
    /// autres applis n'est visible qu'avec l'autorisation d'enregistrer l'écran, et se lit à l'instant.
    static func nomsDeFenetresVisibles() -> Bool {
        let moi = ProcessInfo.processInfo.processIdentifier
        guard let liste = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        return liste.contains { w in
            ((w[kCGWindowOwnerPID as String] as? Int32) ?? moi) != moi
                && ((w[kCGWindowLayer as String] as? Int) ?? 1) == 0
                && !((w[kCGWindowName as String] as? String) ?? "").isEmpty
        }
    }

    func demanderEcran() { _ = CGRequestScreenCaptureAccess() }

    func demanderAccessibilite() {
        let cle = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([cle: true] as CFDictionary)
    }

    func ouvrir(_ adresse: String) {
        guard let u = URL(string: adresse) else { return }
        DispatchQueue.main.async { _ = NSWorkspace.shared.open(u) }
    }

    func relancer() {
        // le moteur vit dans l'app : c'est l'app qui se relance entière (elle écoute cette notification)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            NotificationCenter.default.post(name: Notification.Name("OrsoRelancer"), object: nil)
        }
    }
}

/// Navigateur, Terminal et applications pour l'installation des IA (GestionnaireIA).
final class SondesIAMac: SondesIA, @unchecked Sendable {
    /// Page choisie par l'utilisateur (connexion, site officiel) : montrée devant.
    func ouvrir(_ adresse: String) {
        guard let u = URL(string: adresse) else { return }
        DispatchQueue.main.async {
            let c = NSWorkspace.OpenConfiguration()
            c.activates = true
            NSWorkspace.shared.open(u, configuration: c, completionHandler: nil)
        }
    }

    /// L'assistant de connexion officiel attend la saisie de l'utilisateur : Terminal passe devant.
    func ouvrirTerminal(_ script: URL) {
        DispatchQueue.main.async {
            let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
            let c = NSWorkspace.OpenConfiguration()
            c.activates = true
            NSWorkspace.shared.open([script], withApplicationAt: terminal, configuration: c, completionHandler: nil)
        }
    }

    /// Application de fond (Ollama) : lancée sans prendre la fenêtre regardée.
    func ouvrirApp(_ chemin: String) {
        DispatchQueue.main.async {
            let c = NSWorkspace.OpenConfiguration()
            c.activates = false
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: chemin), configuration: c, completionHandler: nil)
        }
    }
}

public final class MoteurOrso: @unchecked Sendable {
    public let dossier: URL
    public let modeles: URL
    public let ressources: URL
    public let version: String
    let bulle: Voyant
    let jeton: String
    public static let PORT: UInt16 = 8765

    private let v = NSLock()
    private var pilote: Pilote?
    private var passerelle: PasserelleServeur?
    private var serveur: ServeurOrso?
    private var micro: MicroMac?
    private var ecran: SourceEcranOrso?
    private var routeur: RouteurCerveaux?
    private var taches: [Task<Void, Never>] = []
    private var remontee: Remontee?
    private var etatCache = "{}"
    private var _choix: ChoixDeCerveau?
    /// Sous-menu « Cerveau » de l'app : liste des IA et choix de celle qu'Orso utilise.
    public var choixCerveaux: ChoixDeCerveau? { v.withLock { _choix } }

    public init(dossier: URL, modeles: URL, ressources: URL, bulle: Voyant, jeton: String, version: String) {
        self.dossier = dossier; self.modeles = modeles; self.ressources = ressources
        self.bulle = bulle; self.jeton = jeton; self.version = version
    }

    /// Modèles de la voix : ceux de l'app, sinon ceux téléchargés par l'assistant.
    var dossierModeles: URL { ModelesVoix.dossier(livres: modeles, telecharges: dossier.appendingPathComponent("modeles", isDirectory: true)) }

    public func demarrer() async throws {
        guard v.withLock({ self.serveur == nil }) else { return }
        let fm = FileManager.default
        try fm.createDirectory(at: dossier, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let secret = Securite.jetonURL(32)

        let oreille = Oreille(modeles: dossierModeles, dossier: dossier)
        let mains = MainsMac(dossier: dossier)
        let livres = modeles, telecharges = dossier.appendingPathComponent("modeles", isDirectory: true)
        let voix = VoixOrso(dossier: dossier, modeles: { ModelesVoix.piper(livres: livres, telecharges: telecharges) })
        var telechargementVoix: Task<Void, Never>?
        // modèle téléchargé abîmé (fichiers présents mais illisibles) : effacé puis retéléchargé, une fois par lancement
        let reparationFaite = UneSeuleFois()
        voix.reparer = { m in
            guard m.deletingLastPathComponent().standardizedFileURL.path == telecharges.standardizedFileURL.path,
                  reparationFaite.premiere() else { return }
            NSLog("Orso : modèle de voix abîmé, retéléchargement ; voix du Mac en attendant")
            try? FileManager.default.removeItem(at: m)
            Task.detached(priority: .background) {
                do {
                    _ = try await ModelesVoix.installerPiper(dans: telecharges)
                    voix.prechauffer()
                } catch {
                    NSLog("Orso : voix Piper non retéléchargée (\(error)) ; voix du Mac")
                }
            }
        }
        if ModelesVoix.piper(livres: livres, telecharges: telecharges) != nil {
            voix.prechauffer()
        } else {
            // premier lancement : la voix choisie (≈ 77 Mo, modèle public, empreinte vérifiée) ; d'ici là, la voix du Mac
            telechargementVoix = Task.detached(priority: .background) {
                do {
                    _ = try await ModelesVoix.installerPiper(dans: telecharges)
                    voix.prechauffer()
                } catch {
                    NSLog("Orso : voix Piper non téléchargée (\(error)) ; voix du Mac en attendant")
                }
            }
        }
        let voyant = VoyantTelephones(bulle: BulleEtVoix(bulle: bulle, voix: voix))
        let source = SourceDifferee()
        let pilote = Pilote(mains: mains, voyant: voyant, systeme: SystemeMacReel(), cerveaux: source, oreille: oreille, dossier: dossier)
        await pilote.reglerVersion(version)
        // préparer en silence la demande suivante (demandé par l'utilisateur), borné : fenêtre de la tâche finie seulement,
        // abandonnée si l'appli change ou s'il parle, toutes les 5 min au plus, jamais messagerie, mail ni banque
        // (TempsReel.swift) ; ~/.pilote-mac/sans_anticipation la coupe
        await pilote.reglerAnticipation(true)
        let irritants = pilote.irritants
        irritants.demarrageMoteur()                 // plantage du moteur précédent : noté pour l'audit
        // remontée anonyme des irritants (comptes seulement), si l'utilisateur l'a cochée : Agent/Remontee.swift
        let remontee = Remontee(dossier: dossier)
        remontee.reglerVersion(version)
        oreille.surRepliVoix = { irritants.noter("voix_repli", "empreinte vocale périmée oubliée après 2 refus : réapprentissage") }
        let echo = pilote.echo                      // l'oreille jette l'écho d'Orso avant tout recollage de phrase
        oreille.estEcho = { echo.estEcho($0) }
        oreille.orsoParle = { voix.parle }          // sa propre voix ne sert jamais à apprendre la tienne
        mains.surCession = { [weak pilote] t in Task { await pilote?.dire(.systeme, t) } }

        // cerveaux : capacités détectées + ~/.pilote-mac/cerveaux.json, sous la vraie politique
        let politique = PolitiqueAgent()
        politique.pilote = pilote
        let transport = TransportURLSession()
        let capacites = await DetectionCapacites.detecter()
        let reglages = ReglagesCerveaux.lire(dossier)
        var ollama: [String] = []
        if capacites.ollama { ollama = await AssemblageCerveaux.modelesOllama(TransportURLSession(delai: 3)) }
        let pol = pilote.politique
        let coffre = CoffreTrousseau()
        let relais = RelaisIPhone()         // IA d'Apple prêtée par l'iPhone (raccourci « OrsoIA »)
        let contexte = ContexteCerveaux(dossier: dossier, mcpURL: "http://127.0.0.1:\(MoteurOrso.PORT)/mcp", mcpJeton: secret,
                                        consignes: { nom in Consignes.texte(mode: pol.resume(), cerveau: nom) },
                                        coffre: coffre, transport: transport, relaisIPhone: relais)
        let (entrees, notes) = AssemblageCerveaux.entrees(capacites: capacites, reglages: reglages, contexte: contexte, modelesOllama: ollama)
        let dossierReglages = dossier
        let routeur = AssemblageCerveaux.routeur(entrees, reglages: reglages, politique: politique, annoncer: { [weak pilote] m in
            Task { await pilote?.dire(.systeme, m) }
        }, surChoix: { id in ReglagesCerveaux.enregistrerChoix(id, dossier: dossierReglages) },
           inactifs: AssemblageCerveaux.clesSansActivation(coffre: coffre, reglages: reglages))
        source.source = routeur
        // toutes les IA du catalogue, même absentes : la choisir l'installe et ouvre sa connexion officielle (forfait)
        let gestionnaire = GestionnaireIA(contexte: contexte, routeur: routeur, sondes: SondesIAMac(), puceApple: capacites.puceApple,
                                          memoireGo: capacites.memoireGo, progression: { [weak pilote] t in
            Task { await pilote?.dire(.systeme, t) }
        })
        await routeur.reglerInstallateur { [weak gestionnaire] f in await gestionnaire?.pourFamille(f) }
        await routeur.reglerConfirmateur { [weak gestionnaire] p in await gestionnaire?.repondreConfirmation(p) }
        let choix = ChoixParRouteur(routeur: routeur, dossier: dossier, gestionnaire: gestionnaire)

        let ecran = SourceEcranOrso(SourceEcranMac(dossier: dossier))
        mains.surCible = { [weak ecran] p, nouveau in ecran?.pointeur.cible(p, nouveau: nouveau) }
        let assistant = AssistantInstallationOrso(dossier: dossier, jeton: jeton, port: Int(MoteurOrso.PORT), modelesLivres: modeles, sondes: SondesMac())
        let passerelle = PasserelleServeur(pilote: pilote, voyant: voyant, jeton: jeton, oreille: oreille, ecran: ecran,
                                           services: ServicesMacOrso(mains: mains, dossier: dossier), assistant: assistant, secretMCP: secret)
        await pilote.reglerOubliVoix { [weak passerelle] in try? await passerelle?.oublierVoix() }
        let serveur = ServeurOrso(moteur: passerelle, ressources: ressources)
        if reglages.iphone != false {
            serveur.relaisIA = relais
            serveur.modeleIA = reglages.iphone_modele ?? .appareil
            let telephones = serveur.telephones
            await relais.regler(prevenir: { await telephones.lancerIA() }, prets: { await telephones.prets })
        }
        try await serveur.demarrer(hote: "127.0.0.1", port: MoteurOrso.PORT)
        for n in notes { await pilote.dire(.systeme, n) }

        // micro du Mac en direct : même file série que l'oreille (passerelle), coupé par ~/.pilote-mac/micro_coupe
        let micro = MicroMac(dossier: dossier)
        micro.surSon = { [weak passerelle] x in passerelle?.sonMac(x) }
        passerelle.microSansTraitement = { [weak micro] in micro?.sansTraitement ?? false }
        let coupe = dossier.appendingPathComponent("micro_coupe")
        let surveillance = Task { [weak self] in
            var allume = false
            var repliNote = false
            while !Task.isCancelled {
                let voulu = !FileManager.default.fileExists(atPath: coupe.path) && Oreille.installes(self?.dossierModeles ?? URL(fileURLWithPath: "/"))
                if micro.sansTraitement && !repliNote {
                    repliNote = true
                    irritants.noter("voix_repli", "micro sans traitement vocal (le traitement d'Apple ne rendait que du silence)")
                }
                if voulu != allume {
                    allume = voulu
                    if voulu { micro.demarrer() } else { micro.arreter() }
                }
                if let p = self?.piloteCourant {
                    let j = await p.etatEssaiJSON()
                    self?.majEtat(j)
                }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
            micro.arreter()
        }

        // réseau privé Tailscale intégré (bibliothèque Go liée dans l'app)
        #if canImport(CReseau)
        let reseau = dossier.appendingPathComponent("reseau", isDirectory: true)
        try? fm.createDirectory(at: reseau.appendingPathComponent("tailscale"), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        _ = ReseauPrive.demarrer(dossier: reseau.appendingPathComponent("tailscale"), etat: reseau.appendingPathComponent("etat.json"),
                                 port: Int(MoteurOrso.PORT))
        #endif

        // canal d'essai : ~/.pilote-mac/canal contient le chemin du dossier des consignes
        var canal: Task<Void, Never>?
        if let c = try? String(contentsOf: dossier.appendingPathComponent("canal"), encoding: .utf8) {
            let chemin = c.trimmingCharacters(in: .whitespacesAndNewlines)
            if !chemin.isEmpty { canal = Task { await pilote.canal(URL(fileURLWithPath: (chemin as NSString).expandingTildeInPath)) } }
        }

        let boucleRemontee = Task.detached(priority: .background) { await remontee.boucle() }   // toutes les heures
        v.withLock {
            self.pilote = pilote; self.passerelle = passerelle; self.serveur = serveur; self.micro = micro; self.ecran = ecran
            self._choix = choix
            self.routeur = routeur
            self.remontee = remontee
            taches = [surveillance, boucleRemontee] + (canal.map { [$0] } ?? []) + (telechargementVoix.map { [$0] } ?? [])
        }
        let j = await pilote.etatEssaiJSON()
        majEtat(j)
    }

    public func arreter() async {
        piloteCourant?.irritants.arretMoteur()
        if let r = v.withLock({ () -> Remontee? in let x = remontee; remontee = nil; return x }) {
            await r.envoyerAvantFermeture(auPlus: 1.5)      // l'arrêt de l'app est borné à 3 s
        }
        let (s, t, e) = v.withLock { () -> (ServeurOrso?, [Task<Void, Never>], SourceEcranOrso?) in
            let r = (serveur, taches, ecran)
            serveur = nil; taches = []; ecran = nil; pilote = nil; passerelle = nil; routeur = nil
            return r
        }
        t.forEach { $0.cancel() }
        micro?.arreter()
        e?.arreter()
        await s?.arreter()          // arrête la tâche, ferme le cerveau (extinction de la passerelle)
        #if canImport(CReseau)
        ReseauPrive.arreter()
        #endif
    }

    var piloteCourant: Pilote? { v.withLock { pilote } }

    // MARK: menu « Cerveau » de l'app

    /// Tous les cerveaux détectés, pour le menu : identifiant, nom, utilisable maintenant, raison sinon.
    public func listeCerveaux() async -> [(id: String, nom: String, disponible: Bool, raison: String)] {
        guard let r = v.withLock({ routeur }) else { return [] }
        return await r.liste().map { (id: $0.id, nom: $0.nom + ($0.choisi ? " (choisi)" : ""), disponible: $0.disponible, raison: $0.raison) }
    }

    /// Choisit le cerveau (nil = automatique), l'enregistre dans cerveaux.json et le dit. Rend la phrase dite.
    @discardableResult
    public func choisirCerveau(_ id: String?) async -> String {
        guard let r = v.withLock({ routeur }) else { return "Orso démarre encore." }
        let phrase = await r.choisirCerveau(id)
        if let p = piloteCourant {
            await p.fermerConversation()
            await p.dire(.systeme, phrase)
        }
        return phrase
    }

    private func majEtat(_ j: String) {
        var texte = j
        if var d = (try? JSONSerialization.jsonObject(with: Data(j.utf8))) as? [String: Any] {
            d["version"] = version
            d["micro"] = ["en_marche": micro?.enMarche ?? false, "probleme": micro?.probleme ?? NSNull()] as [String: Any]
            if let data = try? JSONSerialization.data(withJSONObject: d, options: [.sortedKeys]) { texte = String(decoding: data, as: UTF8.self) }
        }
        v.withLock { etatCache = texte }
    }

    /// Le même état que « !etat » du canal d'essai (rafraîchi toutes les 3 s), pour le menu de l'app.
    public var etatJSON: String { v.withLock { etatCache } }

    /// Niveau instantané du micro du Mac (0…1), pour animer la bulle.
    public var niveauMicro: Float { v.withLock { micro }?.niveauInstant ?? 0 }

    /// Raccourcis clavier de l'app : « ouvrir », « fermer », « basculer » la conversation, ou « stop ».
    public func session(_ quoi: String) {
        guard let p = v.withLock({ passerelle }) else { return }
        Task { _ = await p.session(quoi) }
    }
}
#endif
