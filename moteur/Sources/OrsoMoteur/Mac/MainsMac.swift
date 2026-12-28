#if os(macOS)
import AppKit
import ApplicationServices

/// Le pilotage du Mac pour UNE tâche (port de la classe Machine de `app/pilote_mac.py`).
///
/// Règles (demandes de l'utilisateur, 21/12/2026) :
/// - Orso ne prend PAS la souris de l'utilisateur : d'abord les actions d'accessibilité (AXPress,
///   AXSetValue, AXConfirm, AXShowMenu, AXIncrement…), puis des événements envoyés à la seule appli
///   visée (CGEvent.postToPid, le curseur système ne bouge pas), et le curseur global seulement en
///   dernier recours (applis qui ignorent les événements envoyés au pid), quand l'utilisateur ne touche
///   à rien ; le curseur est alors remis à sa place. Voir les limites dans Evenements.swift.
/// - Orso montre son propre curseur (Curseur.swift), un par tâche.
/// - Orso n'active aucune fenêtre sans nécessité : si l'utilisateur regarde une fenêtre en plein écran,
///   les applis sont ouvertes en arrière-plan et Orso y travaille par l'accessibilité.
/// - Fenêtres privées (mots de passe, banque…) : ni lues, ni capturées (noircies), ni pilotées.
///   Terminal n'en fait plus partie par défaut.
///
/// Coordonnées : points écran, origine en haut à gauche de l'écran principal (comme l'accessibilité
/// et CGEvent). Les captures donnent `echelle` et `origine` pour convertir (Capture.versEcran).
public final class MainsMac: Mains, @unchecked Sendable {
    public let tache: String
    public let etiquette: String
    public let dossier: URL
    /// Une seule série de gestes à la fois pour cette tâche (comme `gestes` en Python).
    private let file = DispatchQueue(label: "app.orso.mains", qos: .userInitiated)
    private let verrou = NSLock()
    private let ev = Evenements()
    private var _stop = false
    private var ciblePid: pid_t?
    /// Applis ouvertes par Orso pendant la tâche : `ranger` peut les refermer. {identifiant: nom}
    private var lancees: [String: String] = [:]
    private var elements: [ElementNumerote] = []
    private var elementsLe = 0.0
    private var _derniereCapture: Capture?
    private var derniereAction = 0.0
    private var enfonce: (CGPoint, Evenements.Voie)?
    private var installeesCache: [String]?
    private lazy var vue = VueEcran { [unowned self] in try self.lecture() }

    /// Orso va agir à ce point (points écran) : repère sur l'image du téléphone (message « cible »).
    public var surCible: (@Sendable (Point, Bool) -> Void)?
    /// Prévenir l'utilisateur (bulle) : « Tu utilises la souris : j'attends. »
    public var surCession: (@Sendable (String) -> Void)?
    /// Dernier recours permis : prendre le curseur global quand une appli ignore les événements envoyés.
    public var sourisGlobalePermise = true
    /// nil : automatique (arrière-plan si l'utilisateur regarde une fenêtre en plein écran).
    public var arrierePlan: Bool?
    public var montrerCurseur = true
    /// Écran capturé : 0 = celui de l'appli visée (sinon le principal), n = n-ième écran.
    public var ecran = 0

    public init(tache: String = "orso", etiquette: String = "",
                dossier: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".pilote-mac")) {
        self.tache = tache; self.etiquette = etiquette; self.dossier = dossier
    }

    /// Des mains pour une autre tâche menée en parallèle : son propre curseur (nuance et étiquette), sa
    /// propre file de gestes ; mêmes réglages. La vraie souris, elle, n'est prise que par une tâche à la fois.
    public func pourTache(_ id: String, etiquette: String = "") -> MainsMac {
        let m = MainsMac(tache: id, etiquette: etiquette, dossier: dossier)
        m.surCession = surCession; m.surCible = surCible
        m.sourisGlobalePermise = sourisGlobalePermise; m.arrierePlan = arrierePlan; m.montrerCurseur = montrerCurseur
        return m
    }

    /// La vraie souris est à tout le monde (l'utilisateur d'abord) : une seule tâche d'Orso la prend à la fois.
    private static let verrouSouris = NSLock()

    // MARK: - outils internes

    private func maintenant() -> Double { ProcessInfo.processInfo.systemUptime }

    private func surFile<T>(_ f: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<T, Error>) in
            file.async { c.resume(with: Result { try f() }) }
        }
    }

    private var stop: Bool {
        get { verrou.lock(); defer { verrou.unlock() }; return _stop }
        set { verrou.lock(); _stop = newValue; verrou.unlock() }
    }

    public var derniereCapture: Capture? {
        verrou.lock(); defer { verrou.unlock() }; return _derniereCapture
    }

    /// Arrêt demandé, ou souris dans le coin supérieur gauche (arrêt d'urgence, comme en Python).
    func verifier() throws {
        if stop { throw ErreurMac.interrompu }
        let p = Evenements.positionSouris(), b = CGDisplayBounds(CGMainDisplayID())
        if p.x <= b.minX + 1 && p.y <= b.minY + 1 {
            stop = true
            throw ErreurMac.interrompu
        }
    }

    func patienter(_ s: Double) throws {
        let fin = maintenant() + min(max(s, 0), 30)
        while maintenant() < fin {
            try verifier()
            Thread.sleep(forTimeInterval: min(0.05, max(0, fin - maintenant())))
        }
    }

    func mots() -> [String] { motsPrives(dossier: dossier) }

    func installees() -> [String] {
        if let c = installeesCache { return c }
        let c = Applis.installees()
        installeesCache = c
        return c
    }

    /// L'appli sur laquelle Orso travaille : celle qu'il a ouverte pour la tâche, sinon celle de devant.
    func cible() -> AppliVisee? {
        if let p = ciblePid, let a = appliDe(p) { return a }
        ciblePid = nil
        return appliActive()
    }

    /// Travailler sur cette appli (pid) sans la ramener devant ; nil : l'appli de devant.
    public func viser(pid: Int32?) { file.async { self.ciblePid = pid; self.vue.oublier() } }

    func priveeAppli(_ a: AppliVisee) -> Bool {
        let titre = fenetrePrincipale(a.el).map { AX.nettoyer(AX.texte(AX.lire($0, "AXTitle"))) } ?? ""
        return estPrive(a.nom + " " + titre, mots: mots())
    }

    func discret() -> Bool { arrierePlan ?? pleinEcranDevant() }

    /// L'utilisateur touche-t-il la souris ou le clavier ? (ses gestes matériels, pas ceux d'Orso)
    public var utilisateurActif: Bool {
        Evenements.calmeUtilisateur() < 1.0 && maintenant() - ev.dernierGlobal > 1.0
    }

    /// Si l'utilisateur utilise la souris ou le clavier, attend deux secondes de calme avant de continuer.
    func ceder() throws {
        guard utilisateurActif else { return }
        surCession?("Tu utilises la souris ou le clavier : j'attends.")
        let debut = maintenant()
        while Evenements.calmeUtilisateur() < 2 {
            try patienter(0.1)
            if maintenant() - debut > 120 { throw ErreurMac.refus("l'utilisateur utilise le Mac : action non faite, réessaie plus tard") }
        }
    }

    // MARK: - curseur d'Orso

    @MainActor private static func allerCurseur(_ tache: String, _ etiquette: String, _ p: Point) async {
        await Curseurs.partage.curseur(tache, etiquette: etiquette).aller(p)
    }
    @MainActor private static func ondeCurseur(_ tache: String, _ etiquette: String, _ fois: Int) {
        Curseurs.partage.curseur(tache, etiquette: etiquette).onde(fois: fois)
    }

    private func curseur(_ p: CGPoint, nouveau: Bool = true) async {
        surCible?(Point(x: Double(p.x), y: Double(p.y)), nouveau)
        guard montrerCurseur else { return }
        await MainsMac.allerCurseur(tache, etiquette, Point(x: p.x, y: p.y))
    }
    private func onde(_ fois: Int = 1) async {
        guard montrerCurseur else { return }
        await MainsMac.ondeCurseur(tache, etiquette, fois)
    }
    /// Retire le curseur de cette tâche (fin de tâche).
    public func retirerCurseur() {
        let t = tache
        Task { @MainActor in Curseurs.partage.retirer(t) }
    }

    // MARK: - lecture

    func lecture() throws -> LectureFenetre {
        guard AXIsProcessTrusted() else { throw ErreurMac.autorisation(autorisationManquante("regarder") ?? "accessibilité refusée") }
        guard let a = cible() else { return LectureFenetre(appli: "", fenetre: "", bruts: []) }
        if priveeAppli(a) { return LectureFenetre(appli: a.nom, bundle: a.bundle, fenetre: "", bruts: [], privee: true) }
        let (appli, fenetre, bruts) = arbreMac(a)
        return LectureFenetre(appli: appli, bundle: a.bundle, fenetre: fenetre, bruts: bruts)
    }

    public func lireFenetre() async throws -> VueFenetre {
        try await surFile {
            try self.verifier()
            let recent = self.maintenant() - self.derniereAction < 2
            let p = try recent ? self.vue.stabiliser(verifier: self.verifier) : self.vue.photographier()
            return self.vue.montrer(p).vue
        }
    }

    // MARK: - captures

    /// Écran à capturer : (identifiant, bornes en points).
    func ecranVise(pour point: CGPoint? = nil) -> (CGDirectDisplayID, CGRect) {
        let tous = CaptureEcran.ecrans()
        if ecran > 0 && ecran <= tous.count { return tous[ecran - 1] }
        var centre = point
        if centre == nil, let a = cible(), let f = fenetrePrincipale(a.el), let c = AX.cadre(f) { centre = CGPoint(x: c.midX, y: c.midY) }
        if let c = centre, let e = tous.first(where: { $0.1.contains(c) }) { return e }
        return tous[0]
    }

    /// Passe à l'écran suivant (plusieurs écrans).
    public func ecranSuivant() { ecran = ecran % max(CaptureEcran.ecrans().count, 1) + 1 }

    /// `agrandir` : nil = agrandie seulement pour une zone (zoom) ; false = taille réelle, grand côté ≤ 800 (zone suivie).
    private func prendre(zone: Rectangle?, agrandir: Bool? = nil) async throws -> (Capture, CGImage) {
        try verifier()
        let centre = zone.map { CGPoint(x: $0.x + $0.l / 2, y: $0.y + $0.h / 2) }
        let (id, bornes) = ecranVise(pour: centre)
        var rect = bornes
        if let z = zone {
            rect = CGRect(x: z.x, y: z.y, width: z.l, height: z.h).intersection(bornes)
            guard !rect.isNull, rect.width >= 2, rect.height >= 2 else { throw ErreurMac.refus("zone vide ou hors de l'écran") }
        }
        let r = Rectangle(x: bornes.minX, y: bornes.minY, l: bornes.width, h: bornes.height)
        let mots = self.mots()
        let avant = zonesPrivees(fenetresMac(), nomActif: nomActifMac(), mots: mots, ecran: r).0
        let brute = try await CaptureEcran.brute(rect, ecran: id)
        let apres = zonesPrivees(fenetresMac(), nomActif: nomActifMac(), mots: mots, ecran: r).0   // une fenêtre a pu bouger
        let sortie = agrandir == false ? tailleReduite(brute.width, brute.height, maxi: 800)
                                       : tailleReduite(brute.width, brute.height, agrandir: zone != nil)
        guard let img = CaptureEcran.preparer(brute, zone: rect, sortie: sortie, privees: avant + apres) else {
            throw ErreurMac.refus("capture illisible")
        }
        // empreinte de l'image brute, calculée comme `empreinte(zone:)` : la référence de `attendre_changement`
        let c = Capture(jpeg: CaptureEcran.jpeg(img), largeur: sortie.0, hauteur: sortie.1,
                        echelle: Double(rect.width) / Double(sortie.0), origine: Point(x: rect.minX, y: rect.minY),
                        empreinte: CaptureEcran.vignette(brute))
        verrou.lock(); _derniereCapture = c; verrou.unlock()
        return (c, img)
    }

    /// Capture pour l'IA (fenêtres privées noircies). Après une action récente, attend que l'écran cesse
    /// de bouger (au plus 3 s) plutôt qu'un délai fixe.
    public func capturer(zone: Rectangle?) async throws -> Capture {
        try await capturer(zone: zone, agrandir: nil)
    }

    /// Zone suivie (plateau de jeu…) : à sa taille réelle, jamais agrandie ; image plus légère à envoyer.
    public func capturerZone(_ zone: Rectangle) async throws -> Capture {
        try await capturer(zone: zone, agrandir: false)
    }

    func capturer(zone: Rectangle?, agrandir: Bool?) async throws -> Capture {
        if let m = autorisationManquante("voir") { throw ErreurMac.autorisation(m) }
        guard maintenant() - derniereAction < 3 else { return try await prendre(zone: zone, agrandir: agrandir).0 }
        try await Task.sleep(nanoseconds: 120_000_000)
        let fin = maintenant() + 3
        var avant: [UInt8]?
        while true {
            let (c, img) = try await prendre(zone: zone, agrandir: agrandir)
            let mini = CaptureEcran.vignette(img)
            // moins de 0,5 % de points changés : un curseur qui clignote ne compte pas
            if let a = avant, pointsChanges(a, mini) < 80 || maintenant() > fin { return c }
            avant = mini
            try await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    /// Capture immédiate (l'appelant vient de voir la zone stable, `attendre_changement`) : pas de seconde attente.
    public func capturerStable(zone: Rectangle?) async throws -> Capture {
        if let m = autorisationManquante("voir") { throw ErreurMac.autorisation(m) }
        return try await prendre(zone: zone, agrandir: zone == nil ? nil : false).0
    }

    /// Empreinte de la zone (nil : l'écran visé), sans JPEG ni IA : vignette 160×100 en niveaux de gris de la capture
    /// brute, exactement comme `Capture.empreinte` (même rectangle, même calcul) pour que les deux se comparent.
    /// Elle ne quitte jamais le Mac (seule l'image finale, fenêtres privées noircies, part vers l'IA).
    public func empreinte(zone: Rectangle?) async throws -> [UInt8] {
        if let m = autorisationManquante("voir") { throw ErreurMac.autorisation(m) }
        try verifier()
        let centre = zone.map { CGPoint(x: $0.x + $0.l / 2, y: $0.y + $0.h / 2) }
        let (id, bornes) = ecranVise(pour: centre)
        var rect = bornes
        if let z = zone {
            rect = CGRect(x: z.x, y: z.y, width: z.l, height: z.h).intersection(bornes)
            guard !rect.isNull, rect.width >= 2, rect.height >= 2 else { throw ErreurMac.refus("zone vide ou hors de l'écran") }
        }
        let brute = try await CaptureEcran.brute(rect, ecran: id)
        return CaptureEcran.vignette(brute)
    }

    /// Capture avec les numéros des éléments cliquables (retour Siri) et un bandeau de compte rendu.
    public func captureNumerotee(message: String? = nil) async throws -> Capture {
        var c = try await capturer(zone: nil)
        c = CaptureEcran.numeroter(c, try await surFile { self.elements })
        if let m = message { c = CaptureEcran.bandeau(c, m) }
        return c
    }

    // MARK: - souris (sans prendre celle de l'utilisateur)

    /// L'appli et la fenêtre qui recevraient un clic à ce point (ce qui est visible), ou nil.
    func receveur(_ p: CGPoint) -> FenetreVisible? {
        fenetresMac().first { f in
            p.x >= f.cadre.x && p.x < f.cadre.x + f.cadre.l && p.y >= f.cadre.y && p.y < f.cadre.y + f.cadre.h
        }
    }

    /// Cette appli ignore-t-elle probablement les événements envoyés au pid ? Liste de l'utilisateur
    /// (`souris-globale.txt`, un identifiant d'appli par ligne), ou fenêtre sans accessibilité (jeu, toile).
    func besoinSourisGlobale(_ pid: pid_t) -> Bool {
        guard sourisGlobalePermise else { return false }
        let bid = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
        let liste = ((try? String(contentsOf: dossier.appendingPathComponent("souris-globale.txt"), encoding: .utf8)) ?? "")
            .split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        if !bid.isEmpty && liste.contains(bid) { return true }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        guard let f = fenetrePrincipale(app) else { return true }
        return AX.elements(AX.lire(f, "AXChildren")).isEmpty
    }

    /// L'appli qui doit recevoir un geste à ce point : celle de la tâche si l'une de ses fenêtres est là
    /// (même cachée derrière la fenêtre de l'utilisateur), sinon ce qui est visible.
    func pidPour(_ p: CGPoint) -> pid_t? {
        if let c = ciblePid, fenetreDe(c, sous: p) != nil { return c }
        return receveur(p)?.pid
    }

    /// Geste de souris au point : envoyé à l'appli visée (le curseur de l'utilisateur ne bouge pas), ou, en
    /// dernier recours (appli qui ignore les événements envoyés), avec la vraie souris : voir `sourisGlobale`.
    func gesteSouris(_ p: CGPoint, pid: pid_t?, _ geste: (Evenements.Voie) throws -> Void) throws -> String {
        let pidVise = pid ?? pidPour(p)
        if let pv = pidVise, !besoinSourisGlobale(pv) {
            try geste(.pid(pv, fenetre: fenetreDe(pv, sous: p)?.numero))
            return "envoyé à \(NSRunningApplication(processIdentifier: pv)?.localizedName ?? "l'appli") (ta souris n'a pas bougé)"
        }
        guard let pv = pidVise else { throw ErreurMac.refus("aucune appli à cet endroit") }
        return try sourisGlobale(p, pid: pv) { v, _ in try geste(v) }
    }

    /// Dernier recours : la vraie souris. Seulement si l'appli est déjà devant et visible à ce point (jamais
    /// activer ni déplacer la fenêtre que regarde l'utilisateur), après 3 s sans qu'il touche la souris ; le
    /// geste s'arrête dès qu'il la reprend, et sinon la souris est remise exactement où il l'avait laissée.
    func sourisGlobale(_ p: CGPoint, pid: pid_t, _ geste: (Evenements.Voie, @escaping () -> Bool) throws -> Void) throws -> String {
        if let r = refusSourisGlobale(permise: sourisGlobalePermise, appliDevant: appliActive()?.pid == pid,
                                      pointVisible: receveur(p)?.pid == pid) { throw ErreurMac.refus(r) }
        MainsMac.verrouSouris.lock()
        defer { MainsMac.verrouSouris.unlock() }
        if Evenements.calmeSouris() < CALME_SOURIS_GLOBALE { surCession?("Tu utilises la souris : j'attends que tu la lâches.") }
        let debut = maintenant()
        while Evenements.calmeSouris() < CALME_SOURIS_GLOBALE {
            try patienter(0.1)
            if maintenant() - debut > 8 { throw ErreurMac.refus("l'utilisateur bouge la souris : dis-lui en 6 mots de la lâcher 2 secondes, puis réessaie") }
        }
        // l'appli a pu changer pendant l'attente
        if let r = refusSourisGlobale(permise: true, appliDevant: appliActive()?.pid == pid, pointVisible: receveur(p)?.pid == pid) {
            throw ErreurMac.refus(r)
        }
        let laissee = Evenements.positionSouris()
        ev.oublierPointGlobal()
        var repris = false
        let continuer: () -> Bool = { [ev] in
            let ici = Evenements.positionSouris()
            let posee: Point? = ev.dernierPointGlobal.map { Point(x: Double($0.x), y: Double($0.y)) }
            if utilisateurAReprisLaSouris(position: Point(x: Double(ici.x), y: Double(ici.y)), posee: posee) { repris = true }
            return !repris && !self.stop
        }
        defer {
            if !repris { Evenements.remettreSouris(laissee) }
            ev.oublierPointGlobal()
        }
        try geste(.global, continuer)
        if repris { throw ErreurMac.refus("tu as repris la souris : geste arrêté (je ne la reprends pas)") }
        return "avec la vraie souris (tu n'y touchais plus), remise ensuite à sa place"
    }

    func drapeaux(_ touches: String?) throws -> CGEventFlags {
        guard let t = touches, !t.isEmpty else { return [] }
        let c = try combinaison(t)
        var f = CGEventFlags()
        if c.cmd { f.insert(.maskCommand) }
        if c.ctrl { f.insert(.maskControl) }
        if c.alt { f.insert(.maskAlternate) }
        if c.shift { f.insert(.maskShift) }
        return f
    }

    /// Le point ne tombe pas dans une fenêtre privée, et reste 2 points à l'intérieur de l'écran.
    func pointAutorise(_ p: Point) throws -> CGPoint {
        let ecrans = CaptureEcran.ecrans()
        let brut = CGPoint(x: p.x, y: p.y)
        guard let b = ecrans.first(where: { $0.1.contains(brut) })?.1 else {
            throw ErreurMac.refus("point hors de l'écran (\(Int(p.x)), \(Int(p.y))) : relis la capture")
        }
        let q = borner(p, ecran: Rectangle(x: b.minX, y: b.minY, l: b.width, h: b.height))
        let pt = CGPoint(x: q.x, y: q.y)
        if let f = receveur(pt), estPrive(f.nom, mots: mots()) { throw ErreurMac.prive }
        return pt
    }

    func cliquer(_ p: CGPoint, bouton: String, fois: Int, touches: String?) throws -> String {
        try verifier()
        let flags = try drapeaux(touches)
        let pid = pidPour(p)
        let app = pid.map { AXUIElementCreateApplication($0) }
        // 1. accessibilité : rien ne bouge
        if flags.isEmpty && fois == 1 {
            if bouton == "left", let el = pressableSous(p, dans: app), try presserOuRien(el, "AXPress") {
                return "clic (accessibilité) sur « \(nomSousMac(p, dans: app)) »"
            }
            if bouton == "left", let el = AX.aPosition(p, dans: app),
               let r = AX.texte(AX.lire(el, "AXRole")), ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"].contains(r),
               focaliser(el) {
                return "clic (accessibilité) dans le champ"
            }
            if bouton == "right", let el = AX.aPosition(p, dans: app), AX.actions(el).contains("AXShowMenu"),
               try presserOuRien(el, "AXShowMenu") {
                return "menu (accessibilité)"
            }
        }
        // 2. événements à l'appli ; 3. curseur global en dernier recours
        let voie = try gesteSouris(p, pid: pid) { v in self.ev.cliquer(p, bouton: bouton, fois: fois, flags: flags, voie: v) }
        return decrire(.clic(Point(x: p.x, y: p.y), bouton: bouton, fois: fois, touches: touches)) + " " + voie
    }

    // MARK: - glisser et défiler sans la souris de l'utilisateur

    /// Glisser : 1. accessibilité (curseur, barre de défilement, fenêtre) ; 2. événements envoyés à l'appli,
    /// effet relu dans son arbre d'accessibilité jusqu'à 1,5 s, JAMAIS rejoué (sinon double déplacement) ;
    /// 3. vraie souris seulement si l'IA le demande explicitement (`souris`), aux conditions de `sourisGlobale`.
    func glisser(_ a: CGPoint, _ b: CGPoint, souris: Bool = false) throws -> String {
        try verifier()
        guard let pid = pidPour(a) else { throw ErreurMac.refus("aucune appli à cet endroit") }
        if souris {
            return try sourisGlobale(a, pid: pid) { v, continuer in self.ev.glisser(a, b, voie: v, continuer: continuer) }
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.0)
        if let r = try glisserAX(a, b, pid: pid, app: app) { return r }
        if besoinSourisGlobale(pid) { throw ErreurMac.refus(GLISSER_SOURIS_NECESSAIRE) }
        let avant = empreinteGlisser(a, b, app: app)
        ev.glisser(a, b, voie: .pid(pid, fenetre: fenetreDe(pid, sous: a)?.numero)) { !self.stop }
        let effet = try attendreEffetGlisser(avant: avant, lire: { self.empreinteGlisser(a, b, app: app) },
                                             dormir: { try self.patienter($0) })
        return messageGlisser(effet)
    }

    /// Ce que l'accessibilité voit autour des deux points (éléments, positions, ordre des voisins) : sert à
    /// savoir si un glisser envoyé à l'appli a eu un effet. Vide si l'appli n'expose rien.
    func empreinteGlisser(_ a: CGPoint, _ b: CGPoint, app: AXUIElement) -> String {
        var parties: [String] = []
        for p in [a, b] {
            guard let el = AX.aPosition(p, dans: app) else { continue }
            let c = AX.cadre(el).map { "\(Int($0.minX)),\(Int($0.minY)),\(Int($0.width)),\(Int($0.height))" } ?? ""
            parties.append("\(AX.texte(AX.lire(el, "AXRole")) ?? "")|\(AX.nettoyer(AX.texte(AX.lire(el, "AXTitle"))))|\(c)")
            if let parent = AX.element(AX.lire(el, "AXParent")) {
                for e in AX.elements(AX.lire(parent, "AXChildren")).prefix(80) {
                    let k = AX.cadre(e).map { "\(Int($0.minX)),\(Int($0.minY))" } ?? ""
                    parties.append("\(AX.nettoyer(AX.texte(AX.lire(e, "AXTitle"))))\(AX.nettoyer(AX.texte(AX.lire(e, "AXDescription"))))@\(k)")
                }
            }
        }
        return parties.joined(separator: ";")
    }

    /// Glisser par l'accessibilité, sans aucun événement de souris : nil si ce n'est pas un cas connu.
    func glisserAX(_ a: CGPoint, _ b: CGPoint, pid: pid_t, app: AXUIElement) throws -> String? {
        guard var el = AX.aPosition(a, dans: app) else { return nil }
        for _ in 0..<5 {
            let role = AX.texte(AX.lire(el, "AXRole")) ?? ""
            if ["AXSlider", "AXScrollBar"].contains(role), AX.modifiable(el, "AXValue"), let c = AX.cadre(el) {
                let mini = AX.nombre(AX.lire(el, "AXMinValue"))?.doubleValue ?? 0
                let maxi = AX.nombre(AX.lire(el, "AXMaxValue"))?.doubleValue ?? 1
                let v = valeurCurseur(minimum: mini, maximum: maxi, cadre: Rectangle(x: Double(c.minX), y: Double(c.minY), l: Double(c.width), h: Double(c.height)),
                                      point: Point(x: Double(b.x), y: Double(b.y)))
                guard AX.ecrire(el, "AXValue", NSNumber(value: v)) == .success else { return nil }
                return "réglé par l'accessibilité (sans souris)"
            }
            if role == "AXWindow" {
                // seulement par sa barre de titre ; jamais la fenêtre que regarde l'utilisateur
                guard let c = AX.cadre(el), a.y - c.minY < 30, AX.modifiable(el, "AXPosition") else { return nil }
                if let devant = appliActive(), devant.pid == pid,
                   let f = AX.element(AX.lire(devant.el, "AXFocusedWindow")), CFEqual(f, el) {
                    throw ErreurMac.refus("c'est la fenêtre que tu regardes : je ne la déplace pas")
                }
                var nouveau = CGPoint(x: c.minX + (b.x - a.x), y: c.minY + (b.y - a.y))
                guard let valeur = AXValueCreate(.cgPoint, &nouveau), AX.ecrire(el, "AXPosition", valeur) == .success else { return nil }
                return "fenêtre déplacée par l'accessibilité (sans souris)"
            }
            if ["AXApplication", "AXWebArea", "AXScrollArea", "AXList", "AXTable", "AXOutline"].contains(role) { return nil }
            guard let parent = AX.element(AX.lire(el, "AXParent")) else { return nil }
            el = parent
        }
        return nil
    }

    /// Défiler : 1. barre de défilement réglée par l'accessibilité ; 2. molette envoyée à l'appli (ta souris
    /// ne bouge pas) ; 3. vraie souris seulement pour une appli qui ignore les deux.
    func defiler(_ p: CGPoint, dx: Int, dy: Int) throws -> String {
        try verifier()
        guard let pid = pidPour(p) else { throw ErreurMac.refus("aucune appli à cet endroit") }
        let app = AXUIElementCreateApplication(pid)
        if let r = defilerAX(p, dx: dx, dy: dy, app: app) { return r }
        if besoinSourisGlobale(pid) { return try gesteSouris(p, pid: pid) { self.ev.defiler(p, dx: dx, dy: dy, voie: $0) } }
        // (audit 28/12) molette envoyée à l'appli : Firefox l'ignorait sur une page web (zone intérieure),
        // Orso répondait « défilé » sans rien vérifier et l'IA essayait 22 fois autrement (jusqu'à dézoomer).
        // On regarde maintenant si la page a bougé ; sinon, une fois, la vraie molette (souris remise en place).
        AXUIElementSetMessagingTimeout(app, 1.0)
        let avant = empreinteGlisser(p, p, app: app)
        ev.defilerTrackpad(p, dx: dx, dy: dy, voie: .pid(pid, fenetre: fenetreDe(pid, sous: p)?.numero))   // geste deux doigts (28/12)
        let effet = try attendreEffetGlisser(avant: avant, delai: 0.9, lire: { self.empreinteGlisser(p, p, app: app) },
                                             dormir: { try self.patienter($0) })
        let possible = refusSourisGlobale(permise: sourisGlobalePermise, appliDevant: appliActive()?.pid == pid,
                                          pointVisible: receveur(p)?.pid == pid) == nil
        switch suiteDefilement(effet, vraieSourisPossible: possible) {
        case .fini(let m): return m
        case .vraieSouris:
            _ = try sourisGlobale(p, pid: pid) { v, _ in self.ev.defilerTrackpad(p, dx: dx, dy: dy, voie: v) }
            let apres = try attendreEffetGlisser(avant: avant, delai: 0.9, lire: { self.empreinteGlisser(p, p, app: app) },
                                                 dormir: { try self.patienter($0) })
            return messageDefilementSouris(apres)
        }
    }

    func defilerAX(_ p: CGPoint, dx: Int, dy: Int, app: AXUIElement) -> String? {
        var el = AX.aPosition(p, dans: app)
        for _ in 0..<12 {
            guard let e = el else { return nil }
            if AX.texte(AX.lire(e, "AXRole")) == "AXScrollArea" {
                let vertical = dy != 0
                guard let barre = AX.element(AX.lire(e, vertical ? "AXVerticalScrollBar" : "AXHorizontalScrollBar")),
                      AX.modifiable(barre, "AXValue"), let valeur = AX.nombre(AX.lire(barre, "AXValue"))?.doubleValue,
                      let zone = AX.cadre(e) else { return nil }
                var contenu = 0.0
                for enfant in AX.elements(AX.lire(e, "AXChildren")) where AX.texte(AX.lire(enfant, "AXRole")) != "AXScrollBar" {
                    guard let c = AX.cadre(enfant) else { continue }
                    contenu = max(contenu, vertical ? Double(c.height) : Double(c.width))
                }
                let visible = vertical ? Double(zone.height) : Double(zone.width)
                guard contenu > visible + 1 else { return nil }
                let n = valeurDefilement(valeur, lignes: vertical ? dy : dx, contenu: contenu, visible: visible)
                guard n != valeur, AX.ecrire(barre, "AXValue", NSNumber(value: n)) == .success else { return nil }
                return "par l'accessibilité (sans souris)"
            }
            el = AX.element(AX.lire(e, "AXParent"))
        }
        return nil
    }

    // MARK: - clavier

    /// Clavier vers l'appli visée : envoyé à son pid. Si elle est devant, on attend que l'utilisateur ne tape pas.
    func voieClavier() throws -> (AppliVisee, Evenements.Voie, Bool) {
        guard let a = cible() else { throw ErreurMac.refus("aucune appli ne reçoit le clavier") }
        if priveeAppli(a) { throw ErreurMac.prive }
        let devant = appliActive()?.pid == a.pid
        if devant { try ceder() }
        return (a, .pid(a.pid, fenetre: nil), devant)
    }

    func toucher(_ texte: String, repeter: Int = 1) throws -> String {
        let c = try combinaison(texte)
        if case .media? = c.touche { try ev.combinaison(c, voie: .global); return "touche \(texte)" }
        let (a, voie, _) = try voieClavier()
        for _ in 0..<min(max(repeter, 1), 100) {
            try verifier()
            try ev.combinaison(c, voie: voie)
            Thread.sleep(forTimeInterval: 0.02)
        }
        return "touche \(texte) envoyée à \(a.nom)"
    }

    /// Champ qui a le curseur de saisie dans l'appli, ou nil.
    func champActif(_ a: AppliVisee) -> AXUIElement? { AX.element(AX.lire(a.el, "AXFocusedUIElement")) }

    func ecrire(_ texte: String) throws -> String {
        let (a, voie, devant) = try voieClavier()
        let champ = champActif(a)
        if let ch = champ, AX.texte(AX.lire(ch, "AXRole")) == "AXSecureTextField" || AX.texte(AX.lire(ch, "AXSubrole")) == "AXSecureTextField" {
            throw ErreurMac.refus("champ de mot de passe : seul l'utilisateur le remplit")
        }
        if !devant, let ch = champ, try inserer(texte, dans: ch, voie: voie) { return "écrit dans \(a.nom) (accessibilité)" }
        try ev.ecrire(texte, voie: voie, continuer: verifier)
        return "écrit dans \(a.nom)"
    }

    /// Écriture sans clavier, pour une appli en arrière-plan : insère au curseur (AXSelectedText) ou
    /// ajoute à la valeur (AXValue). Entrée et Tab partent en touches. Faux si le champ ne s'y prête pas.
    func inserer(_ texte: String, dans ch: AXUIElement, voie: Evenements.Voie) throws -> Bool {
        let selection = AX.modifiable(ch, "AXSelectedText"), valeur = AX.modifiable(ch, "AXValue")
        guard selection || valeur else { return false }
        var morceau = ""
        func vider() throws {
            guard !morceau.isEmpty else { return }
            let ok: Bool
            if selection { ok = AX.ecrire(ch, "AXSelectedText", morceau as CFString) == .success }
            else { ok = AX.ecrire(ch, "AXValue", ((AX.texte(AX.lire(ch, "AXValue")) ?? "") + morceau) as CFString) == .success }
            if !ok { throw ErreurMac.refus("l'appli a refusé le texte : relis l'écran avant de recommencer") }
            morceau = ""
        }
        for c in texte.replacingOccurrences(of: "\r\n", with: "\n") {
            try verifier()
            if c == "\n" || c == "\r" || c == "\t" {
                try vider()
                try ev.combinaison(try combinaison(c == "\t" ? "tab" : "return"), voie: voie)
            } else { morceau.append(c) }
        }
        try vider()
        return true
    }

    // MARK: - Mains

    public func agir(_ action: ActionMac) async throws -> String {
        try verifier()
        defer { derniereAction = maintenant() }
        switch action {
        case .attendre(let s):
            try await surFile { try self.patienter(s) }
            return "OK"
        case .clic(let p, let bouton, let fois, let touches):
            let pt = try await surFile { try self.pointAutorise(p) }
            await curseur(pt)
            await onde(fois)
            return try await surFile { try self.cliquer(pt, bouton: bouton, fois: fois, touches: touches) }
        case .survoler(let p):
            let pt = try await surFile { try self.pointAutorise(p) }
            await curseur(pt)
            return try await surFile { try self.gesteSouris(pt, pid: nil) { self.ev.survoler(pt, voie: $0) } }
        case .glisser(let de, let vers, let souris):
            let (a, b) = try await surFile { (try self.pointAutorise(de), try self.pointAutorise(vers)) }
            await curseur(a)
            async let suivre: Void = curseur(b, nouveau: false)
            let r = try await surFile { try self.glisser(a, b, souris: souris) }
            await suivre
            return "glisser " + r
        case .defiler(let p, let dx, let dy):
            let pt: CGPoint = try await surFile {
                if let p { return try self.pointAutorise(p) }
                if let a = self.cible(), let f = fenetrePrincipale(a.el), let c = AX.cadre(f) { return CGPoint(x: c.midX, y: c.midY) }
                let b = self.ecranVise().1
                return CGPoint(x: b.midX, y: b.midY)
            }
            await curseur(pt)
            return try await surFile { decrire(action) + " " + (try self.defiler(pt, dx: dx, dy: dy)) }
        case .ecrire(let t):
            return try await surFile { try self.ecrire(t) }
        case .touches(let t):
            return try await surFile { try self.toucher(t) }
        }
    }

    public func agirSur(_ etape: EtapeElement, vue _: VueFenetre) async throws -> String {
        try EcranMac.verifierEtapes([etape])
        defer { derniereAction = maintenant() }
        let texte = etape.texte ?? ""
        switch etape.action {
        case "attendre":
            try await surFile { try self.patienter(min(Double(texte.replacingOccurrences(of: ",", with: ".")) ?? 1, 10)) }
            return "OK"
        case "defiler":
            let haut = ["haut", "up", "vers le haut"].contains(simple(texte))
            return try await agir(.defiler(nil, dx: 0, dy: haut ? 8 : -8))
        case "touche":
            return try await agir(.touches(texte))
        default:
            let (n, _) = try await surFile { try self.vue.retrouver(etape.ref) }
            if n.brut.l >= 3 && n.brut.h >= 3 { await curseur(CGPoint(x: n.cx, y: n.cy)) }
            if ["clic", "double_clic", "menu"].contains(etape.action) { await onde(etape.action == "double_clic" ? 2 : 1) }
            return try await surFile { try self.agirNoeud(n, etape.action, texte) }
        }
    }

    /// Agit sur un élément lu en texte : par l'accessibilité d'abord, la souris (envoyée à l'appli) en dernier recours.
    func agirNoeud(_ n: NoeudMac, _ action: String, _ texte: String) throws -> String {
        try verifier()
        guard let a = cible() else { throw ErreurMac.refus("aucune appli visée") }
        if priveeAppli(a) { throw ErreurMac.prive }
        var el: AXUIElement?
        if let o = n.brut.el, CFGetTypeID(o) == AXUIElementGetTypeID() { el = (o as! AXUIElement) }
        let nom = String(n.nom.prefix(60))

        /// Repli souris : seulement sur un élément visible, réellement à cet endroit dans son appli.
        func viser() throws -> CGPoint {
            guard n.brut.l >= 3 && n.brut.h >= 3 else {
                throw ErreurMac.refus("élément sans position à l'écran (menu fermé ou caché) : ouvre-le d'abord")
            }
            var p = CGPoint(x: n.cx, y: n.cy)
            func visible() -> Bool {
                CaptureEcran.ecrans().contains(where: { $0.1.contains(p) }) && (el.map { sousLePoint($0, p, dans: a.el) } ?? true)
            }
            if !visible(), let e = el, AX.actions(e).contains("AXScrollToVisible"), (try? presserOuRien(e, "AXScrollToVisible")) == true {
                Thread.sleep(forTimeInterval: 0.25)           // la page a défilé jusqu'à l'élément, sans souris
                if let c = AX.cadre(e) { p = CGPoint(x: c.midX, y: c.midY) }
            }
            guard CaptureEcran.ecrans().contains(where: { $0.1.contains(p) }) else {
                throw ErreurMac.refus("élément hors de l'écran : fais défiler pour l'afficher, puis relis")
            }
            if let e = el, !sousLePoint(e, p, dans: a.el) {
                throw ErreurMac.refus("élément caché par autre chose ou défilé hors de vue : fais défiler, puis relis")
            }
            return p
        }
        func souris(_ bouton: String, _ fois: Int) throws -> String {
            let p = try viser()
            return try gesteSouris(p, pid: a.pid) { self.ev.cliquer(p, bouton: bouton, fois: fois, voie: $0) }
        }

        switch action {
        case "clic":
            if try presserOuRien(el, "AXPress") { return "clic sur « \(nom) » (accessibilité)" }
            return "clic sur « \(nom) » " + (try souris("left", 1))
        case "double_clic":
            if let e = el, AX.actions(e).contains("AXOpen"), try presserOuRien(e, "AXOpen") { return "ouvert « \(nom) » (accessibilité)" }
            return "double-clic sur « \(nom) » " + (try souris("left", 2))
        case "menu":
            if try presserOuRien(el, "AXShowMenu") { return "menu de « \(nom) » (accessibilité)" }
            return "menu de « \(nom) » " + (try souris("right", 1))
        case "augmenter", "diminuer":
            if try presserOuRien(el, action == "augmenter" ? "AXIncrement" : "AXDecrement") { return "\(action) « \(nom) »" }
            throw ErreurMac.refus("« \(nom) » ne se règle pas ainsi : utilise un clic ou une touche")
        case "valider":
            if try presserOuRien(el, "AXConfirm") { return "validé « \(nom) »" }
            if try presserOuRien(el, "AXPress") { return "validé « \(nom) »" }
            throw ErreurMac.refus("« \(nom) » ne se valide pas ainsi : utilise la touche Entrée")
        case "choisir":
            return try choisir(texte, dans: el, nom: nom, a: a)
        case "ecrire", "remplacer":
            if n.brut.secret { throw ErreurMac.refus("champ de mot de passe : seul l'utilisateur le remplit") }
            let devant = appliActive()?.pid == a.pid
            if devant { try ceder() }
            if !focaliser(el) { _ = try souris("left", 1) }
            Thread.sleep(forTimeInterval: 0.12)
            let voie = Evenements.Voie.pid(a.pid, fenetre: nil)
            if !devant, let e = el {
                // en arrière-plan : par l'accessibilité, sans clavier
                if action == "remplacer", AX.modifiable(e, "AXValue"), AX.ecrire(e, "AXValue", texte as CFString) == .success {
                    return "remplacé « \(nom) » (accessibilité)"
                }
                if action == "ecrire", try inserer(texte, dans: e, voie: voie) { return "écrit dans « \(nom) » (accessibilité)" }
            }
            if action == "remplacer" {
                try ev.combinaison(try combinaison("cmd+a"), voie: voie)
                Thread.sleep(forTimeInterval: 0.05)
            }
            try ev.ecrire(texte, voie: voie, continuer: verifier)
            return (action == "remplacer" ? "remplacé" : "écrit dans") + " « \(nom) »"
        default:
            throw ErreurMac.refus("action inconnue : \(action)")
        }
    }

    /// Liste déroulante : l'ouvre (AXPress) puis choisit l'option la plus ressemblante (AXPress).
    func choisir(_ texte: String, dans el: AXUIElement?, nom: String, a: AppliVisee) throws -> String {
        guard let e = el else { throw ErreurMac.refus("liste introuvable : relis l'écran") }
        if AX.texte(AX.lire(e, "AXRole")) == "AXComboBox", AX.modifiable(e, "AXValue"),
           AX.ecrire(e, "AXValue", texte as CFString) == .success {
            return "« \(texte) » choisi dans « \(nom) »"
        }
        guard try presserOuRien(e, "AXPress") else { throw ErreurMac.refus("« \(nom) » ne s'ouvre pas : clique dessus puis relis") }
        Thread.sleep(forTimeInterval: 0.3)
        var options: [AXUIElement] = []
        var file = AX.elements(AX.lire(e, "AXChildren"))
        while let x = file.popLast(), options.count < 300 {
            if AX.texte(AX.lire(x, "AXRole")) == "AXMenuItem" { options.append(x) }
            file.append(contentsOf: AX.elements(AX.lire(x, "AXChildren")))
        }
        let cible = simple(texte)
        let notes = options.map { o -> (Double, AXUIElement) in
            (ressemblanceBouton(cible, simple(AX.nettoyer(AX.texte(AX.lire(o, "AXTitle"))))), o)
        }.filter { $0.0 > 0 }
        guard let mieux = notes.max(by: { $0.0 < $1.0 }) else {
            _ = try? ev.combinaison(try combinaison("escape"), voie: .pid(a.pid, fenetre: nil))
            throw ErreurMac.refus("aucune option « \(texte) » dans « \(nom) » : relis l'écran pour voir les choix")
        }
        if notes.filter({ $0.0 == mieux.0 }).count > 1 {
            _ = try? ev.combinaison(try combinaison("escape"), voie: .pid(a.pid, fenetre: nil))
            throw ErreurMac.refus("plusieurs options « \(texte) » dans « \(nom) » : sois plus précis")
        }
        guard try presserOuRien(mieux.1, "AXPress") else { throw ErreurMac.refus("l'option ne répond pas : relis l'écran") }
        return "« \(texte) » choisi dans « \(nom) »"
    }

    // MARK: - applis

    public func ouvrir(_ cibleTexte: String) async throws -> String {
        try await surFile { try self.ouvrirSync(cibleTexte) }
    }

    func ouvrirSync(_ cibleTexte: String) throws -> String {
        try verifier()
        defer { derniereAction = maintenant() }
        let avantApps = Applis.ouvertes()
        let fond = discret()
        let maison = Applis.maison
        guard let c = classerCible(cibleTexte, maison: maison, appliExiste: { appliProche($0, choix: self.installees()) != nil }) else {
            throw ErreurMac.refus("donne un nom d'application, une adresse de site ou un chemin de ton dossier personnel")
        }
        var nom = cibleTexte, pid: pid_t?
        switch c {
        case .fichier(let chemin):
            guard let ok = cheminAutorise(chemin, maison: maison, existe: { FileManager.default.fileExists(atPath: $0) }) else {
                throw ErreurMac.refus("chemin refusé : seulement un document ou un dossier existant de ton dossier personnel")
            }
            try Applis.ouvrir([ok], arrierePlan: fond)
            pid = pidPour(URL(fileURLWithPath: ok))
        case .url(let u):
            try Applis.ouvrir([u], arrierePlan: fond)
            pid = URL(string: u).flatMap(pidPour)
        case .appli(let n):
            nom = n
            let avant = appliActive()?.pid
            do { try Applis.ouvrir(["-a", n], arrierePlan: fond) } catch {
                if let chemin = Applis.parNomAffiche(n) {           // nom français : « Réglages Système »
                    try Applis.ouvrir([chemin], arrierePlan: fond)
                    nom = ((chemin as NSString).lastPathComponent as NSString).deletingPathExtension
                } else if let proche = appliProche(n, choix: installees()) {    // mal entendu : « sa farée »
                    try Applis.ouvrir(["-a", proche], arrierePlan: fond)
                    nom = proche
                } else { throw error }
            }
            pid = try Applis.attendre(nom, avant: avant, devant: !fond, verifier: verifier)
        }
        Thread.sleep(forTimeInterval: 0.8)
        for (bid, n) in Applis.ouvertes() where avantApps[bid] == nil { lancees[bid] = n }
        if pid == nil && !fond { pid = appliActive()?.pid }
        ciblePid = pid
        return "Ouvert : \(nom)" + (fond ? " en arrière-plan (ta fenêtre plein écran reste devant ; je travaille dedans sans la montrer)" : "")
    }

    /// Le pid de l'appli qui ouvre cette adresse ou ce fichier (une fois lancée).
    func pidPour(_ url: URL) -> pid_t? {
        guard let appli = NSWorkspace.shared.urlForApplication(toOpen: url),
              let bid = Bundle(url: appli)?.bundleIdentifier else { return nil }
        for _ in 0..<25 {
            if let r = NSRunningApplication.runningApplications(withBundleIdentifier: bid).first { return r.processIdentifier }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return nil
    }

    public func chercher(_ quoi: String) async throws -> [String] {
        try await surFile { Applis.chercher(quoi) }
    }

    public func chercherContenu(_ quoi: String) async throws -> [String] {
        try await surFile { Applis.chercher(quoi, sorte: "contenu") }
    }

    public func ranger(garder: [String]) async throws -> String {
        let g = garder.map(simple)
        let fermees: [String] = try await surFile {
            var f: [String] = []
            for (bid, nom) in self.lancees {
                if g.contains(where: { !$0.isEmpty && (simple(nom).contains($0) || $0.contains(simple(nom))) }) { continue }
                if Applis.quitter(bid) { f.append(nom) }
                self.lancees.removeValue(forKey: bid)
            }
            self.ciblePid = nil
            self.vue.oublier()
            return f
        }
        retirerCurseur()
        return fermees.isEmpty ? "Rien à ranger." : "Fermé : " + fermees.joined(separator: ", ")
    }

    public func arretUrgence() {
        stop = true
        file.async { self.relacher() }
        retirerCurseur()
    }

    /// Nouvelle tâche après un arrêt.
    public func reprendre() { stop = false }

    public func danger(_ action: ActionMac) async -> String? {
        try? await surFile {
            dangerAction(action, nomSousPoint: {
                guard case .clic(let p, _, _, _) = action else { return "" }
                let pt = CGPoint(x: p.x, y: p.y)
                return nomSousMac(pt, dans: self.pidPour(pt).map { AXUIElementCreateApplication($0) })
            }, dialogue: { self.cible().map { dialogueMac($0.el) } ?? false })
        } ?? nil
    }

    /// Ne laisse jamais un bouton de souris enfoncé après une tâche.
    func relacher() {
        if let e = enfonce { ev.relacher(e.0, voie: e.1); enfonce = nil }
    }

    // MARK: - « montre les boutons » et voie rapide sans IA (Siri)

    /// Numérote les éléments visibles de la fenêtre visée, de haut en bas.
    public func lister() async throws -> [ElementNumerote] {
        try await surFile { try self.listerSync() }
    }

    func listerSync() throws -> [ElementNumerote] {
        guard let a = cible() else { return [] }
        if priveeAppli(a) { throw ErreurMac.prive }
        let (_, b) = ecranVise()
        elements = numeroter(elementsMac(a.el), ecran: Rectangle(x: b.minX, y: b.minY, l: b.width, h: b.height))
        elementsLe = maintenant()
        return elements
    }

    func trouver(_ cible: String) throws -> ElementNumerote {
        let c = simple(cible)
        if let n = Int(c) {
            guard let ancien = elements.first(where: { $0.n == n }), maintenant() - elementsLe <= 120 else {
                throw ErreurMac.refus("numéro inconnu ou périmé : redemande « montre les boutons »")
            }
            // l'écran a pu changer depuis : on ne clique que si le même élément est toujours là
            guard let b = retrouverElement(ancien, dans: try listerSync()) else {
                throw ErreurMac.refus("l'écran a changé : redemande « montre les boutons »")
            }
            return b
        }
        for _ in 0..<3 {            // une page peut finir de se charger
            switch choisirParNom(c, dans: try listerSync()) {
            case .un(let e): return e
            case .plusieurs(let ns):
                throw ErreurMac.refus("plusieurs « \(c) » : dis le numéro (\(ns.map(String.init).joined(separator: ", ")))")
            case .aucun: try patienter(0.5)
            }
        }
        throw ErreurMac.refus("aucun bouton de ce nom : essaie « montre les boutons »")
    }

    /// « clique sur Lecture » : lève `.aConfirmer` sur un bouton sensible (Supprimer, Envoyer…).
    public func cliquerNom(_ cible: String) async throws -> ElementNumerote {
        let e = try await surFile { try self.trouver(cible) }
        if sensible(e.nom) { throw ErreurMac.aConfirmer(e.nom) }
        try await cliquerElement(e)
        return e
    }

    /// Après accord : ne clique que si c'est toujours le même bouton, au même endroit.
    public func confirmerClic(_ e: ElementNumerote) async throws {
        let b = try await surFile { () throws -> ElementNumerote in
            guard let b = retrouverElement(e, dans: try self.listerSync()) else {
                throw ErreurMac.refus("l'écran a changé : redemande « montre les boutons »")
            }
            return b
        }
        try await cliquerElement(b)
    }

    func cliquerElement(_ e: ElementNumerote) async throws {
        await curseur(CGPoint(x: e.cx, y: e.cy))
        await onde()
        _ = try await surFile { () throws -> String in
            try self.verifier()
            if let o = e.brut.el, CFGetTypeID(o) == AXUIElementGetTypeID(), try presserOuRien((o as! AXUIElement), "AXPress") { return "" }
            return try self.cliquer(CGPoint(x: e.cx, y: e.cy), bouton: "left", fois: 1, touches: nil)
        }
        derniereAction = maintenant()
    }

    /// Volume du Mac : « + », « - » ou 0…100 (AppleScript du système, sans autre commande).
    public func volume(_ v: String) async throws {
        let cmd: String
        if v == "+" || v == "-" { cmd = "set volume output volume ((output volume of (get volume settings)) \(v) 12)" }
        else if let n = Int(v) { cmd = "set volume output volume \(min(max(n, 0), 100))" }
        else { throw ErreurMac.refus("volume : « + », « - » ou un nombre") }
        _ = try await surFile { Applis.lancer("/usr/bin/osascript", ["-e", cmd], delai: 10) }
    }

    /// Quitte une appli ouverte par son nom (comme cmd+Q ; l'appli demande s'il faut enregistrer).
    public func quitter(_ nom: String) async throws {
        let c = simple(nom)
        let ok: Bool = try await surFile {
            for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
                let n = simple(app.localizedName ?? "")
                let bid = app.bundleIdentifier ?? ""
                if !n.isEmpty && (n == c || n.hasPrefix(c)) && bid != "com.apple.finder" && !bid.hasPrefix("app.orso") {
                    return app.terminate()
                }
            }
            return false
        }
        if !ok { throw ErreurMac.refus("\(nom) n'est pas ouvert") }
    }

    /// Voie rapide (Siri, sans IA) : port de Machine.obeir. `sorte` : clic, elements, texte, touche,
    /// defiler, media, volume, quitter, url, appli.
    public func obeir(_ sorte: String, _ v: String) async throws -> String {
        try verifier()
        switch sorte {
        case "clic": return "clic sur « \(try await cliquerNom(v).nom) »"
        case "elements": return "\(try await lister().count) éléments numérotés"
        case "texte": return try await agir(.ecrire(v))
        case "touche":
            if v.lowercased() == "return", try await surFile({ self.cible().map { dialogueMac($0.el) } ?? false }) {
                throw ErreurMac.aConfirmer("Entrée dans une boîte de dialogue")
            }
            return try await agir(.touches(v))
        case "defiler": return try await agir(.defiler(nil, dx: 0, dy: v == "up" ? 8 : -8))
        case "media": return try await agir(.touches(v))
        case "volume": try await volume(v); return "volume \(v)"
        case "quitter": try await quitter(v); return "\(v) fermé"
        case "url", "appli": return try await ouvrir(v)
        default: throw ErreurMac.refus("ordre inconnu : \(sorte)")
        }
    }

    // MARK: - actions de l'outil « computer » (coordonnées de la dernière capture)

    public enum Resultat: Sendable {
        case texte(String)
        case capture(Capture)
    }

    /// Exécute une action nommée comme l'outil « computer » des agents (left_click, type, key, scroll,
    /// zoom…), avec des coordonnées en pixels de la dernière capture.
    public func executer(_ nom: String, _ p: [String: Any]) async throws -> Resultat {
        try verifier()
        func ecran(_ cle: String) throws -> Point? {
            guard let v = p[cle] as? [Any], v.count == 2,
                  let x = (v[0] as? NSNumber)?.doubleValue, let y = (v[1] as? NSNumber)?.doubleValue else { return nil }
            guard let c = derniereCapture else { throw ErreurMac.refus("regarde l'écran d'abord (aucune capture)") }
            guard x >= 0, y >= 0, x <= Double(c.largeur), y <= Double(c.hauteur) else {
                throw ErreurMac.refus("Coordonnées hors de l'écran (\(c.largeur)x\(c.hauteur)) : \(x), \(y)")
            }
            return c.versEcran(Point(x: x, y: y))
        }
        let texte = p["text"] as? String
        switch nom {
        case "screenshot":
            return .capture(try await capturer(zone: nil))
        case "zoom":
            guard let r = p["region"] as? [Any], r.count == 4, let c = derniereCapture else { throw ErreurMac.refus("Zone de zoom vide") }
            let v = r.compactMap { ($0 as? NSNumber)?.doubleValue }
            guard v.count == 4 else { throw ErreurMac.refus("Zone de zoom vide") }
            let a = c.versEcran(Point(x: min(v[0], v[2]), y: min(v[1], v[3]))), b = c.versEcran(Point(x: max(v[0], v[2]), y: max(v[1], v[3])))
            return .capture(try await capturer(zone: Rectangle(x: a.x, y: a.y, l: b.x - a.x, h: b.y - a.y)))
        case "wait":
            return .texte(try await agir(.attendre((p["duration"] as? NSNumber)?.doubleValue ?? 1)))
        case "cursor_position":
            guard let c = derniereCapture, let i = c.versImage(Point(x: Evenements.positionSouris().x, y: Evenements.positionSouris().y)) else {
                return .texte("X=0,Y=0")
            }
            return .texte("X=\(Int(i.x.rounded())),Y=\(Int(i.y.rounded()))")
        case "mouse_move":
            guard let pt = try ecran("coordinate") else { throw ErreurMac.refus("il faut coordinate") }
            return .texte(try await agir(.survoler(pt)))
        case "left_click", "right_click", "middle_click", "double_click", "triple_click":
            let ici = Evenements.positionSouris()
            let pt = try ecran("coordinate") ?? Point(x: ici.x, y: ici.y)
            let bouton = nom.hasPrefix("right") ? "right" : nom.hasPrefix("middle") ? "middle" : "left"
            return .texte(try await agir(.clic(pt, bouton: bouton, fois: nom == "double_click" ? 2 : nom == "triple_click" ? 3 : 1, touches: texte)))
        case "left_click_drag":
            guard let a = try ecran("start_coordinate"), let b = try ecran("coordinate") else { throw ErreurMac.refus("il faut start_coordinate et coordinate") }
            let souris = (p["souris"] as? Bool) ?? (p["souris"] as? NSNumber)?.boolValue ?? false
            return .texte(try await agir(.glisser(de: a, vers: b, souris: souris)))
        case "left_mouse_down", "left_mouse_up":
            let pos = Evenements.positionSouris()
            return .texte(try await surFile {
                if nom == "left_mouse_down" {
                    guard let pv = self.pidPour(pos) else { throw ErreurMac.refus("aucune appli sous le pointeur") }
                    let voie: Evenements.Voie = .pid(pv, fenetre: fenetreDe(pv, sous: pos)?.numero)
                    self.ev.appuyer(pos, voie: voie)
                    self.enfonce = (pos, voie)
                } else { self.relacher() }
                return "OK"
            })
        case "scroll":
            let n = min(max((p["scroll_amount"] as? NSNumber)?.intValue ?? 3, 0), 50)
            let d: (Int, Int)
            switch p["scroll_direction"] as? String {
            case "up": d = (0, n)
            case "down": d = (0, -n)
            case "left": d = (-n, 0)
            case "right": d = (n, 0)
            default: throw ErreurMac.refus("scroll_direction : up, down, left ou right")
            }
            return .texte(try await agir(.defiler(try ecran("coordinate"), dx: d.0, dy: d.1)))
        case "type":
            guard let t = texte else { throw ErreurMac.refus("il faut text") }
            return .texte(try await agir(.ecrire(t)))
        case "key":
            guard let t = texte else { throw ErreurMac.refus("il faut text") }
            let fois = (p["repeat"] as? NSNumber)?.intValue ?? 1
            return .texte(try await surFile { try self.toucher(t, repeter: fois) })
        case "hold_key":
            guard let t = texte else { throw ErreurMac.refus("il faut text") }
            let duree = min(max((p["duration"] as? NSNumber)?.doubleValue ?? 1, 0), 30)
            return .texte(try await surFile {
                let (_, voie, _) = try self.voieClavier()
                try self.ev.combinaison(try combinaison(t), voie: voie, tenir: duree)
                return "OK"
            })
        default:
            throw ErreurMac.refus("Action inconnue : \(nom)")
        }
    }
}

extension Evenements.Voie {
    var estPid: Bool { if case .pid = self { return true } else { return false } }
}
#endif
