import XCTest
@testable import OrsoMoteur

// Temps réel et anticipation (Agent/TempsReel.swift) : attendre_changement sur un faux écran qui change après N
// lectures, référence = dernière image vue, arrêt et précision, fenêtre en texte, suites préparées ; mode rapide (choix
// par intention, outil, repli, routeur, arguments de Claude Code) ; préchauffage ; anticipation silencieuse ; mesures.

// MARK: - faux

/// Faux écran : l'empreinte vaut `etat` partout ; `programmer` le fait changer à la n-ième lecture suivante.
/// Les captures portent l'état dans leur JPEG (3e octet) et leur empreinte, comme sur le Mac.
final class EcranMobile: Mains, @unchecked Sendable {
    private let v = NSLock()
    private var _etat: UInt8 = 10
    private var plan: [(lecture: Int, etat: UInt8)] = []
    private var planVue: [(lecture: Int, vue: VueFenetre)] = []
    private var _vue = VueFenetre(appli: "Safari", bundle: "com.apple.Safari", titre: "Accueil", elements: FENETRE, pauvre: false, privee: false)
    private(set) var lectures = 0
    private(set) var lecturesFenetre = 0
    private(set) var zones: [Rectangle?] = []
    private(set) var actions: [ActionMac] = []
    var etat: UInt8 {
        get { v.withLock { _etat } }
        set { v.withLock { _etat = newValue } }
    }
    func programmer(_ p: [(Int, UInt8)]) { v.withLock { plan = p.map { (lectures + $0.0, $0.1) } } }
    func programmerVue(apres n: Int, _ vue: VueFenetre) { v.withLock { planVue = [(lecturesFenetre + n, vue)] } }
    func empreinte(zone: Rectangle?) async throws -> [UInt8] {
        v.withLock {
            lectures += 1
            for p in plan where p.lecture == lectures { _etat = p.etat }
            return [UInt8](repeating: _etat, count: 16000)
        }
    }
    private func image(_ zone: Rectangle?) -> Capture {
        v.withLock {
            zones.append(zone)
            let e = [UInt8](repeating: _etat, count: 16000)
            guard let z = zone else {
                return Capture(jpeg: Data([0xFF, 0xD8, _etat]), largeur: 1280, hauteur: 800, echelle: 1, origine: Point(x: 0, y: 0), empreinte: e)
            }
            return Capture(jpeg: Data([0xFF, 0xD8, _etat]), largeur: Int(z.l * 2), hauteur: Int(z.h * 2), echelle: 0.5,
                           origine: Point(x: z.x, y: z.y), empreinte: e)
        }
    }
    func capturer(zone: Rectangle?) async throws -> Capture { image(nil) }
    func capturerZone(_ zone: Rectangle) async throws -> Capture { image(zone) }
    func capturerStable(zone: Rectangle?) async throws -> Capture { image(zone) }
    func lireFenetre() async throws -> VueFenetre {
        v.withLock {
            lecturesFenetre += 1
            for p in planVue where p.lecture == lecturesFenetre { _vue = p.vue }
            return _vue
        }
    }
    func agir(_ action: ActionMac) async throws -> String { v.withLock { actions.append(action) }; return "OK" }
    func agirSur(_ etape: EtapeElement, vue: VueFenetre) async throws -> String { "OK" }
    func ouvrir(_ cible: String) async throws -> String { "OK" }
    func chercher(_ quoi: String) async throws -> [String] { [] }
    func ranger(garder: [String]) async throws -> String { "Rien à ranger." }
    var utilisateurActif: Bool { false }
    func arretUrgence() {}
}

/// Source avec un jumeau rapide (comme le routeur pour Claude Code).
final class FausseSourceRapide: SourceCerveaux, @unchecked Sendable {
    let principal: Cerveau
    var rapide: Cerveau?
    private(set) var demandesRapide = 0
    init(_ principal: Cerveau, rapide: Cerveau?) { self.principal = principal; self.rapide = rapide }
    func cerveauPour(tache: String) async -> Cerveau? { principal }
    func cerveauRapide(pour p: Cerveau) async -> Cerveau? {
        demandesRapide += 1
        return p.identifiant == principal.identifiant ? rapide : nil
    }
}

/// Cerveau qui sait se préchauffer (compte les préchauffages).
final class CerveauChaud: Cerveau, CerveauPrechauffable, @unchecked Sendable {
    let identifiant: String, nomAffiche: String
    let fournisseurDistant: String? = "anthropic"
    let prend_images = true
    private let v = NSLock()
    private var _chauffes = 0
    var chauffes: Int { v.withLock { _chauffes } }
    init(_ id: String) { identifiant = id; nomAffiche = id }
    func prechauffer() async { v.withLock { _chauffes += 1 } }
    func disponible() async -> Bool { true }
    func tour(_ message: [Bloc], outils: Outils, surTexte: @escaping @Sendable (String) -> Void) async throws -> String { "ok" }
    func preciser(_ texte: String) async {}
    func interrompre() async {}
    func fermer() async {}
}

final class BoiteListe: @unchecked Sendable {
    private let v = NSLock()
    private var x: [String] = []
    func ajouter(_ s: String) { v.withLock { x.append(s) } }
    var valeurs: [String] { v.withLock { x } }
}

func blocsAppel(_ o: Outils, _ nom: String, _ args: [String: Any]) async throws -> [Bloc] {
    try await o.appeler(nom, argumentsJSON: String(decoding: try JSONSerialization.data(withJSONObject: args), as: UTF8.self))
}

func octetImage(_ b: [Bloc]) -> UInt8? {
    for x in b { if case .image(let d) = x, d.count >= 3 { return d[2] } }
    return nil
}

func lireJournal(_ dossier: URL) -> String {
    (try? String(contentsOf: dossier.appendingPathComponent("journal.log"), encoding: .utf8)) ?? ""
}

/// Un Pilote prêt pour les essais temps réel.
func piloteTR(mains: Mains = EcranMobile(), source: SourceCerveaux, horloge h: Horloge = Horloge(), rythme: Double = 0.001,
              dossier: URL = dossierTemporaire("temps-reel"), voyant: FauxVoyant = FauxVoyant()) async -> Pilote {
    let p = Pilote(mains: mains, voyant: voyant, systeme: FauxSysteme(), cerveaux: source, dossier: dossier, maison: dossier,
                   executeur: FauxExecuteur(), horloge: { h.t })
    p.politique.choisirMode(.cloudAutorise)
    p.politique.autoriserCaptures("anthropic", true)
    await p.regler(rythme: rythme, patience: 5)
    await p.demarrer()
    return p
}

// MARK: - attendre_changement

final class AttendreChangementTests: XCTestCase {
    func testSuiviChangementPuisStabilite() {
        var s = SuiviChangement(reference: [UInt8](repeating: 10, count: 1000), seuilPourcent: 0.5, stableApres: 0.25)
        XCTAssertEqual(s.seuil, 5)
        var bruit = [UInt8](repeating: 10, count: 1000)
        for i in 0..<5 { bruit[i] = 200 }                                   // 0,5 % : un curseur qui clignote
        XCTAssertEqual(s.lire(bruit, a: 0.1), .attend)
        XCTAssertEqual(s.lire([UInt8](repeating: 120, count: 1000), a: 0.2), .change)
        XCTAssertEqual(s.lire([UInt8](repeating: 200, count: 1000), a: 0.3), .stabilise)      // animation
        XCTAssertEqual(s.lire([UInt8](repeating: 200, count: 1000), a: 0.4), .stabilise)
        XCTAssertEqual(s.lire([UInt8](repeating: 200, count: 1000), a: 0.5), .stabilise)      // 2 lectures, 0,2 s
        XCTAssertEqual(s.lire([UInt8](repeating: 200, count: 1000), a: 0.6), .fini)           // 0,3 s sans bouger
        XCTAssertEqual(s.detecte, 0.2)
        XCTAssertEqual(s.part, 1)
    }

    /// Le plateau change après 2 lectures (animation sur 2 lectures) : rendu une fois stable, avec ses suites préparées ;
    /// le coup joué 3 s après le changement vu donne `latence_coup` et le résumé du journal.
    func testFauxEcranQuiChangeApresNLecturesEtLatenceDuCoup() async throws {
        let ecran = EcranMobile()
        let h = Horloge()
        let c = FauxCerveau()
        let retour = BoiteListe()
        c.script = { _, o in
            _ = try await appel(o, "voir", [:])
            _ = try await appel(o, "voir", ["zone": [100, 200, 500, 600]])         // le cerveau voit l'état 10
            ecran.programmer([(2, 120), (3, 200)])                                   // l'adversaire joue (animation)
            let b = try await blocsAppel(o, "attendre_changement", ["prevu": "si Cf6 : Cc3 ; si e5 : Cf3"])
            retour.ajouter(texteDesBlocs(b))
            retour.ajouter(String(octetImage(b) ?? 0))
            h.avancer(3)                                                              // le cerveau réfléchit 3 s
            _ = try await appel(o, "agir", ["actions": [["nom": "left_click", "coordinate": [10, 10]], ["nom": "left_click", "coordinate": [30, 50]]]])
            return "Joué."
        }
        let dossier = dossierTemporaire("coup")
        let p = await piloteTR(mains: ecran, source: FausseSource(c), horloge: h, dossier: dossier)
        await p.instruction("joue contre l'ordinateur")
        await p.attendreRepos()
        let t = try XCTUnwrap(retour.valeurs.first)
        XCTAssertTrue(t.hasPrefix("Changé (100.0 % de la zone)"), t)
        XCTAssertTrue(t.contains("Tes suites préparées : si Cf6 : Cc3 ; si e5 : Cf3"), t)
        XCTAssertEqual(retour.valeurs[1], "200", "l'image rendue est l'état final, après l'animation")
        XCTAssertEqual(ecran.zones.last ?? nil, Rectangle(x: 100, y: 200, l: 400, h: 400), "la zone suivie, pas l'écran entier")
        XCTAssertLessThan(ecran.lectures, 12)
        let clics = ecran.actions.compactMap { a -> Point? in if case .clic(let q, _, _, _) = a { return q }; return nil }
        XCTAssertEqual(clics, [Point(x: 105, y: 205), Point(x: 115, y: 225)], "coordonnées de l'image rendue par l'attente")
        let coups = p.irritants.lire().filter { $0["type"] as? String == "latence_coup" }.compactMap { $0["detail"] as? String }
        XCTAssertTrue(coups.contains { $0.hasPrefix("3.0 s entre le changement vu et l'action suivante") }, "\(coups)")
        XCTAssertTrue(coups.contains { $0.contains("résumé de la tâche") }, "\(coups)")
        XCTAssertTrue(lireJournal(dossier).contains("latence_coup : 1 coup(s), moyenne 3.0 s, max 3.0 s"), lireJournal(dossier))
    }

    /// L'adversaire a joué pendant que le cerveau réfléchissait (avant l'appel) : rendu tout de suite, jamais raté.
    func testChangementAvantLAppelRenduToutDeSuite() async throws {
        let ecran = EcranMobile()
        let c = FauxCerveau()
        let retour = BoiteListe()
        c.script = { _, o in
            _ = try await appel(o, "voir", [:])
            _ = try await appel(o, "voir", ["zone": [0, 0, 400, 400]])
            ecran.etat = 90                                                           // déjà joué
            let debut = Date()
            let r = try await appel(o, "attendre_changement", ["delai_max_s": 120])
            retour.ajouter(r)
            retour.ajouter(String(Date().timeIntervalSince(debut)))
            return "ok"
        }
        let p = await piloteTR(mains: ecran, source: FausseSource(c), rythme: 0.05)   // 120 s d'attente = 6 s réelles
        await p.instruction("joue")
        await p.attendreRepos()
        XCTAssertTrue(retour.valeurs.first?.hasPrefix("Changé") ?? false, "\(retour.valeurs)")
        XCTAssertLessThan(Double(retour.valeurs[1]) ?? 99, 2.0)
    }

    func testRienNaChangeDansLeDelai() async throws {
        let ecran = EcranMobile()
        let c = FauxCerveau()
        let retour = BoiteListe()
        c.script = { _, o in
            let b = try await blocsAppel(o, "attendre_changement", ["delai_max_s": 1, "seuil": 2])
            retour.ajouter(texteDesBlocs(b))
            retour.ajouter(String(octetImage(b) ?? 0))
            return "ok"
        }
        let p = await piloteTR(mains: ecran, source: FausseSource(c))
        await p.instruction("attends que la page charge")
        await p.attendreRepos()
        XCTAssertEqual(retour.valeurs.first, "Rien n'a changé en 1 s : voici l'écran tel qu'il est.")
        XCTAssertEqual(retour.valeurs[1], "10", "l'image est rendue quand même")
        XCTAssertGreaterThanOrEqual(ecran.lectures, 2)
    }

    func testStopInterromptLAttente() async throws {
        let ecran = EcranMobile()
        let c = FauxCerveau()
        let retour = BoiteListe()
        c.script = { _, o in
            do { _ = try await appel(o, "attendre_changement", ["delai_max_s": 120]) } catch { retour.ajouter("\(error)") }
            return "fini"
        }
        let p = await piloteTR(mains: ecran, source: FausseSource(c), rythme: 0.05)    // 120 s = 6 s réelles
        let debut = Date()
        await p.instruction("attends le coup adverse")
        try await Task.sleep(nanoseconds: 300_000_000)
        await p.arreter()
        await p.attendreRepos()
        XCTAssertLessThan(Date().timeIntervalSince(debut), 3)
        XCTAssertTrue(retour.valeurs.first?.contains("Arrêté par l'utilisateur") ?? false, "\(retour.valeurs)")
    }

    func testUnePrecisionInterromptLAttente() async throws {
        let ecran = EcranMobile()
        let c = FauxCerveau()
        let retour = BoiteListe()
        c.script = { _, o in
            retour.ajouter(try await appel(o, "attendre_changement", ["delai_max_s": 120]))
            return "fini"
        }
        let p = await piloteTR(mains: ecran, source: FausseSource(c), rythme: 0.05)
        await p.instruction("attends que l'adversaire joue")
        try await Task.sleep(nanoseconds: 300_000_000)
        await p.instruction("finalement prends les noirs")
        await p.attendreRepos()
        let t = try XCTUnwrap(retour.valeurs.first)
        XCTAssertTrue(t.hasPrefix("Attente interrompue : l'utilisateur vient de préciser"), t)
        XCTAssertTrue(t.contains("[Précision de l'utilisateur] finalement prends les noirs"), t)
    }

    /// Une page qui charge : la fenêtre rendue en texte dès qu'elle a changé et ne bouge plus.
    func testFenetreEnTexteQuandLaPageCharge() async throws {
        let ecran = EcranMobile()
        let c = FauxCerveau()
        let retour = BoiteListe()
        let chargee = VueFenetre(appli: "Safari", bundle: "com.apple.Safari", titre: "Accueil",
                                 elements: FENETRE + [element(13, "AXStaticText", "Résultats de la recherche", y: 370)], pauvre: false, privee: false)
        c.script = { _, o in
            _ = try await appel(o, "regarder", [:])
            ecran.programmerVue(apres: 3, chargee)
            retour.ajouter(try await appel(o, "attendre_changement", ["quoi": "fenetre", "prevu": "si résultats : ouvre le premier"]))
            return "ok"
        }
        let p = await piloteTR(mains: ecran, source: FausseSource(c))
        await p.instruction("cherche les horaires et attends la page")
        await p.attendreRepos()
        let t = try XCTUnwrap(retour.valeurs.first)
        XCTAssertTrue(t.hasPrefix("La fenêtre a changé :"), t)
        XCTAssertTrue(t.contains("Résultats de la recherche"), t)
        XCTAssertTrue(t.contains("Tes suites préparées : si résultats : ouvre le premier"), t)
        XCTAssertEqual(ecran.lectures, 0, "aucune capture d'écran pour la fenêtre en texte")
    }

    func testConsignesEtOutils() throws {
        let t = Consignes.texte(mode: "cloud autorisé", cerveau: "Claude Code (Anthropic)")
        for attendu in ["Anticipe, dans toutes les tâches", "exécute-la en lots", "`attendre_changement`, jamais `voir`, `regarder` ou `wait` répétés",
                        "mets-les dans `prevu`", "appelle `mode_rapide` (actif true)", "Anticipe 3 ou 4 coups", "Vise moins de 2 s",
                        "clic sur la case de départ puis clic sur la case d'arrivée, jamais glisser"] {
            XCTAssertTrue(t.contains(attendu), attendu)
        }
        XCTAssertFalse(t.contains("puis un `wait` d'une seconde"))
        XCTAssertTrue(Consignes.texte(mode: "x", cerveau: "Claude Code rapide (Anthropic)").contains("Tu es le cerveau rapide d'Orso"))
        XCTAssertTrue(Consignes.texte(mode: "x", cerveau: "Codex (OpenAI)").contains("n'appelle pas `mode_rapide`"))
        let a = try XCTUnwrap(Consignes.outils.first { $0.nom == "attendre_changement" })
        for cle in ["\"zone\"", "\"delai_max_s\"", "\"seuil\"", "\"prevu\"", "\"quoi\"", "fenetre"] { XCTAssertTrue(a.schemaJSON.contains(cle), cle) }
        XCTAssertEqual(Consignes.requis["mode_rapide"], ["actif"])
        for nom in ["agir", "agir_sur", "ouvrir", "terminal"] {
            XCTAssertTrue(Consignes.outils.first { $0.nom == nom }!.schemaJSON.contains("\"prevu\""), nom)
        }
    }
}

// MARK: - mode rapide

final class ModeRapideTests: XCTestCase {
    func testIntention() {
        for oui in ["fais une partie d'échecs contre l'ordinateur", "joue vite", "teste mes réflexes", "on fait un jeu ?",
                    "lance une partie de dames", "joue une partie", "joue aux échecs sur lichess"] {
            XCTAssertTrue(Pilote.intentionRapide(oui), oui)
        }
        // « vite » ou « rapide » seuls ne font pas un jeu (relecture du 23/12)
        for non in ["joue la musique", "mets une vidéo de chats", "relis une partie du texte", "ouvre mes mails",
                    "joue-moi une chanson de Daft Punk", "analyse ce jeu de données", "résume la page", "réponds rapidement",
                    "réponds vite", "ouvre Safari rapidement", "vite, mets la météo", "fais ça en mode rapide"] {
            XCTAssertFalse(Pilote.intentionRapide(non), non)
        }
        XCTAssertTrue(Pilote.suiteRapide("encore une"))
        XCTAssertTrue(Pilote.suiteRapide("rejoue"))
        XCTAssertTrue(Pilote.suiteRapide("plus vite"))
        XCTAssertFalse(Pilote.suiteRapide("pourquoi ce coup ?"))
        XCTAssertFalse(Pilote.suiteRapide("ouvre mes mails"))
    }

    /// Par l'intention : le cerveau rapide mène la partie (le principal ne démarre même pas) ; « encore une » reste
    /// rapide ; une autre demande revient au principal.
    func testChoixParIntention() async {
        let principal = FauxCerveau("claude-code")
        let rapide = FauxCerveau("claude-code-rapide")
        let p = await piloteTR(source: FausseSourceRapide(principal, rapide: rapide))
        await p.instruction("fais une partie d'échecs contre l'ordinateur")
        await p.attendreRepos()
        XCTAssertEqual(rapide.tours, 1)
        XCTAssertEqual(principal.tours, 0, "le principal n'est même pas sollicité")
        XCTAssertTrue(texteDesBlocs(rapide.messages[0]).contains("[Mode rapide] Tu es le cerveau rapide d'Orso"))
        await p.instruction("encore une")
        await p.attendreRepos()
        XCTAssertEqual(rapide.tours, 2)
        await p.instruction("résume la page")
        await p.attendreRepos()
        XCTAssertEqual(principal.tours, 1)
        XCTAssertEqual(rapide.tours, 2)
        XCTAssertFalse(texteDesBlocs(principal.messages[0]).contains("[Mode rapide]"))
        XCTAssertEqual(rapide.fermetures, 0, "gardé chaud pour la conversation")
        await p.fermerConversation()
        XCTAssertEqual(rapide.fermetures, 1)
    }

    /// Par l'outil : le principal passe la main, le cerveau rapide finit (sa réponse est la seule montrée), et inversement.
    func testOutilModeRapidePasseLaMain() async {
        let principal = FauxCerveau("claude-code")
        let rapide = FauxCerveau("claude-code-rapide")
        principal.script = { m, o in
            if texteDesBlocs(m).contains("[Retour du cerveau rapide]") { return "Tu as gagné en 12 coups." }
            _ = try await appel(o, "mode_rapide", ["actif": true])
            return "Je m'en occupe."
        }
        rapide.script = { _, o in
            _ = try await appel(o, "regarder", [:])
            _ = try await appel(o, "mode_rapide", ["actif": false])
            return "Partie finie."
        }
        let voyant = FauxVoyant()
        let p = await piloteTR(source: FausseSourceRapide(principal, rapide: rapide), voyant: voyant)
        await p.instruction("lance lichess et occupe-toi du reste")
        await p.attendreRepos()
        XCTAssertEqual(principal.tours, 2)
        XCTAssertEqual(rapide.tours, 1)
        XCTAssertTrue(texteDesBlocs(rapide.messages[0]).contains("Le cerveau principal te passe la main"))
        XCTAssertTrue(texteDesBlocs(principal.messages[1]).contains("[Retour du cerveau rapide] Il a fini sa part (« Partie finie. »)"))
        XCTAssertTrue(voyant.annonces.contains(.reponse("Tu as gagné en 12 coups.")))
        XCTAssertFalse(voyant.annonces.contains(.reponse("Je m'en occupe.")))
    }

    /// Le cerveau rapide ne démarre pas : le principal fait la même demande, et plus de mode rapide dans la conversation.
    func testRepliSurLePrincipal() async {
        let principal = FauxCerveau("claude-code")
        let panne = CerveauEnPanne("claude-code-rapide", distant: "anthropic", erreur: ErreurCerveau(.indisponible, "modèle refusé"))
        let p = await piloteTR(source: FausseSourceRapide(principal, rapide: panne))
        await p.instruction("fais une partie d'échecs")
        await p.attendreRepos()
        XCTAssertEqual(principal.tours, 1)
        XCTAssertFalse(texteDesBlocs(principal.messages[0]).contains("[Mode rapide]"))
        XCTAssertTrue(p.irritants.lire().contains { $0["type"] as? String == "mode_rapide" })
        await p.instruction("fais une autre partie d'échecs")
        await p.attendreRepos()
        let tours = await panne.tours
        XCTAssertEqual(tours, 1, "plus essayé dans cette conversation")
        XCTAssertEqual(principal.tours, 2)
    }

    /// Délégation : même famille, même destinataire, et seulement si la politique le permet déjà.
    func testRouteurJumeauRapideSousLaPolitique() async {
        let claude = FauxCerveauRouteur("claude-code", distant: "anthropic", images: true)
        let jumeau = FauxCerveauRouteur("claude-code-rapide", distant: "anthropic", images: true)
        let codex = FauxCerveauRouteur("codex", distant: "openai")
        let entrees = [EntreeRouteur(claude, cout: .abonnement, rapide: jumeau), EntreeRouteur(codex, cout: .abonnement)]
        let ok = RouteurCerveaux(entrees, politique: FaussePolitique(decisions: ["anthropic": .autoriser, "openai": .autoriser]))
        let r = await ok.cerveauRapide(pour: claude)
        XCTAssertEqual(r?.identifiant, "claude-code-rapide")
        XCTAssertEqual(r?.fournisseurDistant, "anthropic")
        let aucun = await ok.cerveauRapide(pour: codex)
        XCTAssertNil(aucun, "pas de jumeau : le principal continue seul")
        let refuse = await RouteurCerveaux(entrees, politique: FaussePolitique(decisions: [:])).cerveauRapide(pour: claude)
        XCTAssertNil(refuse)
        let aDemander = await RouteurCerveaux(entrees, politique: FaussePolitique(decisions: ["anthropic": .confirmer("accord")])).cerveauRapide(pour: claude)
        XCTAssertNil(aDemander, "jamais de question en plein jeu")
        let autre = FauxCerveauRouteur("claude-code-rapide", distant: "openai")
        let ailleurs = await RouteurCerveaux([EntreeRouteur(claude, cout: .abonnement, rapide: autre)],
                                             politique: FaussePolitique(decisions: ["anthropic": .autoriser, "openai": .autoriser])).cerveauRapide(pour: claude)
        XCTAssertNil(ailleurs, "jamais un autre destinataire que la conversation")
        // la source branchée après coup transmet
        let source = SourceDifferee()
        source.source = ok
        let viaSource = await source.cerveauRapide(pour: claude)
        XCTAssertEqual(viaSource?.identifiant, "claude-code-rapide")
    }

    /// Valeurs vérifiées dans la documentation de Claude Code (déc. 2026) : haiku, effort low, Sonnet en secours.
    func testArgumentsDuCerveauRapideEtAssemblage() async {
        let rapide = CerveauClaudeCode(config: configAgent(LanceurFactice { _ in ProcessusFactice() }), rapide: true)
        let a = await rapide.arguments()
        XCTAssertEqual(rapide.identifiant, "claude-code-rapide")
        XCTAssertEqual(a[a.firstIndex(of: "--model")! + 1], "haiku")
        XCTAssertEqual(a[a.firstIndex(of: "--effort")! + 1], "low")
        XCTAssertEqual(a[a.firstIndex(of: "--fallback-model")! + 1], "sonnet")
        let normal = CerveauClaudeCode(config: configAgent(LanceurFactice { _ in ProcessusFactice() }))
        let b = await normal.arguments()
        XCTAssertEqual(normal.identifiant, "claude-code")
        XCTAssertEqual(b[b.firstIndex(of: "--model")! + 1], "sonnet")
        XCTAssertEqual(b[b.firstIndex(of: "--effort")! + 1], "medium")
        XCTAssertFalse(b.contains("--fallback-model"))
        let d = dossierTemporaire("assemblage-rapide")
        let x = ContexteCerveaux(dossier: d, mcpJeton: "secret-mcp-de-test", consignes: { nom in "Tu es Orso (\(nom))." }, coffre: CoffreMemoire())
        let e = AssemblageCerveaux.entreeAgent("claude", chemin: "/bin/sh", contexte: x)
        XCTAssertEqual(e?.cerveau.identifiant, "claude-code")
        XCTAssertEqual(e?.rapide?.identifiant, "claude-code-rapide")
        XCTAssertNil(AssemblageCerveaux.entreeAgent("codex", chemin: "/bin/sh", contexte: x)?.rapide)
    }
}

// MARK: - préchauffage, anticipation, réactivité

final class AnticipationTests: XCTestCase {
    /// Claude Code préchauffé : le processus démarre sans rien écrire ; la demande suivante le réutilise.
    func testClaudeCodePrechauffeSansRienEnvoyer() async throws {
        let lanceur = LanceurFactice { _ in
            let p = ProcessusFactice()
            p.surEcriture = { ligne, p in
                if ligne.contains("\"user\"") { p.emettre(["type": "result", "result": "Prêt.", "is_error": false]) }
            }
            return p
        }
        let c = CerveauClaudeCode(config: configAgent(lanceur))
        let garde = CerveauAvecRepli([CerveauGarde(c, politique: FaussePolitique(decisions: ["anthropic": .autoriser]))],
                                     politique: FaussePolitique(decisions: ["anthropic": .autoriser]), tache: nil, annoncer: nil)
        await garde.prechauffer()                     // à travers le repli et le garde, comme le Pilote le voit
        XCTAssertEqual(lanceur.commandes.count, 1)
        XCTAssertTrue(lanceur.processus[0].ecrit.isEmpty, "rien de sa phrase n'est envoyé")
        let vivant = await c.vivant
        XCTAssertTrue(vivant)
        await c.prechauffer()
        XCTAssertEqual(lanceur.commandes.count, 1, "déjà chaud : pas de second processus")
        let r = try await c.tour([.texte("salut")], outils: FauxOutilsCerveaux(), surTexte: { _ in })
        XCTAssertEqual(r, "Prêt.")
        XCTAssertEqual(lanceur.commandes.count, 1, "la demande part dans le processus préchauffé")
        await c.fermer()
    }

    /// Un début de phrase nommé préchauffe le cerveau (et le cerveau rapide pour un jeu) ; une voix de fond, rien.
    func testPrechauffageDesLePartielNomme() async throws {
        let principal = CerveauChaud("claude-code"), rapide = CerveauChaud("claude-code-rapide")
        let p = await piloteTR(source: FausseSourceRapide(principal, rapide: rapide))
        await p.partiel("Orso fais une partie d'échecs", fiable: false)          // voix de fond
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(principal.chauffes, 0)
        XCTAssertEqual(rapide.chauffes, 0)
        await p.partiel("Orso fais une partie d'échecs", fiable: true)
        for _ in 0..<100 where principal.chauffes == 0 || rapide.chauffes == 0 { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(principal.chauffes, 1)
        XCTAssertEqual(rapide.chauffes, 1)
        await p.partiel("Orso fais une partie d'échecs contre", fiable: true)    // une fois suffit
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(principal.chauffes, 1)
        XCTAssertEqual(rapide.chauffes, 1)
    }

    /// Fin de tâche réussie : une préparation silencieuse (lecture seule, rien montré), servie à la demande suivante.
    func testAnticipationSilencieuseEnLectureSeule() async throws {
        let c = FauxCerveau()
        let refus = BoiteListe(), suivante = BoiteListe()
        c.script = { m, o in
            let t = texteDesBlocs(m)
            if t.contains("[Anticipation, en silence]") {
                _ = try await appel(o, "regarder", [:])
                do { _ = try await appel(o, "agir_sur", ["etapes": [["ref": 1, "action": "clic"]]]) } catch { refus.ajouter("\(error)") }
                return "Préparé : Dune, Arrival et Her lui iront."
            }
            if t.contains("quels films") { suivante.ajouter(t) }
            _ = try await appel(o, "regarder", [:])
            return "Netflix est prêt."
        }
        let dossier = dossierTemporaire("anticipation")
        let voyant = FauxVoyant()
        let p = await piloteTR(source: FausseSource(c), dossier: dossier, voyant: voyant)
        await p.reglerAnticipation(true)
        await p.instruction("trie mes onglets par sujet")
        await p.attendreRepos()
        for _ in 0..<200 where c.tours < 2 || lireJournal(dossier).range(of: "anticipation :") == nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(c.tours, 2)
        XCTAssertTrue(refus.valeurs.first?.contains("préparation en silence, lecture seule") ?? false, "\(refus.valeurs)")
        XCTAssertFalse(voyant.textes.contains { $0.contains("Dune") }, "rien n'est montré")
        XCTAssertTrue(lireJournal(dossier).contains("caractères préparés en silence"), lireJournal(dossier))
        await p.instruction("et quels films tu me conseilles")
        await p.attendreRepos()
        let t = try XCTUnwrap(suivante.valeurs.first)
        XCTAssertTrue(t.contains("[Préparé en avance, en silence] « Préparé : Dune, Arrival et Her lui iront. »"), t)
    }

    /// Il reparle pendant la préparation : elle est coupée, et rien n'en est gardé.
    func testAnticipationAnnuleeDesQuIlParle() async throws {
        let c = FauxCerveau()
        let messages = BoiteListe(), refus = BoiteListe()
        c.script = { m, o in
            let t = texteDesBlocs(m)
            if t.contains("[Anticipation, en silence]") {
                while c.interruptions == 0 { try await Task.sleep(nanoseconds: 5_000_000) }
                // un dernier appel après l'annulation, alors que la tâche suivante attend : refusé
                do { _ = try await appel(o, "agir_sur", ["etapes": [["ref": 1, "action": "clic"]]]) } catch { refus.ajouter("\(error)") }
                return ""
            }
            messages.ajouter(t)
            _ = try await appel(o, "regarder", [:])
            return "Fait."
        }
        let dossier = dossierTemporaire("anticipation-annulee")
        let p = await piloteTR(source: FausseSource(c), dossier: dossier)
        await p.reglerAnticipation(true)
        await p.instruction("trie mes onglets par sujet")
        await p.attendreRepos()
        for _ in 0..<100 where c.tours < 2 { try await Task.sleep(nanoseconds: 10_000_000) }
        let anticipe = await p.anticipant
        XCTAssertTrue(anticipe)
        await p.instruction("résume la page")
        await p.attendreRepos()
        XCTAssertGreaterThanOrEqual(c.interruptions, 1)
        XCTAssertTrue(lireJournal(dossier).contains("anticipation : annulée"), lireJournal(dossier))
        XCTAssertEqual(messages.valeurs.count, 2)
        XCTAssertFalse(messages.valeurs[1].contains("[Préparé en avance"))
        XCTAssertTrue(refus.valeurs.first?.contains("Préparation annulée") ?? false, "\(refus.valeurs)")
    }

    func testPasDAnticipationQuandCoupee() async throws {
        let c = FauxCerveau()
        c.script = { _, o in _ = try await appel(o, "regarder", [:]); return "Fait." }
        let dossier = dossierTemporaire("sans-anticipation")
        FileManager.default.createFile(atPath: dossier.appendingPathComponent("sans_anticipation").path, contents: Data())
        let p = await piloteTR(source: FausseSource(c), dossier: dossier)
        await p.reglerAnticipation(true)
        await p.instruction("trie mes onglets par sujet")
        await p.attendreRepos()
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(c.tours, 1)
        // une partie (temps réel) n'est pas suivie d'une préparation non plus : `prevu` s'en charge
        let d2 = dossierTemporaire("anticipation-jeu")
        let c2 = FauxCerveau()
        c2.script = { _, o in _ = try await appel(o, "regarder", [:]); return "Joué." }
        let p2 = await piloteTR(source: FausseSource(c2), dossier: d2)
        await p2.reglerAnticipation(true)
        await p2.instruction("fais une partie d'échecs")
        await p2.attendreRepos()
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(c2.tours, 1)
    }

    /// Fin de sa phrase → 1re action et 1er mot : irritant au-delà de 2 s, résumé dans le journal.
    func testReactiviteMesuree() async throws {
        let h = Horloge()
        let c = FauxCerveau()
        c.script = { _, o in
            h.avancer(3)
            _ = try await appel(o, "agir_sur", ["etapes": [["ref": 1, "action": "clic"]]])
            h.avancer(0.5)
            return "Onglets triés."
        }
        let dossier = dossierTemporaire("reactivite")
        let mains = FauxMains()
        mains.poser(FENETRE)
        let p = await piloteTR(mains: mains, source: FausseSource(c), horloge: h, dossier: dossier)
        await p.instruction("trie mes onglets par sujet")
        await p.attendreRepos()
        let l = p.irritants.lire().filter { $0["type"] as? String == "latence" }.compactMap { $0["detail"] as? String }
        XCTAssertEqual(l, ["3.0 s avant la première réaction (1re action, objectif < 2 s)"], "\(p.irritants.lire())")
        XCTAssertTrue(lireJournal(dossier).contains("réactivité : 1re action 3.0 s, 1er mot 3.5 s"), lireJournal(dossier))
        // un ordre local (sans IA) est mesuré aussi : son résumé part à la phrase suivante
        await p.instruction("monte le son")
        await p.attendreRepos()
        await p.instruction("baisse le son")
        await p.attendreRepos()
        XCTAssertTrue(lireJournal(dossier).contains("sur 2 demande(s)"), lireJournal(dossier))
    }
}
