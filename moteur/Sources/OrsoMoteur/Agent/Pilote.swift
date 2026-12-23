import Foundation

// Le cœur d'Orso : comprend les phrases, exécute les ordres locaux, mène les tâches avec un cerveau (IA),
// applique la confidentialité et les accords. Port de la classe `Pilote` de app/pilote_mac.py, sans AppKit :
// le Mac est derrière `Mains` et `SystemeMac`, les IA derrière `Cerveau` (fournis par `SourceCerveaux`).
//
// Nouveautés (journal réel de l'utilisateur, 21/12/2026) :
// - conversation continue : UNE session de cerveau pour toute la conversation, fermée après 10 min sans
//   échange ou sur « ne m'écoute plus » ; une phrase dite pendant une tâche part tout de suite en précision ;
// - plus de « Pas compris » : ce qui n'est pas une commande locale évidente part au cerveau, si la
//   confidentialité le permet, sinon une explication claire ;
// - outil `terminal`, codes SMS dictés, « suivant » multimédia seulement si on écoute quelque chose.

// MARK: - ce dont le Pilote a besoin

/// Le routeur de cerveaux (dossier Cerveaux/) : choisit l'IA pour une tâche, sous la politique de confidentialité.
public protocol SourceCerveaux: AnyObject, Sendable {
    func cerveauPour(tache: String) async -> Cerveau?
    /// « Utilise ChatGPT », « passe au modèle local », « quelle IA utilises-tu ? » : la phrase à dire, ou nil.
    func commandeCerveau(_ phrase: String) async -> String?
    /// Le jumeau rapide (jeux, réflexes) du cerveau de la conversation : même destinataire, ou nil (TempsReel.swift).
    func cerveauRapide(pour principal: Cerveau) async -> Cerveau?
}

extension SourceCerveaux {
    public func commandeCerveau(_ phrase: String) async -> String? { nil }
    public func cerveauRapide(pour principal: Cerveau) async -> Cerveau? { nil }
}

public struct AppliDevant: Sendable, Equatable {
    public var nom: String, titre: String, bundle: String
    public init(nom: String, titre: String = "", bundle: String = "") { self.nom = nom; self.titre = titre; self.bundle = bundle }
}

/// Appels système du Mac dont le Pilote a besoin en plus de `Mains` (implémentés par Mac/, faux en test).
public protocol SystemeMac: AnyObject, Sendable {
    /// Vrai sur le Mac (une appli inconnue n'y est jamais un ordre direct).
    var surMac: Bool { get }
    /// Phrase à dire si macOS bloque encore ce dont l'outil a besoin (accessibilité, enregistrement de l'écran), sinon nil.
    func autorisationManquante(outil: String) async -> String?
    func appliDevant() async -> AppliDevant?
    /// Applis installées : noms des paquets ET noms affichés dans la langue du Mac.
    func applisInstallees() async -> [String]
    func volume(_ v: String) async throws          // "+", "-", "0"…"100"
    func media(_ touche: String) async throws      // play_pause, next, previous
    func quitter(_ appli: String) async throws     // comme cmd+Q : l'appli demande elle-même s'il faut enregistrer
    /// Nom du bouton situé à ce point de l'écran (pour repérer un clic sensible par coordonnées).
    func nomSous(_ p: Point) async -> String
    /// Une boîte de dialogue attend : Entrée y déclencherait le bouton par défaut.
    func dialogueOuvert() async -> Bool
    /// Cadre de l'écran montré (points), pour les gestes du téléphone.
    func ecran() async -> Rectangle
    func ecranSuivant() async
    /// « Éteins-toi » : quitte Orso (l'app).
    func eteindreOrso() async
    /// Audit visuel : les fenêtres d'Orso seules (bulle, orbe, curseurs ; `ecranEntier` faux) ou tout l'écran,
    /// fenêtres d'Orso comprises (fenêtres privées noircies). nil : pas d'app (Linux, essais) ou capture refusée.
    func captureAudit(ecranEntier: Bool, dossier: URL) async -> CaptureAudit?
}

public extension SystemeMac {
    func captureAudit(ecranEntier: Bool, dossier: URL) async -> CaptureAudit? { nil }
}

/// Ce que le Pilote demande à l'oreille (Oreille s'y conforme).
public protocol OreilleDuPilote: AnyObject {
    var occupe: Bool { get set }
    var attendAccord: Bool { get set }
    var voixConnue: Bool { get }
    /// La conversation est ouverte (Orso écoute sans qu'on redise son nom).
    var enSession: Bool { get }
    func ouvrirSession(_ secondes: TimeInterval)
    func fermerSession()
    /// Cette phrase (texte de l'ordre rendu par l'oreille) a donné une action ou une réponse : elle peut servir
    /// à apprendre ta voix.
    func voixUtile(_ texte: String)
    /// « C'est pas moi », « pas à toi » : les phrases récentes ne servent jamais à apprendre ta voix.
    func rejeterVoix()
    /// « Apprends ma voix » : les 3 phrases suivantes servent à t'inscrire. Faux si impossible (pas de micro).
    func demarrerInscription() -> Bool
    /// En veille, l'oreille n'écoute plus rien jusqu'au raccourci ⌘⌘.
    var enVeille: Bool { get set }
}

public extension OreilleDuPilote {
    func voixUtile(_ texte: String) {}
    func rejeterVoix() {}
    func demarrerInscription() -> Bool { false }
}

extension Oreille: OreilleDuPilote {
    public var occupe: Bool {
        get { attention.occupe }
        set { attention.occupe = newValue }
    }
    public var enSession: Bool { attention.enSession }
    public func ouvrirSession(_ secondes: TimeInterval) { attention.ouvrirSession(secondes) }
    public func fermerSession() { attention.fermerSession() }
}

/// Des mains qui restent arrêtées après `arretUrgence` jusqu'à ce qu'on les relance (MainsMac).
public protocol MainsReprenables: AnyObject {
    func reprendre()
}

/// L'utilisateur a demandé l'arrêt.
public struct Interrompu: Error {}

/// Une demande d'accord en attente (oui/non à la voix, bouton de la bulle ou de l'iPhone).
final class Attente: @unchecked Sendable {
    let id: String, texte: String
    private var suite: CheckedContinuation<Bool, Never>?
    private var reponse: Bool?
    private let verrou = NSLock()
    init(id: String, texte: String) { self.id = id; self.texte = texte }
    func attendre() async -> Bool {
        await withCheckedContinuation { c in
            verrou.lock()
            if let r = reponse { verrou.unlock(); c.resume(returning: r) } else { suite = c; verrou.unlock() }
        }
    }
    func repondre(_ ok: Bool) {
        verrou.lock()
        guard reponse == nil else { verrou.unlock(); return }
        reponse = ok
        let c = suite
        suite = nil
        verrou.unlock()
        c?.resume(returning: ok)
    }
}

/// Un geste fait à la main depuis le téléphone (coordonnées de 0 à 1 sur l'écran montré).
public enum Geste: Sendable, Equatable {
    case clic(x: Double, y: Double, type: String?)        // type : nil, "droit", "double", "second"
    case defiler(x: Double, y: Double, n: Int, m: Int)
    case glisser(de: Point, a: Point)
    case ecranSuivant
    case ecrire(String)
    case touche(String, fois: Int)
}

enum Travail: Sendable {
    case ordres([Ordre])
    /// `ignorable` : phrase entendue à la voix, sans le nom d'Orso, hors d'une tâche (`ignorer` ne vaut que pour elle).
    case ia(String, ignorable: Bool)
    case geste(Geste)
}

public enum Qui: String, Sendable { case toi, claude, action, systeme, fin }

// MARK: - le Pilote

public actor Pilote: Outils {
    public static let SESSION_CERVEAU: TimeInterval = 600       // conversation fermée après 10 min sans échange
    public static let PATIENCE: TimeInterval = 3600             // sans réponse à une demande d'accord pendant une heure, c'est non

    let mains: Mains
    let voyant: Voyant
    let systeme: SystemeMac
    let cerveaux: SourceCerveaux
    let ecoute: OreilleDuPilote?
    let dossier: URL
    let maison: URL
    let executeur: ExecuteurCommandes
    let horloge: @Sendable () -> Date
    nonisolated public let politique: Politique
    nonisolated public let memoire: Memoire
    nonisolated public let routines: Routines
    nonisolated public let recettes: Recettes
    /// Fil de la conversation, résumés et recherche dans l'historique (Souvenirs.swift).
    nonisolated public let souvenirs: Souvenirs
    /// Anomalies pour l'audit quotidien (Irritants.swift).
    nonisolated public let irritants: Irritants
    /// Ce qu'Orso a dit à voix haute (30 s) : son écho au micro n'est jamais une demande (Echo.swift).
    nonisolated public let echo: EchoOrso
    let journal: Journal

    // conversation
    public private(set) var session: Cerveau?
    var premierTourFait = false
    public private(set) var derniereActivite = Date.distantPast
    /// Dernière demande venue de l'utilisateur lui-même (voix, iPhone, Siri), pas du canal d'essai.
    public private(set) var derniereParoleUtilisateur = Date.distantPast
    /// Efface l'empreinte de la voix (branché par le lancement, sur la file de l'oreille).
    public var oublierVoix: (@Sendable () async -> Void)?
    public func reglerOubliVoix(_ f: @escaping @Sendable () async -> Void) { oublierVoix = f }
    // tâche
    var tache: Task<Void, Never>?
    public private(set) var actif = false
    var enTour = false
    var arrete = false
    var tacheId: String?
    var dites: [String] = []                 // ce que l'utilisateur a dit (+ souvenirs validés) : garde-fou anti-fuite
    var paroles: [String] = []               // ce que l'utilisateur a dit, lui seul : codes SMS dictés
    var precisions: [String] = []            // précisions pas encore vues par le cerveau via un outil
    var corrige = false
    var modeAnalyse = false              // l'utilisateur demande un avis : aucune modification
    var dernierOutilEchoue = false
    var dernierEtat = ""                 // dernier état annoncé à la bulle (annoncé seulement au changement)
    // commencer avant la fin de la phrase (PilotePrecoce.swift)
    var precoce: (ordre: Ordre, clause: String, quand: Date)?
    var prechauffeLe = Date.distantPast
    var coupureAnnoncee = false
    /// Ce que montrait la bulle juste avant ta phrase (ta phrase la remplace aussitôt) : donné au cerveau.
    var bulleAvant: BulleAffichee?
    /// Réponses affichées par chaque cerveau (texte tel que la bulle le garde, identifiant du cerveau) : seul le
    /// texte de SES réponses est rendu à un cerveau quand il demande ce que montre la bulle.
    var reponsesAffichees: [(texte: String, cerveau: String)] = []
    var numeroPhrase = 0                     // phrases finales et arrêts : un provisoire plus ancien est périmé
    var numeroArret = 0                      // « stop » arrivé pendant qu'une phrase était encore en traitement
    var relanceAccord: String?               // id de l'accord déjà redemandé une fois (phrase ni oui ni non)
    // audit
    var attenteReaction: Date?
    var demandesRecentes: [(texte: String, quand: Date)] = []
    var trace: [EtapeRecette] = []
    var rejouable = false
    var suite: [String] = []
    var accord: Attente?
    var refusLe = Date.distantPast
    var paroleLe = Date.distantPast
    var enOutil = 0
    // fenêtre et écran
    var vueDerniere: Photo?
    var vus: [Int: Point] = [:]
    var derniereCapture: Capture?
    var applis: (liste: [String], le: Date) = ([], .distantPast)
    var captureEntiere: Capture?             // dernière capture de l'écran entier : base des zones de `voir`
    var zoneSuivie: Rectangle?               // zone suivie (`voir` avec `zone`, un plateau de jeu) : `agir` renvoie cette zone
    var glissersSouris = 0                   // glisser avec la vraie souris dans la tâche (2 au plus)
    var glissersIncertains = 0               // glisser sans effet vérifié dans la tâche (2 : changer de méthode)
    // phrase pas pour Orso, latence par tour, consignes de l'utilisateur (Comportement.swift)
    var ignoree = false                      // le cerveau a appelé `ignorer`
    var actionsFaites = 0                    // outils appelés pendant la tâche : une réponse vide sans aucun outil ne dit rien
    var debutTour: Date?, finOutil: Date?
    var mesuresTour: [(outil: String, duree: Double, reflexion: Double)] = []
    var reflexionFin: Double = 0
    var consignesNouvelles: [String] = []    // consignes enregistrées avec ses mots, à donner au prochain message du cerveau
    var consignesTache: [String] = []        // celles de la tâche en cours (le cerveau ne les ré-enregistre pas)
    // temps réel, mode rapide, anticipation (TempsReel.swift)
    var tempsReel = false                    // tâche temps réel (jeu, réflexes) : pauses courtes entre les clics
    var rapideActif = false                  // le tour en cours est mené par le cerveau rapide
    var rapideUtilise = false                // le cerveau rapide a mené une partie de la tâche
    var sessionRapide: Cerveau?              // le jumeau rapide, gardé chaud pour la conversation
    var premierTourRapideFait = false
    var rapideIndisponible = false           // il a échoué dans cette conversation : le principal fait tout
    var rapidePrechauffe = false
    var rapideLe = Date.distantPast          // dernière utilisation (refermé après 10 min sans servir)
    var bascule: Bascule?                    // `mode_rapide` : passage de main à la fin du tour
    var derniereTacheRapide = false
    var prechauffe: Cerveau?                 // préchauffé dès un début de phrase, pas encore la conversation
    var empreinteVue: (zone: Rectangle?, empreinte: [UInt8])?   // dernière image vue par le cerveau (référence des attentes)
    var changementVuLe: Date?                // `attendre_changement` a vu un changement : temps de réaction mesuré
    var latencesCoups: [Double] = []
    var coupsLentsNotes = 0
    var reactionAction: Double?, reactionMot: Double?
    var reactions: [(action: Double?, mot: Double?)] = []
    var anticipationPermise = false          // activée par l'app (MoteurOrso) ; les essais unitaires la laissent coupée
    var anticipant = false                   // préparation silencieuse voulue (pas annulée)
    var tourAnticipation = false             // son tour de cerveau est en vol : ses outils sont en lecture seule
    var anticipation: Task<Void, Never>?
    var outilsPreparation = 0
    var preparation: (texte: String, quand: Date)?
    var derniereAnticipation = Date.distantPast  // au plus une préparation silencieuse toutes les 5 min
    var appliAnticipee: AppliDevant?             // l'appli de la tâche finie : la préparation n'en sort pas
    var attentesVides = 0                        // `attendre_changement` de suite sans changement (3 : conclure)
    var journalRapide: [String] = []             // ce que le cerveau rapide a fait (redonné au principal)
    var outilsRapide = 0
    var resumeRapide: String?                    // fin de tâche menée par le rapide : pour le prochain tour du principal
    // phrase ignorable (`ignorer`) : entendue à la voix, sans le nom d'Orso (jamais un texte tapé)
    var phraseIgnorable = false
    // code lancé (Terminal.swift) : fichiers écrits dans la tâche, bac à sable du Mac
    var fichiersEcrits: [String] = []
    var bacChoisi: BacASable?
    var bacRegle = false
    // réglages et affichage
    public var confirmerTout = false             // « valider chaque action » (bouton de l'iPhone)
    var voixDemandee = false, voixToujours = false, parVoix = false
    var derniereReponse = ""
    var histoire: [(qui: String, texte: String)] = []
    var entendus: [String] = []
    var patience = Pilote.PATIENCE
    var rythme = 1.0                         // pauses entre actions (réduites en test)
    // travail en file (ordres locaux, gestes, tâches IA), un à la fois
    let file: AsyncStream<(Int, Travail)>
    let entree: AsyncStream<(Int, Travail)>.Continuation
    var enFile = 0
    var numeroTravail = 0, ignorerJusqua = 0       // « stop » : les gestes et ordres encore en file sont jetés
    // journal en direct (téléphones) : chaque ligne dite, dans l'ordre
    var observateur: (@Sendable (String, String) -> Void)?
    public private(set) var dits = 0
    var boucles: [Task<Void, Never>] = []
    // canal d'essai
    var testEnCours = false
    var journalEssai: [[String: Any]] = []
    var essaiDebut = Date()
    var canalFerme = false

    public init(mains: Mains, voyant: Voyant, systeme: SystemeMac, cerveaux: SourceCerveaux, oreille: OreilleDuPilote? = nil,
                dossier: URL, maison: URL = FileManager.default.homeDirectoryForCurrentUser,
                executeur: ExecuteurCommandes = ExecuteurProcessus(), claudeDejaChoisi: Bool = false,
                horloge: @escaping @Sendable () -> Date = { Date() }) {
        self.mains = mains; self.voyant = voyant; self.systeme = systeme; self.cerveaux = cerveaux; self.ecoute = oreille
        self.dossier = dossier; self.maison = maison; self.executeur = executeur; self.horloge = horloge
        try? FileManager.default.createDirectory(at: dossier, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        politique = Politique.charger(dossier, claudeDejaChoisi: claudeDejaChoisi)
        memoire = Memoire(dossier, horloge: horloge)
        routines = Routines(dossier.appendingPathComponent("routines.json"))
        recettes = Recettes(dossier.appendingPathComponent("recettes.json"), horloge: horloge)
        journal = Journal(dossier.appendingPathComponent("journal.log"))
        (file, entree) = AsyncStream<(Int, Travail)>.makeStream()
        // le fil de la conversation survit à une mise à jour ou un redémarrage : repris s'il a moins de 30 min,
        // sinon résumé (localement) et archivé
        let sv = Souvenirs(dossier, horloge: horloge)
        if !sv.fil.echanges.isEmpty && !sv.filRecent(horloge()) {
            if !sv.fil.resumeFait { sv.archiver(resume: sv.resumeLocal()) }
            sv.nouveauFil()
        }
        souvenirs = sv
        irritants = Irritants(dossier, horloge: horloge)
        echo = EchoOrso(horloge: horloge)
        histoire = sv.fil.echanges.map { ($0.qui == "toi" ? "toi" : "claude", $0.texte) }
        if !sv.fil.echanges.isEmpty { derniereActivite = sv.fil.dernier }
    }

    nonisolated public var definitions: [DefinitionOutil] { Consignes.outils }

    /// Consignes système à donner au cerveau de la conversation (mode de confidentialité à jour).
    public func consignes(pour c: Cerveau) -> String { Consignes.texte(mode: politique.resume(), cerveau: c.nomAffiche) }

    /// Lance la file de travail et l'entretien de la conversation. À appeler une fois.
    public func demarrer() {
        guard boucles.isEmpty else { return }
        boucles.append(Task { [weak self] in await self?.boucleTravail() })
        boucles.append(Task { [weak self] in        // la conversation peut expirer toute seule : la bulle suit
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                await self?.signaler()
            }
        })
        boucles.append(Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                await self?.entretenir()
            }
        })
        if politique.capturesMigrees {
            dire(.systeme, "Captures d'écran autorisées pour Claude, comme tu l'as demandé. « Interdis les captures » pour revenir en arrière.")
        }
    }

    public func arreterBoucles() {
        boucles.forEach { $0.cancel() }
        boucles.removeAll()
        entree.finish()
    }

    /// Le bac à sable des programmes lancés par Orso (nil : aucun, l'accord est demandé). Par défaut, sandbox-exec du Mac.
    public func reglerBacASable(_ b: BacASable?) { bacChoisi = b; bacRegle = true }

    /// Réglages de test : pauses réduites, attente d'accord courte.
    public func regler(rythme: Double? = nil, patience: TimeInterval? = nil) {
        if let r = rythme { self.rythme = r }
        if let p = patience { self.patience = p }
    }

    public var occupe: Bool { actif || enFile > 0 }

    /// Attend que tout soit fini (file vide, aucune tâche). Pour les essais.
    public func attendreRepos(maxi: TimeInterval = 30) async {
        let fin = Date().addingTimeInterval(maxi)
        try? await Task.sleep(nanoseconds: 20_000_000)
        while occupe && Date() < fin { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    // MARK: affichage

    func dire(_ qui: Qui, _ texte: String, bulle: Bool = true) {
        dits += 1
        mesurerReaction(qui)               // fin de sa phrase → 1re action, 1er mot (objectif < 2 s)
        observateur?(qui.rawValue, texte)
        histoire.append((qui.rawValue, texte))
        if histoire.count > 150 { histoire.removeFirst(histoire.count - 150) }
        if testEnCours {
            journalEssai.append(["t": (horloge().timeIntervalSince(essaiDebut) * 10).rounded() / 10, "qui": qui.rawValue, "texte": texte])
        }
        if qui != .toi {
            journal.ecrire(diagnosticActif(dossier, maintenant: horloge()) ? "\(qui.rawValue) : \(texte.prefix(160))" : "\(qui.rawValue) (\(texte.count) caractères)")
        }
        guard bulle else { return }
        // bulle : ta phrase, une ligne par action, la réponse finale en entier, les blocages et les accords ;
        // rien de ce que l'IA écrit en cours de route
        switch qui {
        case .action:
            voyant.annoncer(.action(texte))
        case .claude:
            derniereReponse = texte
            if actif, let c = session { noterReponse(texte, de: c.identifiant) }
            if !actif {
                voyant.annoncer(.reponse(texte))
                parler(texte)
            }
        case .fin:
            let r = derniereReponse.isEmpty ? "C'est fait." : derniereReponse
            if !derniereReponse.isEmpty, let c = session { noterReponse(r, de: c.identifiant) }
            voyant.annoncer(.reponse(r))
            parler(r)
            derniereReponse = ""
        case .systeme:
            voyant.annoncer(.systeme(texte))
        case .toi:
            voyant.annoncer(.toi(texte))
        }
    }

    /// À voix haute quand il t'a parlé à la voix (sauf s'il a dit « tais-toi », retenu d'une fois sur l'autre),
    /// ou toujours s'il l'a demandé. Une longue réponse : seulement le début à voix haute, le reste dans la bulle.
    func parler(_ texte: String) {
        guard voixToujours || (parVoix && !voixCoupee) else { return }
        prononcer(Pilote.debutAPrononcer(texte))
    }

    /// Tout ce qu'Orso dit à voix haute passe par ici : noté pour reconnaître son écho au micro.
    func prononcer(_ texte: String) {
        echo.noter(texte)
        voyant.dire(texte)
    }

    /// Une question d'Orso (accord, relance) se dit à voix haute seulement si la voix est permise : jamais après « tais-toi ».
    var voixPermise: Bool { voixToujours || (parVoix && !voixCoupee) }

    /// Les 2 premières phrases (≤ 320 caractères) d'une longue réponse ; le texte entier s'il est court.
    static func debutAPrononcer(_ t: String) -> String {
        let net = t.replacingOccurrences(of: #"(?m)^#+\s*"#, with: "", options: .regularExpression)
        guard net.count > 320 else { return net }
        var phrases: [String] = [], cour = ""
        for c in net {
            cour.append(c == "\n" ? " " : c)
            if ".!?".contains(c) || c == "\n" {
                let p = cour.trimmingCharacters(in: .whitespaces)
                if p.count > 1 { phrases.append(p) }
                cour = ""
                if phrases.count >= 2 { break }
            }
        }
        var d = phrases.joined(separator: " ")
        if d.count > 320 { d = String(d.prefix(320)) }
        return d + " Le reste est écrit dans ma bulle."
    }

    /// « Tais-toi » retenu dans ~/.pilote-mac/voix_coupee (il ne revient pas à chaque relance).
    var voixCoupee: Bool {
        get { FileManager.default.fileExists(atPath: dossier.appendingPathComponent("voix_coupee").path) }
        set {
            let f = dossier.appendingPathComponent("voix_coupee")
            if newValue { FileManager.default.createFile(atPath: f.path, contents: Data()) } else { try? FileManager.default.removeItem(at: f) }
        }
    }

    /// Une consigne qui règle la voix (« réponds-moi toujours à voix haute », « réponds par écrit ») : appliquée ici,
    /// le cerveau n'y a pas accès.
    func reglerVoixSelon(_ consigne: String) {
        let s = simplifier(consigne)
        if Motif(#"\b(?:reponds|repond|parle|parles)\S*\b.*\ba voix haute\b"#).trouve(s) { voixToujours = true; voixCoupee = false }
        else if Motif(#"\b(?:reponds|repond|reponde|repondes)\S*\b.*\bpar ecrit\b|\bne (?:me )?parle (?:plus|jamais)\b|\b(?:arrete|cesse) de (?:me )?parler\b"#).trouve(s) {
            voixToujours = false; voixCoupee = true
        }
    }

    static let PARLE = Motif(#"(?:parle(?:-moi)?|reponds(?:-moi)? a voix haute|active la voix)"#)
    static let VEILLE = Motif(#"(?:coupe[- ]toi|coupe (?:ton |le )?micro|coupe l'ecoute|n'?ecoute plus|ne m'?ecoute plus|arrete d'ecouter|arrete de m'?ecouter|arrete d'?m'ecouter|mets[- ]toi en (?:veille|pause)|(?:va )?dormir|dors|mode veille|en veille|pause l'ecoute|desactive (?:le micro|l'ecoute))(?: (?:s'il te plait|stp|maintenant|pour l'instant|un moment))?"#)
    static let TAIS_TOI = Motif(#"(?:tais-toi|chut|silence|ne parle plus|coupe la voix|desactive la voix)"#)
    /// « Cache la bulle » : effacée tout de suite, sans IA et sans nouvelle carte.
    static let CACHE_BULLE = Motif(#"(?:(?:cache|masque|enleve|retire|ferme|vire|efface|degage|cacher|masquer|enlever|retirer|fermer|virer|effacer)(?:-moi| moi)?|n'affiche plus|arrete d'afficher) (?:la|ta|cette|ma) bulle(?: d'orso)?"#)

    /// Une remarque sur Orso lui-même (voix, bulle, compréhension…) : notée pour l'audit de la nuit.
    static let PLAINTE = Motif(#"(?:pop.?up|ta bulle|tes bulles|ta voix|tu parles pas|tu (?:ne )?parles? (?:pas|plus)|tu comprends (?:rien|pas|mal)|t'es (?:nul|lent|bizarre)|tu es (?:nul|lent)|ca marche pas|ca ne marche pas|tu (?:n'as|as) pas fait|c'est moche|c'est nul|bug|tu reagis pas|tu m'entends pas)"#)

    /// Une remarque sur l'AFFICHAGE d'Orso (« tes bulles sont coupées », « ton orbe est carrée », « le curseur
    /// saute à gauche, à droite ») : ses fenêtres sont capturées pour l'audit de la nuit (AuditVisuel).
    static let SUJET_AFFICHAGE = Motif(#"\b(?:bulles?|orbe|cartes?|curseurs?|affichage|interface|fenetres?|pop.?ups?|cadres?|rond|etiquettes?)\b"#)
    static let DEFAUT_AFFICHAGE = Motif(#"\b(?:coupee?s?|tronquee?s?|mal (?:cadree?s?|placee?s?|faite?s?|affichee?s?|alignee?s?)|bizarres?|moches?|carree?s?|rectangulaires?|deborde\w*|saute\w*|chaotiques?|illisibles?|decalee?s?|ecrasee?s?|trop (?:grande?s?|petite?s?|longue?s?|large?s?)|nulle?s?|bug\w*|n'importe ou|a gauche,? a droite|a droite,? a gauche|ne (?:marche|va) pas|(?:marche|va) pas)"#)
    static func plainteAffichage(_ s: String) -> Bool {
        SUJET_AFFICHAGE.trouve(s) && DEFAUT_AFFICHAGE.trouve(s)       // « lis-moi ta bulle » n'est pas une remarque
    }

    /// Garde ce qu'Orso affiche (ses fenêtres seulement) dans ~/.pilote-mac/audit/ (20 fichiers au plus, 0600).
    func capturerPourAudit() async {
        guard let c = await systeme.captureAudit(ecranEntier: false, dossier: dossier) else { return }
        guard !c.png.isEmpty else { return irritants.noter("capture_audit", "remarque sur l'affichage : " + c.resume) }
        if let f = try? AuditVisuel.enregistrer(c.png, dans: AuditVisuel.dossier(dossier), maintenant: horloge()) {
            irritants.noter("capture_audit", "\(f.lastPathComponent) : " + c.resume)
        }
    }

    /// État de la bulle : accord, agit, écoute (conversation ouverte) ou repos. Annoncé seulement au changement.
    func signaler() {
        let e = accord != nil ? "accord" : (actif || enFile > 0 ? "agit" : ((ecoute?.enSession ?? false) ? "ecoute" : "repos"))
        guard e != dernierEtat else { return }
        dernierEtat = e
        voyant.annoncer(.etat(e))
    }

    public var dernieresLignes: [(qui: String, texte: String)] { histoire }

    // MARK: confidentialité

    func decision(_ c: Cerveau?, _ classes: Set<ClasseDonnees>) -> Decision {
        guard let f = c?.fournisseurDistant else { return Decision(verdict: .allow, raison: "traitement local") }
        return politique.decider(DemandeTransfert(f, classes, tache: tacheId))
    }

    /// allow → vrai ; require_confirmation → demande à l'utilisateur, pour cette tâche seulement ; deny → faux.
    func obtenir(_ classes: Set<ClasseDonnees>, _ c: Cerveau?, _ quoi: String) async -> Bool {
        let d = decision(c, classes)
        switch d.verdict {
        case .allow: return true
        case .deny: return false
        case .requireConfirmation:
            let ok = await demander(quoi)
            if ok, let t = tacheId, let f = c?.fournisseurDistant { politique.accorderPonctuel(f, tache: t, classes) }
            return ok
        }
    }

    func iaPermise(_ c: Cerveau?) -> Bool { c != nil && decision(c, [.d1]).verdict != .deny }

    // MARK: conversation

    /// Le cerveau de la conversation en cours, ou celui que le routeur propose pour cette demande.
    func cerveauDisponible(_ texte: String) async -> Cerveau? {
        await entretenir()
        if let s = session, iaPermise(s) { return s }
        return await cerveaux.cerveauPour(tache: texte)
    }

    /// Ferme la session du cerveau après 10 minutes sans échange (résumé de la conversation à la fermeture) ;
    /// archive le fil après 30 minutes (il n'est plus redonné tel quel au cerveau).
    public func entretenir() async {
        if session != nil, !actif, horloge().timeIntervalSince(derniereActivite) > Pilote.SESSION_CERVEAU {
            await fermerConversation(resumer: true)
        }
        // le cerveau rapide (ou un cerveau préchauffé qui n'a pas servi) ne reste pas allumé 10 min pour rien
        if !actif, sessionRapide != nil, horloge().timeIntervalSince(rapideLe) > Pilote.SESSION_CERVEAU { await fermerRapide() }
        if session == nil, !actif, let p = prechauffe, horloge().timeIntervalSince(prechauffeLe) > Pilote.SESSION_CERVEAU {
            prechauffe = nil
            await p.fermer()
        }
        if !actif, !souvenirs.fil.echanges.isEmpty, !souvenirs.filRecent(horloge()) {
            if !souvenirs.fil.resumeFait { souvenirs.archiver(resume: souvenirs.resumeLocal()) }
            souvenirs.nouveauFil()
        }
    }

    /// `resumer` : la conversation se termine, on garde son résumé (fait par le cerveau si la politique le
    /// permet sans demander, sinon résumé local).
    public func fermerConversation(resumer: Bool = false) async {
        await annulerAnticipation()
        await attendreFinAnticipation()
        if resumer { await resumerConversation() }
        await fermerRapide()
        rapideIndisponible = false
        derniereTacheRapide = false
        resumeRapide = nil
        preparation = nil
        guard let s = session else { return }
        session = nil
        premierTourFait = false
        await s.fermer()
    }

    func resumerConversation() async {
        guard souvenirs.fil.echanges.contains(where: { $0.qui == "toi" }), !souvenirs.fil.resumeFait else { return }
        var resume = souvenirs.resumeLocal()
        if let s = session, decision(s, [.d1, .d2]).ok {
            let demande = "[Système] La conversation se termine. Résume-la pour la mémoire locale d'Orso, en 4 lignes exactement, sans rien faire "
                + "à l'écran et sans aucun mot de passe ni code :\nSujet : …\nDécisions : …\nModifié : …\nÀ faire : …"
            let r = await course(delai: 30) { () -> String? in
                try? await s.tour([.texte(demande)], outils: self, surTexte: { _ in })
            } ?? nil
            if let r, r.contains("Sujet") { resume = r }
        }
        souvenirs.archiver(resume: resume)
    }

    // MARK: accords

    public func demander(_ texte: String) async -> Bool {
        if testEnCours {           // canal d'essai : rien de sensible ne passe, jamais
            refusLe = horloge()
            dire(.systeme, "(essai) accord refusé : \(texte)")
            return false
        }
        accord?.repondre(false)            // une seule question à la fois : la précédente vaut refus
        let a = Attente(id: hexAleatoire(), texte: texte)
        accord = a
        voyant.annoncer(.accord(id: a.id, texte: "Je peux \(texte) ? Dis oui ou non."))
        if voixPermise { prononcer("Je peux \(texte) ?") }
        ecoute?.ouvrirSession(30)          // « oui » ou « non » tout court suffit, sans redire son nom
        ecoute?.attendAccord = true
        signaler()
        let delai = patience
        let minuteur = Task { [weak a] in
            try? await Task.sleep(nanoseconds: UInt64(delai * 1e9))
            a?.repondre(false)
        }
        let ok = await a.attendre()
        minuteur.cancel()
        if accord === a {
            accord = nil
            ecoute?.attendAccord = false
        }
        if !ok {
            refusLe = horloge()
            irritants.noter("refus", "accord refusé ou sans réponse : " + texte)
        }
        signaler()
        return ok
    }

    /// Réponse à une demande d'accord (bouton de la bulle, de l'iPhone, ou voix sûre).
    public func repondre(_ id: String, _ ok: Bool) {
        guard let a = accord, a.id == id else { return }
        accord = nil
        ecoute?.attendAccord = false
        a.repondre(ok)
    }

    public var accordEnAttente: (id: String, texte: String)? { accord.map { ($0.id, $0.texte) } }

    // MARK: arrêt

    public func arreter(_ raison: String = "Arrêté.") async {
        voyant.taire()                       // la voix se coupe tout de suite, avant le reste
        suite.removeAll()
        precoce = nil                        // rien de ce qui a été lancé en avance ne se raccroche à la phrase suivante
        numeroPhrase += 1
        numeroArret += 1
        arrete = true
        mains.arretUrgence()
        if let a = accord { repondre(a.id, false) }
        if actif {
            tache?.cancel()
            await cerveauDuTour?.interrompre()
            dire(.systeme, raison)
        } else {
            await annulerAnticipation()
        }
        signaler()
    }

    /// Nouvelle tâche, nouvel ordre ou geste après un arrêt : les mains repartent.
    func repartir() {
        arrete = false
        (mains as? MainsReprenables)?.reprendre()
    }

    func verifier() throws {
        if arrete { throw Interrompu() }
    }

    func pause(_ s: Double) async throws {
        try verifier()
        if s * rythme > 0 { try? await Task.sleep(nanoseconds: UInt64(s * rythme * 1e9)) }
        try verifier()
    }

    // MARK: une phrase de l'utilisateur

    /// `parVoix` : entendue au micro ; `nomme` : elle commençait par le nom d'Orso. Seule une phrase entendue sans le nom
    /// peut être jugée « pas pour Orso » (`ignorer`) ; jamais un texte tapé.
    public func instruction(_ brut: String, parVoix voix: Bool = false, nomme: Bool = false) async {
        let texte = String(brut.trimmingCharacters(in: .whitespacesAndNewlines).prefix(8000))
        let ignorable = voix && !nomme && !testEnCours
        // ce qui a été lancé pendant que tu parlais ne vaut que pour CETTE phrase : vidé ici, quel que soit le
        // chemin pris ensuite (réglage de la voix, réponse immédiate, commande interne, précision d'une tâche…)
        let dejaLance = precoce
        precoce = nil
        numeroPhrase += 1
        let arretAvant = numeroArret
        guard !texte.isEmpty else { return }
        await annulerAnticipation()          // il reparle : la préparation silencieuse s'arrête
        parVoix = voix
        if !testEnCours { derniereParoleUtilisateur = horloge() }
        let s = simplifier(texte)
        if Pilote.PARLE.entier(s) {
            voixToujours = true; voixCoupee = false
            return dire(.systeme, "D'accord, je te réponds à voix haute.")
        }
        if Pilote.VEILLE.trouve(s), s.split(separator: " ").count <= 7, !s.contains("video"), !s.contains("son ") {
            ecoute?.fermerSession()
            ecoute?.enVeille = true
            return dire(.systeme, "Je n'écoute plus. ⌘ droite deux fois pour me réveiller.")
        }
        if Pilote.TAIS_TOI.entier(s) {
            voixToujours = false; voixCoupee = true
            return dire(.systeme, "D'accord, je réponds par écrit.")
        }
        if Pilote.CACHE_BULLE.entier(Motif(#"^(?:orso[ ,]+)?(?:(?:est-ce que )?tu peux |peux-tu )?"#).remplacer(s, par: "")) {
            voyant.cacherBulle()
            return signaler()
        }
        // remarque sur l'affichage (ou « note ça comme un problème ») : ce qu'Orso montre est gardé pour l'audit,
        // AVANT que ta phrase ne change la bulle
        if !testEnCours, Pilote.plainteAffichage(s) || SIGNALEMENT.trouve(s) { await capturerPourAudit() }
        bulleAvant = voyant.bulleAffichee     // avant que ta phrase ne remplace la réponse affichée
        voixDemandee = QUESTION_ORALE.trouve(s)
        resumerReaction()                    // la demande précédente (un ordre local n'a pas de fin de tâche)
        dire(.toi, texte)
        attenteReaction = horloge()
        reactionAction = nil; reactionMot = nil
        noterCorrection(texte, s)
        if !testEnCours, Pilote.PLAINTE.trouve(s) { irritants.noter("signalement", "remarque sur Orso : " + texte) }
        if !testEnCours { souvenirs.noter("toi", texte) }
        if let vite = reponseImmediate(s), !actif {
            dire(.claude, vite)              // pas besoin d'une IA pour « tu m'entends ? »
            if !testEnCours { souvenirs.noter("orso", vite) }
            return signaler()
        }
        if let info = await commandeInterne(texte) {
            signaler()
            if !testEnCours { souvenirs.noter("orso", info) }
            return dire(.systeme, info)
        }
        let ensuite = Motif(#"(?is)^(?:ensuite|après ça|apres ca|quand tu as fini)\b[ ,:]*(.+)$"#).groupes(texte)
        if actif, ensuite.count > 1, let t = ensuite[1] {
            suite.append(t)
            return dire(.systeme, "Noté, à faire ensuite (\(suite.count) en attente).")
        }
        // « arrête de me demander… », « ne fais plus de pavés », « réponds toujours plus court » : une consigne qui dure
        // (marqueur d'habitude) est enregistrée d'office avec ses mots, « C'est noté. ». Sans marqueur (« réponds plus
        // court », « sois direct ») elle vaut pour la tâche en cours : rien n'est retenu, la phrase part au cerveau.
        let consigne = ConsigneUtilisateur.detecter(texte)
        if let c = consigne, !c.durable { reglerVoixPourCettePhrase(c.texte) }
        if let c = consigne, c.durable, !Memoire.sensible(c.texte), !Memoire.SECRET.trouve(c.texte) {
            if testEnCours {
                if c.pure { return dire(.systeme, "(essai) Consigne reconnue ; rien n'est retenu par le canal d'essai.") }
            } else if (try? memoire.ajouter(c.texte, sorte: "preference", valide: true, auto: false)) != nil {
                reglerVoixSelon(c.texte)
                if actif {
                    consignesTache.append(c.texte)
                    dire(.systeme, "C'est noté.")
                    souvenirs.noter("orso", "C'est noté.")
                    if accord != nil, enTour, let s = cerveauDuTour {
                        // une question est posée : la consigne n'y répond pas « non » (elle reste posée, « oui » y répond)
                        precisions.append(texte); paroles.append(texte); dites.append(texte)
                        await s.preciser(texte)
                    } else {
                        await preciser(texte)            // le cerveau en cours l'applique tout de suite
                    }
                    return
                }
                consignesNouvelles.append(c.texte)
                if c.pure {
                    dire(.claude, "C'est noté.")
                    souvenirs.noter("orso", "C'est noté.")
                    return signaler()
                }
                dire(.systeme, "C'est noté.")            // le reste de la phrase (une action) part au cerveau
            }
        }
        if actif {
            await preciser(texte)
            return
        }
        if let a = accord { repondre(a.id, false) }     // un nouvel ordre vaut refus de la question en attente
        let ctx = await contexteLocal()
        var (ordres, libre) = lireOrdres(texte, ctx)
        // le début de la phrase a déjà été exécuté pendant que tu parlais : la suite complète la même demande
        var texteIA = texte
        if let fait = consommerPrecoce(dejaLance, texte, ctx) {
            if let i = ordres?.firstIndex(of: fait.ordre) { ordres?.remove(at: i) }
            if fait.reste.isEmpty || ordres?.isEmpty == true && !libre {
                if fait.reste.isEmpty { dire(.claude, "C'est ouvert.") }
                return signaler()
            }
            texteIA = texte + "\n\n[Déjà fait pendant que l'utilisateur parlait] \(fait.clause) : c'est fait, ne le refais pas ; "
                + "continue avec la suite de sa phrase."
        }
        let cerveau = await cerveauDisponible(texte)
        let permise = iaPermise(cerveau)
        // voie rapide : un ordre simple s'exécute tout de suite, sans IA et sans coût
        // « stop » dit pendant que cette phrase était encore en traitement : elle est annulée avec le reste
        guard numeroArret == arretAvant else { return signaler() }
        if let o = ordres, !o.isEmpty, !(permise && libre) { return envoyer(.ordres(o)) }
        guard let c = cerveau else {
            return dire(.systeme, "Je n'ai aucune IA disponible pour cette demande : aucun cerveau n'est installé ou joignable. "
                        + "Sans IA, je fais les commandes locales (ouvrir une appli ou un site, le son, cliquer sur un bouton…).")
        }
        guard permise else {
            // « tu te souviens de… » : la mémoire locale répond, même sans IA
            if SOUVIENS.trouve(s), let p = souvenirs.chercher(texte, k: 1).first ?? souvenirs.derniere.map({
                Passage(texte: $0.resume, date: $0.fin, score: 0, conversation: $0.id) }) {
                return dire(.claude, "D'après ma mémoire (\(jour(p.date))) : \(p.texte)")
            }
            let nom = c.fournisseurDistant.map(nomFournisseur) ?? c.nomAffiche
            return dire(.systeme, "Mode \(politique.mode.nom) : je ne peux pas envoyer ta demande à \(nom). Je fais seulement les "
                        + "commandes locales (ouvrir une appli ou un site, le son…). Dis « autorise Claude » pour passer par Claude d'Anthropic, "
                        + "ou « demande-moi avant d'utiliser Claude ».")
        }
        _ = c
        envoyer(.ia(texteIA, ignorable: ignorable))
    }

    /// « Réponds par écrit », « réponds à voix haute » sans marqueur d'habitude : pour la réponse à cette phrase seulement.
    func reglerVoixPourCettePhrase(_ consigne: String) {
        let s = simplifier(consigne)
        if Motif(#"\b(?:par ecrit|a l'ecrit)\b"#).trouve(s) { parVoix = false }
        else if Motif(#"\b(?:a voix haute|a l'oral|oralement)\b"#).trouve(s), !voixCoupee { parVoix = true }
    }

    /// Une phrase dite pendant une tâche : précision envoyée tout de suite au cerveau (jamais jetée).
    func preciser(_ texte: String) async {
        if let a = accord { repondre(a.id, false) }     // répondre par une phrase = refuser et corriger
        if enTour, let s = cerveauDuTour {
            precisions.append(texte)
            paroles.append(texte)
            dites.append(texte)
            corrige = true
            await s.preciser(texte)
        } else {
            suite.insert(texte, at: 0)                   // arrivée entre deux : devient la tâche suivante
        }
    }

    func contexteLocal() async -> ContexteLocal {
        if horloge().timeIntervalSince(applis.le) > 600 || applis.liste.isEmpty {
            applis = (await systeme.applisInstallees(), horloge())
        }
        let d = await systeme.appliDevant()
        return ContexteLocal(surMac: systeme.surMac, applis: applis.liste, devant: d.map { "\($0.nom) \($0.titre)" } ?? "")
    }

    /// (ordres directs ou nil, phrase trop libre pour s'en contenter ?)
    func lireOrdres(_ texte: String, _ ctx: ContexteLocal) -> ([Ordre]?, Bool) {
        let routine = routines.developper(texte)
        let ordres = decouper(routine, ctx)
        // avec l'IA, les phrases libres (« écris un mail à Paul », « ouvre X et fais Y ») lui reviennent
        let libre = routine == texte && ordres.contains { o in
            guard let o else { return true }
            switch o {
            case .texte: return true
            case .url(let u): return u.contains("/search?q=")
            case .appli(let a): return a.split(separator: " ").count > 3
            default: return false
            }
        }
        return (ordres.contains(where: { $0 == nil }) ? nil : ordres.compactMap { $0 }, libre)
    }

    // MARK: commandes internes (sans IA)

    func commandeInterne(_ texte: String) async -> String? {
        let s = simplifier(texte)
        if Motif(#"^(?:prends|mets|utilise|change|changer|essaie)(?: de)?(?: la| une| ta)? voix(?: .+)?$"#).entier(s) {
            return "Pour changer de voix : menu Orso → Voix."
        }
        if Motif(#"^(?:oublie|efface|reinitialise)(?: bien)? ma voix$"#).entier(s) {
            await oublierVoix?()
            return "C'est fait : j'ai oublié ton empreinte vocale. Je la réapprends en te parlant, ou dis « Orso, apprends ma voix »."
        }
        if Motif(#"^(?:apprends|apprend|retiens|enregistre|reconnais|inscris|reapprends)(?: bien)?(?: a reconnaitre)? ma voix(?: maintenant| s'il te plait)?$"#).entier(s) {
            guard ecoute?.demarrerInscription() == true else {
                return "Il me faut le micro du Mac (ou de l'iPhone) pour apprendre ta voix : allume-le, puis redemande-moi."
            }
            irritants.noter("voix_inscription", "inscription de la voix demandée")
            return "D'accord : dis-moi trois phrases courtes, l'une après l'autre (par exemple « quelle heure est-il »)."
        }
        // « c'est pas moi », « je parlais pas à toi » : la phrase précédente n'était pas pour Orso
        if pasMoi(s), s.split(separator: " ").count <= 10 {
            ecoute?.rejeterVoix()
            irritants.noter("pas_pour_moi", "l'utilisateur dit que la phrase précédente n'était pas pour Orso")
            if actif {
                await arreter("D'accord, ce n'était pas pour moi : arrêté.")
                return "Je ne retiens pas cette phrase pour ta voix."
            }
            return "D'accord, ce n'était pas pour moi : je l'oublie."
        }
        if let info = reglageConfidentialite(s) {
            if politique.mode == .localStrict, session?.fournisseurDistant != nil { await fermerConversation() }
            return info
        }
        if let info = await cerveaux.commandeCerveau(texte) {
            await fermerConversation()          // la conversation suivante part avec le cerveau choisi
            return info
        }
        if Motif(#"(?:orso[ ,]*)?(?:coupe|eteins|ferme|desactive) (?:le |ton )?micro|micro (?:off|coupe)"#).entier(s) {
            _ = FileManager.default.createFile(atPath: dossier.appendingPathComponent("micro_coupe").path, contents: nil)
            ecoute?.fermerSession()
            return "Micro coupé. Pour le rallumer : menu Orso → Couper le micro, ou « rallume le micro » depuis l'iPhone."
        }
        if Motif(#"(?:orso[ ,]*)?(?:rallume|remets|reactive|active) (?:le |ton )?micro|micro on"#).entier(s) {
            try? FileManager.default.removeItem(at: dossier.appendingPathComponent("micro_coupe"))
            return "Micro rallumé."
        }
        if ["ferme le canal d'essai", "coupe le canal d'essai", "arrete les essais"].contains(s) {
            try? FileManager.default.removeItem(at: dossier.appendingPathComponent("canal"))
            canalFerme = true
            return "Canal d'essai fermé : plus aucune consigne ne passe par le dossier."
        }
        if ["eteins toi", "eteins-toi", "eteins pilote", "arrete pilote", "ferme pilote", "quitte pilote", "desactive toi", "eteins orso", "quitte orso"].contains(s) {
            if testEnCours { return "(essai) Orso ne s'éteint pas par le canal d'essai." }
            try? FileManager.default.removeItem(at: dossier.appendingPathComponent("actif"))      // le gardien ne le relance plus
            Task { await systeme.eteindreOrso() }
            return "Orso s'éteint. Pour le rallumer, ouvre l'app Orso."
        }
        if ["nouvelle conversation", "on recommence a zero", "change de sujet", "autre chose"].contains(s) {
            await fermerConversation(resumer: true)
            souvenirs.nouveauFil()
            return "Nouvelle conversation. Je garde un résumé de la précédente : dis « reviens à ce qu'on faisait » pour y revenir."
        }
        if Motif(#"(?:oublie|efface) (?:ca|cela|tout ca|ce qu'on vient de (?:se )?dire|cette conversation|la conversation)"#).entier(s) {
            if testEnCours { return "(essai) la mémoire ne s'efface pas par le canal d'essai." }
            await fermerConversation()
            souvenirs.oublierFil()
            _ = recettes.gerer("oublie la derniere procedure")          // une procédure tout juste retenue part avec
            return "Oublié : cette conversation est effacée de ma mémoire."
        }
        if Motif(#"(?:efface|vide|supprime|oublie) (?:toute )?(?:ma|ta|la) memoire|oublie tout|efface tout ce que tu sais(?: de moi)?"#).entier(s) {
            if testEnCours { return "(essai) la mémoire ne s'efface pas par le canal d'essai." }
            await fermerConversation()
            souvenirs.toutEffacer()
            memoire.toutEffacer()
            irritants.toutEffacer()              // le journal de l'audit contient aussi des bouts de tes phrases
            AuditVisuel.toutEffacer(dossier)     // et les captures de la bulle prises à tes remarques
            histoire.removeAll()
            entendus.removeAll()
            return "Mémoire effacée : conversations, résumés, souvenirs, tâches récentes, journal des anomalies et captures de la bulle. (Routines et procédures gardées : « oublie toutes les procédures ».)"
        }
        if ["ou en es-tu", "ou tu en es", "etat", "tu en es ou"].contains(s) {
            let fait = histoire.last(where: { $0.qui == "claude" || $0.qui == "action" })?.texte ?? "rien pour l'instant"
            let debut = accord.map { "J'attends ton accord : " + $0.texte } ?? (actif ? "En cours" : "Terminé")
            return "\(debut). Dernier point : \(fait.prefix(200))"
        }
        if SIGNALEMENT.trouve(s) {
            let precedente = histoire.dropLast().last(where: { $0.qui == "toi" })?.texte ?? "(aucune)"
            let reponse = histoire.last(where: { $0.qui != "toi" })?.texte ?? ""
            irritants.noter("signalement", "phrase précédente : \(precedente)" + (reponse.isEmpty ? "" : " — réponse d'Orso : \(reponse)"))
            return "Noté comme problème : il sera examiné dans l'audit quotidien."
        }
        // canal d'essai : rien n'est écrit dans la mémoire, les routines ou les procédures
        if testEnCours,
           Motif(#"^(?:retiens|souviens|rappelle-toi|n'oublie pas|oublie|apprends|enregistre|garde|supprime la routine|oublie la routine)"#).trouve(s) {
            return "(essai) rien n'est retenu ni oublié par le canal d'essai."
        }
        if let m = memoire.gerer(texte) { return m }
        let ctx = await contexteLocal()
        return routines.gerer(texte, ctx) ?? recettes.gerer(texte)
    }

    /// Réglages de confidentialité à la voix. Seul l'utilisateur les change : jamais le canal d'essai, jamais l'IA.
    func reglageConfidentialite(_ s0: String) -> String? {
        let s = Motif(#"^(?:orso|hey orso)[ ,]*"#).remplacer(s0, par: "").trimmingCharacters(in: CharacterSet(charactersIn: " .!?"))
        if Motif(#"(?:quel (?:est le |est ton )?mode(?: de confidentialite)?|confidentialite|mode de confidentialite|"#
                 + #"qu'est-ce que tu envoies(?: a claude)?|qu'envoies-tu a claude)"#).entier(s) {
            return "Confidentialité : \(politique.resume())."
        }
        enum Voulu { case mode(ModeConfidentialite), captures(Bool) }
        var voulu: Voulu?
        if Motif(#"(?:passe en |mode |active le mode )?local strict|(?:ne passe plus|n'utilise plus) (?:par )?claude|(?:reste|travaille) en local(?: seulement)?"#).entier(s) {
            voulu = .mode(.localStrict)
        } else if Motif(#"(?:passe en |mode )?(?:cloud )?(?:au )?cas par cas|(?:mode )?cloud ponctuel|demande(?:-moi)? avant (?:d'utiliser |de passer par )?claude"#).entier(s) {
            voulu = .mode(.cloudPonctuel)
        } else if Motif(#"(?:autorise|active|utilise) claude|(?:passe en |mode )?cloud autorise"#).entier(s) {
            voulu = .mode(.cloudAutorise)
        } else if Motif(#"(?:autorise|accepte) (?:toujours )?les captures(?: d'ecran)?(?: pour claude)?"#).entier(s) {
            voulu = .captures(true)
        } else if Motif(#"(?:interdis|refuse|bloque|n'envoie plus) les captures(?: d'ecran)?(?: (?:pour|a) claude)?"#).entier(s) {
            voulu = .captures(false)
        }
        guard let v = voulu else { return nil }
        if testEnCours { return "(essai) les réglages de confidentialité ne se changent pas par le canal d'essai." }
        switch v {
        case .mode(let m):
            politique.choisirMode(m)
            switch m {
            case .localStrict: return "Local strict : plus rien ne part chez Claude. Je fais seulement les commandes locales."
            case .cloudPonctuel: return "Au cas par cas : je te demanderai avant chaque envoi à Claude (Anthropic)."
            case .cloudAutorise: return "Claude autorisé pour tes demandes et le texte des fenêtres. Les captures d'écran restent soumises à ton accord."
            }
        case .captures(let oui):
            if politique.mode != .cloudAutorise { politique.choisirMode(.cloudAutorise) }
            politique.autoriserCaptures("anthropic", oui)
            return oui ? "Captures autorisées pour Claude : je ne te le demande plus."
                       : "Captures interdites : Claude travaille avec le texte des fenêtres seulement."
        }
    }

    // MARK: file de travail

    func envoyer(_ t: Travail) {
        enFile += 1
        numeroTravail += 1
        signaler()
        entree.yield((numeroTravail, t))
    }

    /// Jette les ordres et gestes encore en file (« stop », Échap).
    public func viderFile() { ignorerJusqua = numeroTravail }

    func boucleTravail() async {
        for await (n, t) in file {
            if n <= ignorerJusqua {
                enFile -= 1
                continue
            }
            do {
                switch t {
                case .ia(let texte, let ignorable): await commencer(texte, ignorable: ignorable)
                case .ordres(let o): try await executerOrdres(o)
                case .geste(let g): try await faireGeste(g)
                }
            } catch is Interrompu {
            } catch {
                irritants.noter("outil_echec", "ordre local : \(error)")
                dire(.systeme, "Pas fait : \(error)")
            }
            enFile -= 1
            signaler()
        }
    }

    /// Une demande pour le cerveau : tâche neuve, ou précision si une tâche tourne déjà.
    func commencer(_ texte: String, ignorable: Bool = false) async {
        if actif { return await preciser(texte) }
        guard let c = await cerveauDisponible(texte), iaPermise(c) else {
            return dire(.systeme, "Pas d'IA permise pour cette demande en mode \(politique.mode.nom).")
        }
        actif = true                 // avant la tâche : une phrase qui arrive maintenant est une précision
        ecoute?.occupe = true
        tache = Task { await self.lancer(texte, c, ignorable: ignorable) }
    }

    // MARK: une tâche avec le cerveau

    /// `ignorable` : la phrase vient de la voix, sans le nom d'Orso (seule une telle phrase peut être ignorée).
    func lancer(_ consigne: String, _ candidat: Cerveau, ignorable: Bool = false) async {
        actif = true
        ecoute?.occupe = true
        repartir()
        let id = hexAleatoire()
        tacheId = id
        dites = [consigne] + memoire.notes.filter { $0.valide && $0.auto != true }.map(\.texte)
        paroles = [consigne]
        trace = []; rejouable = true; precisions = []; corrige = false; dernierOutilEchoue = false
        ignoree = false; actionsFaites = 0; glissersSouris = 0; glissersIncertains = 0
        phraseIgnorable = ignorable; fichiersEcrits = []; attentesVides = 0; journalRapide = []; outilsRapide = 0
        mesuresTour = []; debutTour = nil; finOutil = nil; reflexionFin = 0
        consignesTache = consignesNouvelles; consignesNouvelles = []
        tempsReel = false; rapideActif = false; rapideUtilise = false; bascule = nil
        changementVuLe = nil; latencesCoups = []; coupsLentsNotes = 0; empreinteVue = nil
        if zoneSuivie != nil, let c = captureEntiere { derniereCapture = c }      // une nouvelle tâche repart de l'écran entier
        zoneSuivie = nil
        let simple0 = simplifier(consigne)
        let continuation = SUITE_COURTE.entier(simple0)
        modeAnalyse = DemandeAvis.estAvis(simple0) || (continuation && !SUITE_ACTION.entier(simple0))
        if !testEnCours { souvenirs.noterTache(consigne) }
        vueDerniere = nil; vus = [:]
        derniereReponse = ""
        var issue = "arrêtée", reussi = false
        let debut = horloge()
        signaler()
        do {
            var demande = consigne
            if !consigne.contains("\n"), let (cle, etapes) = recettes.trouver(consigne) {
                rejouable = false
                let note = try await rejouer(cle, etapes)
                if note == nil && precisions.isEmpty {
                    derniereReponse = "Fait sans IA, comme la dernière fois."
                    dire(.fin, "Fait sans IA en \(duree(debut)), comme la dernière fois.")
                    return await finir(id, consigne, "terminée sans IA (procédure apprise)", reussi: false)
                }
                demande = consigne + "\n\n[Note du système] " + (note ?? "procédure rejouée en entier.")
            }
            await attendreFinAnticipation()          // un cerveau ne mène qu'un tour à la fois
            let principal = await prendreSession(candidat)
            prechauffe = nil                         // préchauffé : c'est maintenant la conversation qui le garde
            // temps réel (jeu, réflexes, « vite ») : le cerveau rapide mène la tâche, gardé chaud pour la conversation
            tempsReel = Pilote.intentionRapide(consigne) || (derniereTacheRapide && Pilote.suiteRapide(consigne))
            var cerveau = principal
            if tempsReel, !modeAnalyse, let r = await prendreRapide(principal) {
                cerveau = r
                rapideActif = true
                rapideUtilise = true
            }
            if let f = cerveau.fournisseurDistant {
                guard await obtenir([.d1, .d2], cerveau, "envoyer ta demande et le texte de la fenêtre active à \(nomFournisseur(f))") else {
                    dire(.systeme, "Rien n'a été envoyé à \(nomFournisseur(f)) : " + decision(cerveau, [.d1, .d2]).raison + ".")
                    return await finir(id, consigne, "refusée (confidentialité)", reussi: false)
                }
            }
            let detail = ReponseOrso.detailDemande(consigne)
            if modeAnalyse {
                demande += "\n\n[Mode analyse] L'utilisateur demande ton avis ou une explication : regarde ce qu'il faut (ouvrir, faire défiler), "
                    + (detail ? "puis réponds de façon complète, concrète et structurée (ce qui va, ce qui ne va pas, quoi changer exactement, avec le texte proposé). "
                              : "puis donne l'essentiel en 2 ou 3 phrases (ce qui ne va pas, quoi changer exactement) ; le détail seulement s'il le demande. ")
                    + "Ne modifie RIEN (aucune écriture, aucun enregistrement, aucun déplacement)."
            }
            if !consignesTache.isEmpty {
                demande += "\n\n[Consigne de l'utilisateur, déjà enregistrée avec ses mots] " + consignesTache.map { "« \($0) »" }.joined(separator: " ; ")
                    + " : applique-la dès maintenant, sans la ré-enregistrer ni en reparler (Orso a déjà dit « C'est noté. »)."
            }
            if continuation {
                demande += "\n\n[Suite] Phrase courte : c'est la suite de la conversation en cours. Réponds dans ce contexte ; "
                    + "n'entreprends aucune nouvelle action qu'on ne t'a pas demandée."
            }
            // préparé en silence à la fin de la tâche précédente : servi tout de suite si la demande y correspond
            if let p = preparation, horloge().timeIntervalSince(p.quand) < Pilote.SESSION_CERVEAU {
                demande += "\n\n[Préparé en avance, en silence] « \(p.texte) » : si la demande y correspond, réponds tout de suite avec, sans le refaire."
            }
            preparation = nil
            // une tâche précédente menée par le cerveau rapide : le principal sait ce qu'il a fait (« pourquoi ce coup ? »)
            if let r = resumeRapide {
                let note = "\n\n[Ce qu'a fait le cerveau rapide d'Orso à la tâche précédente] " + r
                if !rapideActif { demande += note; resumeRapide = nil }
            }
            let demandePrincipal = demande
            if rapideActif { demande += "\n\n" + Pilote.NOTE_RAPIDE }
            var message = try await premierMessage(contexteConversation(consigne, premier: premierTour(cerveau)), demande, cerveau)
            // dernière barrière : une image ne part que si la politique la permet pour CE cerveau
            if message.contains(where: { if case .image = $0 { return true }; return false }), !decision(cerveau, [.d1, .d2, .d3]).ok {
                throw ErreurOutil("Confidentialité : capture non autorisée. Rien n'a été envoyé.")
            }
            enTour = true
            derniereActivite = horloge()
            debutTour = horloge()
            var texte: String
            do {
                texte = try await cerveau.tour(message, outils: self, surTexte: { [weak self] t in
                    Task { await self?.recu(t) }
                })
            } catch let e as ErreurCerveau where rapideActif && actionsFaites == 0 && !arrete && Pilote.repliRapidePermis(e) {
                // le cerveau rapide n'a pas démarré (modèle refusé, vieux Claude Code…) : le principal fait la même demande
                irritants.noter("mode_rapide", "cerveau rapide indisponible (\(e.sorte.rawValue)) : le cerveau principal reprend")
                await fermerRapide(indisponible: true)
                cerveau = principal
                rapideActif = false
                message = try await premierMessage(contexteConversation(consigne, premier: premierTour(principal)), demandePrincipal, principal)
                texte = try await principal.tour(message, outils: self, surTexte: { [weak self] t in
                    Task { await self?.recu(t) }
                })
            }
            // `mode_rapide` : le cerveau qui finit son tour passe la main (deux passages au plus par tâche)
            var passages = 0
            while let b = bascule, !arrete, passages < 2 {
                bascule = nil
                passages += 1
                marquerTourFait(cerveau)
                let note: String
                switch b {
                case .versRapide(let r):
                    cerveau = r; rapideActif = true; rapideUtilise = true
                    note = "[Mode rapide] Le cerveau principal te passe la main pour cette tâche temps réel : mène-la jusqu'au bout. " + Pilote.NOTE_RAPIDE
                case .versPrincipal:
                    cerveau = principal; rapideActif = false
                    note = "[Retour du cerveau rapide] Il a fini sa part (« \(texte.prefix(200)) ») : reprends la demande à partir de l'écran actuel. "
                        + resumeDuRapide(conclusion: nil)
                    journalRapide = []; outilsRapide = 0
                }
                message = try await messageRelais(consigne, note, cerveau)
                texte = try await cerveau.tour(message, outils: self, surTexte: { [weak self] t in
                    Task { await self?.recu(t) }
                })
            }
            reflexionFin = max(0, horloge().timeIntervalSince(finOutil ?? debutTour ?? horloge()))
            // la phrase ne lui était pas adressée (film, télé, quelqu'un d'autre) : ni réponse, ni bulle, ni voix. Seulement
            // pour une phrase entendue sans le nom d'Orso, sans précision ni action dans la tâche (jamais un texte tapé)
            if !arrete, peutIgnorer, ignoree || ReponseOrso.ignoree(texte, actions: actionsFaites) {
                enTour = false
                marquerTourFait(cerveau)
                derniereActivite = horloge()
                derniereReponse = ""
                phraseIgnoree(consigne)
                return await finir(id, consigne, "ignorée (pas pour Orso)", reussi: false, ignoree: true)
            }
            // jamais « je ne vois pas ma bulle » ni « dessinée par l'appli, hors de mes captures » (avant la relance
            // d'abandon : « je ne peux pas la régler » sur la bulle n'est pas un abandon, c'est noté pour la mise à jour)
            let net = ReponseOrso.sansExcuseBulle(texte, phrase: consigne)
            if net != texte {
                irritants.noter("bulle_excuse", "réponse sur la bulle remplacée par « \(ReponseOrso.MISE_A_JOUR) »")
                texte = net
            }
            // une analyse demandée en détail mérite une vraie réponse ; « j'ai regardé » n'en est jamais une ;
            // un abandon après un seul essai : d'autres voies
            let nonReponse = Motif(#"^(?:j'ai (?:regarde|lu|vu|verifie)|c'est (?:fait|regarde)|ok|d'accord)\b"#).debut(simplifier(texte)) && texte.count < 120
            if modeAnalyse && !arrete && ((detail && texte.count < 200 && !texte.contains("\n")) || nonReponse) {
                texte = try await cerveau.tour([.texte("[Système] Ta réponse est trop courte : l'utilisateur veut ton avis. "
                    + (detail ? "Donne-le maintenant, complet et structuré : ce qui va, ce qui ne va pas, quoi changer exactement (texte proposé). "
                              : "Donne-le maintenant en 2 ou 3 phrases : ce qui ne va pas et quoi changer exactement (texte proposé). ")
                    + "Ne modifie rien.")],
                    outils: self, surTexte: { _ in })
            } else if !modeAnalyse && !arrete && ABANDON.trouve(simplifier(texte)) {
                irritants.noter("abandon", "après un essai (relancé vers d'autres voies) : « \(consigne) » (réponse de \(texte.count) caractères, contenu non gardé)")
                texte = try await cerveau.tour([.texte("[Système] Ne rends pas la main après un seul échec : essaie au moins deux autres voies "
                    + "(glisser par l'appli elle-même, lien direct, raccourci clavier, menu de l'appli). Si tu dois vraiment t'arrêter, dis précisément "
                    + "ce qui bloque et ce que l'utilisateur peut faire.")], outils: self, surTexte: { _ in })
            }
            enTour = false
            marquerTourFait(cerveau)
            derniereActivite = horloge()
            try verifier()
            if !detail && texte.count > ReponseOrso.PAVE {
                irritants.noter("reponse_longue", "\(texte.count) caractères sans détail demandé (« \(consigne.prefix(80)) »)")
            }
            if !texte.isEmpty && texte != derniereReponse { dire(.claude, texte) }
            if texte.trimmingCharacters(in: .whitespaces).hasSuffix("?") {
                // Orso pose une question : la réponse arrive sans redire son nom, dans la même conversation
                ecoute?.ouvrirSession(Attention.SESSION)
            }
            if !testEnCours { souvenirs.noter("orso", texte.isEmpty ? "C'est fait." : texte) }
            if ABANDON.trouve(simplifier(texte)) { irritants.noter("abandon", "définitif : « \(consigne) » (réponse de \(texte.count) caractères, contenu non gardé)") }
            issue = texte.isEmpty ? "terminée" : texte
            // réussite = une action menée à bout : ni analyse, ni abandon, ni dernier outil en échec
            reussi = !modeAnalyse && !ABANDON.trouve(simplifier(texte)) && !dernierOutilEchoue
            dire(.fin, "Terminé en \(duree(debut)).")
        } catch is Interrompu {
        } catch is CancellationError {
        } catch {
            enTour = false
            issue = "échec : \(error)"
            if !arrete {
                irritants.noter("erreur_cerveau", "\((rapideActif ? sessionRapide : session)?.identifiant ?? candidat.identifiant) : \(error)")
                dire(.systeme, "Arrêt : \(String(describing: error).prefix(400))")
                if !testEnCours { souvenirs.noter("orso", "Arrêt : " + String(String(describing: error).prefix(200))) }
                if rapideActif {
                    await fermerRapide(indisponible: true)   // le principal (et son contexte) reste : il reprendra la suite
                } else {
                    await fermerConversation()       // la conversation repartira avec le contexte de la mémoire locale
                }
            }
        }
        await finir(id, consigne, issue, reussi: reussi)
    }

    func duree(_ debut: Date) -> String {
        let s = Int(horloge().timeIntervalSince(debut))
        return s < 60 ? "\(s) s" : "\(s / 60) min \(String(format: "%02d", s % 60))"
    }

    func recu(_ t: String) {
        // « Ça vient du film, je ne fais rien » n'est jamais montré, même en cours de route (phrase ignorable seulement)
        let cache = ignoree || (peutIgnorer && ReponseOrso.ignoree(t, actions: 1))
        if enTour && !cache && !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { dire(.claude, t) }
    }

    /// La phrase de cette tâche peut encore être jugée « pas pour Orso » : entendue à la voix sans son nom, et rien fait
    /// depuis (aucun outil, aucune précision de l'utilisateur).
    var peutIgnorer: Bool { phraseIgnorable && actionsFaites == 0 && !corrige }

    /// Le cerveau a jugé que la phrase ne lui était pas adressée : rien à l'écran ni à voix haute, seulement l'irritant.
    func phraseIgnoree(_ phrase: String) {
        let diag = diagnosticActif(dossier, maintenant: horloge())
        // vie privée : souvent la phrase d'un tiers (film, télé) ; son texte seulement en diagnostic
        irritants.noter("pas_pour_moi", "l'IA a jugé la phrase non adressée à Orso (\(phrase.count) caractères)" + (diag ? " — \(phrase.prefix(120))" : ""))
        ecoute?.rejeterVoix()                 // une réplique de film ne sert jamais à apprendre ta voix
        voyant.cacherBulle()                  // la phrase entendue s'efface, rien d'autre ne s'affiche
        if !testEnCours { souvenirs.retirerDerniere(qui: "toi", phrase) }
        dernierEtat = ""
    }

    /// Latence par tour (réflexion de l'IA entre deux outils, durée de chaque outil) : notée pour l'audit quand elle
    /// est lente (un coup d'échecs prenait 8 à 10 s le 23/12).
    func noterLatenceTours() {
        guard mesuresTour.count >= 2 else { return }
        let reflexions = mesuresTour.map(\.reflexion) + [reflexionFin]
        let moyenne = reflexions.reduce(0, +) / Double(reflexions.count), maxi = reflexions.max() ?? 0
        guard moyenne > 3 || maxi > 6 else { return }
        var parOutil: [String: (n: Int, t: Double)] = [:]
        for m in mesuresTour { let x = parOutil[m.outil] ?? (0, 0); parOutil[m.outil] = (x.n + 1, x.t + m.duree) }
        let outils = parOutil.sorted { $0.value.n != $1.value.n ? $0.value.n > $1.value.n : $0.key < $1.key }.prefix(5)
            .map { "\($0.key) ×\($0.value.n) " + String(format: "%.1f s", $0.value.t / Double($0.value.n)) }.joined(separator: ", ")
        irritants.noter("latence_tours", String(format: "%d appels d'outils ; réflexion de l'IA %.1f s par tour en moyenne (max %.1f s) ; ",
                                                mesuresTour.count, moyenne, maxi) + "outils : " + outils + (testEnCours ? " (essai)" : ""))
    }

    /// Garde la conversation en cours (contexte conservé) ; en ouvre une avec le candidat sinon.
    func prendreSession(_ candidat: Cerveau) async -> Cerveau {
        if let s = session {
            if iaPermise(s) { return s }
            await fermerConversation()
        }
        session = candidat
        premierTourFait = false
        return candidat
    }

    func finir(_ id: String, _ consigne: String, _ issue: String, reussi: Bool, ignoree: Bool = false) async {
        enTour = false
        if issue == "arrêtée" { precisions.removeAll() }
        politique.oublierTache(id)               // un accord ponctuel ne survit pas à sa tâche
        tacheId = nil
        noterLatenceTours()
        resumerCoups()
        resumerReaction()
        if rapideUtilise { rapideLe = horloge() }
        derniereTacheRapide = tempsReel || rapideUtilise
        // la tâche finie par le cerveau rapide : ce qu'il a fait est gardé pour le prochain tour du principal
        if rapideActif, !journalRapide.isEmpty || outilsRapide > 0 {
            let r = resumeDuRapide(conclusion: issue)
            resumeRapide = String(((resumeRapide.map { $0 + " Puis : " } ?? "") + r).suffix(1200))
        }
        let anticiper = await peutAnticiper(reussi: reussi, ignoree: ignoree, reponse: issue)
        rapideActif = false; tempsReel = false; bascule = nil
        if !testEnCours {          // le canal d'essai n'écrit rien dans la mémoire ni dans le fil
            souvenirs.noterTache(nil)
            if !ignoree {          // une phrase de film n'est pas une tâche
                memoire.noterTache(consigne, issue: issue)
                souvenirs.noterEcran(appli: vueDerniere?.appli, page: vueDerniere?.fenetre, resultat: String(issue.prefix(200)))
            }
        }
        modeAnalyse = false
        // une procédure qui a marché et se rejoue sans risque est gardée en silence (plus de « dis retiens ») :
        // la prochaine fois, elle est refaite sans IA ; « oublie cette procédure » l'efface
        if reussi && !testEnCours && !corrige && rejouable && !trace.isEmpty && recettes.proposer(consigne, trace) != nil {
            recettes.retenir()
        }
        actif = false
        ecoute?.occupe = false
        tache = nil
        derniereActivite = horloge()
        if !suite.isEmpty && !arrete { envoyer(.ia(suite.removeFirst(), ignorable: false)) }
        else if anticiper { lancerAnticipation() }   // en silence : ce qu'il demandera probablement ensuite
        signaler()
    }

    /// Ce que le cerveau reçoit en plus de la demande : au début d'une session, la mémoire validée et le fil
    /// de la conversation (s'il a moins de 30 min, même après un redémarrage) ; à chaque tâche, les 3 passages
    /// de l'historique les plus pertinents (« reviens à ce qu'on faisait » : la dernière conversation).
    func contexteConversation(_ consigne: String, premier: Bool? = nil) -> String {
        var b: [String] = []
        if premier ?? !premierTourFait {
            let m = memoire.contexte(consigne)
            if !m.isEmpty { b.append(m) }
            if souvenirs.filRecent(horloge()) {
                let f = souvenirs.texteFil()
                if !f.isEmpty { b.append("Conversation en cours (à continuer, rien à refaire) :\n" + f) }
            }
        }
        var passages = souvenirs.chercher(consigne, k: 3).filter { $0.conversation != souvenirs.fil.id }
        if passages.isEmpty, SOUVIENS.trouve(simplifier(consigne)), let d = souvenirs.derniere {
            passages = [Passage(texte: d.resume, date: d.fin, score: 0, conversation: d.id)]
        }
        if !passages.isEmpty {
            b.append("Souvenirs d'anciennes conversations (pour information) :\n"
                     + passages.map { "- (\(jour($0.date))) " + $0.texte.replacingOccurrences(of: "\n", with: " / ") }.joined(separator: "\n"))
        }
        return b.joined(separator: "\n\n")
    }

    func noterReponse(_ texte: String, de cerveau: String) {
        reponsesAffichees.append((BulleAffichee.propre(texte), cerveau))
        if reponsesAffichees.count > 12 { reponsesAffichees.removeFirst(reponsesAffichees.count - 12) }
    }

    /// Ce texte de carte est-il une réponse affichée par ce cerveau ?
    func reponseDe(_ carte: String, _ cerveau: String) -> Bool {
        let t = BulleAffichee.propre(carte)
        return !t.isEmpty && reponsesAffichees.contains { $0.cerveau == cerveau && $0.texte == t }
    }

    func premierMessage(_ contexte: String, _ demande: String, _ c: Cerveau) async throws -> [Bloc] {
        var texte = (contexte.isEmpty ? "" : "[Contexte]\n\(contexte)\n\n") + "[Demande]\n\(demande)"
        if let b = bulleAvant ?? voyant.bulleAffichee {
            let id = idConversation(c)
            texte += "\n\n" + b.resume(maintenant: horloge(), aLui: { self.reponseDe($0, id) })
        }
        bulleAvant = nil
        var photo: Photo?
        do {
            photo = try await lireVue()
        } catch is Interrompu {
            throw Interrompu()
        } catch {
            texte += "\n\n[Fenêtre active] illisible en texte : \(String(describing: error).prefix(200))"
        }
        if let p = photo, !p.pauvre { return [.texte(texte + "\n\n[Fenêtre active, lue en texte]\n" + p.texte())] }
        // on ne demande pas d'accord ici : le cerveau le demandera via `voir` s'il en a besoin
        guard decision(c, [.d1, .d2, .d3]).ok, c.prend_images else {
            return [.texte(texte + (photo.map { "\n\n[Fenêtre active, lue en texte]\n" + $0.texte() } ?? "")
                           + "\n\n[Écran] capture non transmise (confidentialité). Travaille avec `regarder`.")]
        }
        guard let img = try? await mains.capturer(zone: nil) else { return [.texte(texte)] }
        retenirCaptureEntiere(img)
        return [.texte(texte + "\n\n[Écran actuel]"), .image(jpeg: img.jpeg)]
    }

    public var etatConversation: (ouverte: Bool, cerveau: String?) { (session != nil, session?.nomAffiche) }
}
