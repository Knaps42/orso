import Foundation

// Installation et connexion d'une IA du catalogue quand l'utilisateur la choisit (menu « Cerveau » ou
// « utilise ChatGPT ») : la choisir vaut accord pour l'installer. Sans sudo (npm --prefix
// ~/.pilote-mac/outils, ou installeur officiel qui s'installe dans le dossier de l'utilisateur), puis
// connexion par la page officielle : l'utilisateur se connecte lui-même, Orso n'écrit jamais d'identifiant
// et ne lit jamais de jeton ; il détecte seulement la fin de la connexion (commande d'état officielle ou
// marqueur posé par l'assistant officiel). Progression courte dans la bulle ; en cas d'échec, une phrase qui
// dit pourquoi, et Orso reste sur l'IA d'avant (son choix n'est changé qu'une fois la nouvelle prête).

/// Ce qui dépend de macOS (navigateur, Terminal, applis). Faux en test.
public protocol SondesIA: AnyObject, Sendable {
    /// Ouvre une adresse dans le navigateur, sans prendre la fenêtre regardée si possible.
    func ouvrir(_ adresse: String)
    /// Ouvre un script `.command` dans Terminal (assistant de connexion interactif).
    func ouvrirTerminal(_ script: URL)
    /// Lance une application (chemin complet d'un .app).
    func ouvrirApp(_ chemin: String)
}

public final class GestionnaireIA: @unchecked Sendable {
    let contexte: ContexteCerveaux
    let routeur: RouteurCerveaux
    let sondes: SondesIA
    let lanceur: Lanceur
    let environnement: [String: String]
    let poste: CatalogueIA.Poste
    let memoireGo: Int
    let progression: @Sendable (String) -> Void
    let delaiConnexion: TimeInterval
    let pas: TimeInterval
    let existe: @Sendable (String) -> Bool
    private let v = NSLock()
    private var enCours: String?
    private var tache: Task<Void, Never>?

    public init(contexte: ContexteCerveaux, routeur: RouteurCerveaux, sondes: SondesIA, lanceur: Lanceur? = nil,
                environnement: [String: String] = ProcessInfo.processInfo.environment, puceApple: Bool, memoireGo: Int,
                progression: @escaping @Sendable (String) -> Void, delaiConnexion: TimeInterval = 600, pas: TimeInterval = 3,
                existe: @escaping @Sendable (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) {
        self.contexte = contexte; self.routeur = routeur; self.sondes = sondes; self.lanceur = lanceur ?? contexte.lanceur
        self.environnement = environnement
        self.poste = CatalogueIA.Poste(puceApple: puceApple, maison: environnement["HOME"] ?? NSHomeDirectory())
        self.memoireGo = memoireGo; self.progression = progression; self.delaiConnexion = delaiConnexion; self.pas = pas
        self.existe = existe
    }

    var maison: String { poste.maison }
    func trouve(_ nom: String) -> String? { trouverExecutable(nom, environnement: environnement) }

    public func etat(_ ia: IAProposee, lignes: [LigneCerveau]) -> EtatIA {
        CatalogueIA.etat(ia, lignes: lignes, poste: poste, trouve: trouve, existe: existe)
    }

    /// Nom de l'installation en cours, s'il y en a une.
    public var installationEnCours: String? { v.withLock { enCours } }

    /// Attend la fin de l'installation en cours (tests).
    public func attendre() async { await v.withLock { tache }?.value }

    /// « utilise Gemini » sans Gemini utilisable : la même chose que le menu. nil si la famille n'est pas au catalogue.
    public func pourFamille(_ f: FamilleCerveau) async -> String? {
        guard let ia = CatalogueIA.par(famille: f) else { return nil }
        return await choisir(ia)
    }

    /// L'IA a été choisie : prête → choisie ; sinon installation et connexion en arrière-plan. Rend la phrase à dire tout de suite.
    public func choisir(_ ia: IAProposee) async -> String {
        let lignes = await routeur.liste()
        let e = etat(ia, lignes: lignes)
        switch e {
        case .prete:
            let l = lignes.first { ia.correspond($0.id) && $0.disponible } ?? lignes.first { ia.correspond($0.id) }
            return await routeur.choisirCerveau(l?.id ?? "")
        case .incompatible(let r):
            return "\(ia.nom) n'est pas possible ici : \(r)."
        case .viaSite:
            if let s = ia.site { sondes.ouvrir(s) }
            return "\(ia.nom) n'a pas d'outil officiel qui marche avec ton forfait : j'ouvre son site, tu peux t'en servir directement. "
                + "Je reste sur \(await nomActuel(lignes))."
        case .aInstaller, .aConnecter:
            let plan = PlanIA.etapes(ia, etat: e, maison: maison, memoireGo: memoireGo)
            let pris = v.withLock { () -> String? in
                if let n = enCours { return n }
                enCours = ia.nom
                return nil
            }
            if let n = pris { return "J'installe déjà \(n) : un instant, je te dis quand c'est prêt." }
            let precedent = await nomActuel(lignes)
            let t = Task { [self] in
                await executer(ia, plan, precedent: precedent)
                v.withLock { enCours = nil }
            }
            v.withLock { tache = t }
            if e == .aInstaller, case .page = ia.installation { return "J'ouvre la page officielle de \(ia.nom) : installe-le, puis rechoisis-le." }
            return e == .aInstaller
                ? "D'accord, j'installe \(ia.nom) (\(ia.note)), puis je t'ouvre sa connexion officielle. Je reste sur \(precedent) en attendant."
                : "J'ouvre la connexion officielle de \(ia.nom) : connecte-toi avec ton compte, je m'occupe du reste."
        }
    }

    func nomActuel(_ lignes: [LigneCerveau]) async -> String {
        if let id = await routeur.choisi, let l = lignes.first(where: { $0.id == id }) { return l.nom }
        return "le choix automatique"
    }

    // MARK: exécution du plan

    func executer(_ ia: IAProposee, _ plan: [EtapeIA], precedent: String) async {
        var modele: String?
        do {
            for etape in plan {
                if let m = try await faire(etape, ia, modele: modele) { modele = m }
            }
        } catch {
            let raison = (error as? ErreurCerveau)?.message ?? String(describing: error)
            progression("\(raison) Je reste sur \(precedent).")
        }
    }

    /// Une étape ; rend le modèle téléchargé pour `.modeleLocal`.
    func faire(_ etape: EtapeIA, _ ia: IAProposee, modele: String?) async throws -> String? {
        switch etape {
        case .verifierNode(let min):
            guard let node = trouve("node") else {
                throw ErreurCerveau(.absent, "Il faut Node.js pour \(ia.nom), et je ne le trouve pas (nodejs.org).")
            }
            let r = await lanceur.executer(CommandeLancee(executable: node, arguments: ["--version"], environnement: environnementPropre(environnement, retirer: []), dossier: nil))
            let majeure = Int(r.sortie.trimmingCharacters(in: .whitespacesAndNewlines).dropFirst().split(separator: ".").first ?? "") ?? 0
            if majeure < min {
                throw ErreurCerveau(.absent, "\(ia.nom) demande Node.js \(min) ou plus, et ce Mac a la version \(majeure) (nodejs.org).")
            }
        case .lancer(let executable, let arguments, let variables, let message):
            guard let exe = executable.hasPrefix("/") ? executable : trouve(executable) else {
                throw ErreurCerveau(.absent, "Je ne trouve pas \(executable) pour installer \(ia.nom).")
            }
            progression(message)
            var env = environnementPropre(environnement, retirer: [])
            for (k, val) in variables { env[k] = val }
            try? FileManager.default.createDirectory(atPath: PlanIA.outils(maison: maison), withIntermediateDirectories: true)
            let r = await lanceur.executer(CommandeLancee(executable: exe, arguments: arguments, environnement: env, dossier: maison), delai: 900)
            if r.code != 0 {
                throw ErreurCerveau(.absent, "L'installation de \(ia.nom) a échoué (\(Self.derniereLigne(r.sortie, code: r.code))).")
            }
        case .telechargerApp(let url, let app):
            progression("Téléchargement de \(ia.nom) (application officielle)…")
            let dest = maison + "/Applications"
            let script = "set -e; d=$(mktemp -d); curl -fsSL \(Self.q(url)) -o \"$d/a.zip\"; mkdir -p \(Self.q(dest)); "
                + "ditto -x -k \"$d/a.zip\" \(Self.q(dest)); rm -rf \"$d\""
            let r = await lanceur.executer(CommandeLancee(executable: "/bin/bash", arguments: ["-c", script],
                                                          environnement: environnementPropre(environnement, retirer: []), dossier: nil), delai: 1800)
            guard r.code == 0, existe(dest + "/" + app) else {
                throw ErreurCerveau(.absent, "Le téléchargement de \(ia.nom) a échoué (\(Self.derniereLigne(r.sortie, code: r.code))).")
            }
        case .ouvrirApp(let app):
            guard let chemin = ["\(maison)/Applications/\(app)", "/Applications/\(app)"].first(where: existe) else {
                throw ErreurCerveau(.absent, "Je ne trouve pas l'application \(app).")
            }
            sondes.ouvrirApp(chemin)
        case .ouvrirPage(let url):
            sondes.ouvrir(url)
        case .verifierInstalle(let exe):
            guard trouve(exe) != nil else { throw ErreurCerveau(.absent, "\(ia.nom) s'est installé mais je ne trouve pas « \(exe) ».") }
        case .connexionNavigateur(let exe, let arguments):
            guard let chemin = trouve(exe) else { throw ErreurCerveau(.absent, "Je ne trouve pas \(ia.nom) pour la connexion.") }
            if await connecte(ia) { return nil }
            progression("J'ouvre la page de connexion officielle de \(ia.nom) dans ton navigateur : connecte-toi, je m'occupe du reste.")
            let l = lanceur, env = environnementPropre(environnement, retirer: [])
            Task.detached { _ = await l.executer(CommandeLancee(executable: chemin, arguments: arguments, environnement: env, dossier: nil), delai: 900) }
            try await attendreConnexion(ia)
        case .connexionTerminal(let exe, let arguments, let conseil):
            guard let chemin = trouve(exe), let agent = ia.agent else { throw ErreurCerveau(.absent, "Je ne trouve pas \(ia.nom) pour la connexion.") }
            if await connecte(ia) { return nil }
            let config = contexte.config(agent, nom: ia.nom, executable: chemin)
            let marqueur = RecetteAgent.marqueur(config)
            try? FileManager.default.removeItem(at: marqueur)
            let variables = RecetteAgent.par(identifiant: ia.cerveau ?? "").map { $0.variablesConnexion(config) } ?? [:]
            let script = PlanIA.scriptConnexion(nom: ia.nom, executable: chemin, arguments: arguments, variables: variables, conseil: conseil,
                                                marqueur: marqueur.path, chemin: dossiersOutils(maison: maison).joined(separator: ":"))
            let fichier = config.dossier.appendingPathComponent("connexion.command")
            try ecrirePrive(script, vers: fichier)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fichier.path)
            progression("J'ouvre la connexion officielle de \(ia.nom) dans Terminal : \(conseil)")
            sondes.ouvrirTerminal(fichier)
            try await attendreConnexion(ia)
        case .modeleLocal(let m):
            progression("Démarrage de \(ia.nom)…")
            let env = environnementPropre(environnement, retirer: [])
            var pret = false
            let fin = Date().addingTimeInterval(max(60, pas * 3))
            while Date() < fin {
                let r = await lanceur.executer(CommandeLancee(executable: "/usr/bin/curl", arguments: ["-sf", "http://127.0.0.1:11434/api/version"],
                                                              environnement: env, dossier: nil), delai: 5)
                if r.code == 0 { pret = true; break }
                try? await Task.sleep(nanoseconds: UInt64(pas * 1e9))
            }
            guard pret else { throw ErreurCerveau(.indisponible, "\(ia.nom) ne démarre pas.") }
            progression("Téléchargement du modèle \(m) (quelques Go : ça peut prendre un moment)…")
            let r = await lanceur.executer(CommandeLancee(executable: "/usr/bin/curl",
                                                          arguments: ["-sf", "-X", "POST", "http://127.0.0.1:11434/api/pull",
                                                                      "-d", #"{"model":"\#(m)","stream":false}"#],
                                                          environnement: env, dossier: nil), delai: 7200)
            guard r.code == 0 else { throw ErreurCerveau(.indisponible, "Le téléchargement du modèle \(m) a échoué.") }
            return m
        case .brancher:
            guard let entree = fabriquer(ia, modele: modele) else {
                if case .page = ia.installation { return nil }
                throw ErreurCerveau(.configuration, "\(ia.nom) est prêt, mais je ne sais pas encore m'en servir.")
            }
            await routeur.ajouter(entree)
            let phrase = await routeur.choisirCerveau(entree.cerveau.identifiant)
            progression("\(ia.nom) est prêt. " + phrase)
        }
        return nil
    }

    /// Déjà connecté (commande d'état officielle ou marqueur) : rien à ouvrir.
    func connecte(_ ia: IAProposee) async -> Bool {
        guard let e = fabriquer(ia, modele: nil) else { return false }
        return await raisonDe(e.cerveau) == nil
    }

    /// Attend la fin de la connexion faite par l'utilisateur : un cerveau neuf (sans cache) est sondé toutes les `pas` secondes.
    func attendreConnexion(_ ia: IAProposee) async throws {
        let fin = Date().addingTimeInterval(delaiConnexion)
        while Date() < fin {
            try? await Task.sleep(nanoseconds: UInt64(pas * 1e9))
            if await connecte(ia) { return }
        }
        throw ErreurCerveau(.nonConnecte, "La connexion à \(ia.nom) n'est pas terminée (\(Int(delaiConnexion / 60)) min) : rechoisis-la quand tu veux.")
    }

    /// Le cerveau de cette IA, construit à neuf.
    func fabriquer(_ ia: IAProposee, modele: String?) -> EntreeRouteur? {
        if let a = ia.agent, let exe = ia.executable {
            return AssemblageCerveaux.entreeAgent(a, chemin: trouve(exe), contexte: contexte)
        }
        if ia.cle == "ollama", let m = modele {
            let p = ProfilAPI.ollama(m)
            return EntreeRouteur(CerveauAPI(profil: p, transport: contexte.transport, coffre: contexte.coffre, consignes: contexte.consignes(p.nomAffiche)),
                                 cout: .gratuit, vitesse: .moyenne)
        }
        return nil
    }

    static func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    static func derniereLigne(_ sortie: String, code: Int32) -> String {
        let l = sortie.split(separator: "\n").last.map { String($0.prefix(120)) } ?? ""
        return masquerSecrets(l.isEmpty ? "code \(code)" : l)
    }
}
