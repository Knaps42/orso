import Foundation

// Passerelle entre le serveur local (Serveur/, protocole `MoteurServeur`) et le cœur d'Orso (`Pilote`).
// Port de ce que faisait `Pilote.websocket`, `siri`, `siri_voix`, `session`, `entendu` et `micro_app`
// (app/pilote_mac.py) : le serveur authentifie et achemine, la passerelle traduit vers le Pilote,
// qui garde TOUTES les protections (accords, confidentialité, zones privées).
//
// Règle du serveur : chaque appel rend la main vite. Les tâches sont lancées par le Pilote (file de
// travail), le son est mis en file et transcrit à part, la diffusion vers les téléphones passe par
// une file unique (ordre conservé).
//
// Assemblage (app Orso) :
//   let voyant = VoyantTelephones(bulle: bulleDeLApp)
//   let pilote = Pilote(mains: mains, voyant: voyant, systeme: …, cerveaux: routeur, oreille: oreille, dossier: …)
//   let passerelle = PasserelleServeur(pilote: pilote, voyant: voyant, jeton: jeton, oreille: oreille, ecran: filmeur, services: mac)
//   let serveur = ServeurOrso(moteur: passerelle, ressources: dossierDesPages)

// MARK: - dépendances fournies par le Mac

/// Images de l'écran pour les téléphones (écrit par Mac/ : capture continue + `Filmeur`).
public protocol SourceEcran: AnyObject, Sendable {
    /// Dernière image et son numéro de version. Appelé souvent : doit être immédiat.
    func imageCourante() -> (version: Int, image: (any ImageEcran)?)
    func nouveauFilmeur() -> (any Filmeur)?
    var ecrans: Int { get }
    /// Hauteur de l'écran montré, en points.
    var points: Double { get }
    var verrouille: Bool { get }
    /// Lancer la capture continue (filmer quand un téléphone regarde : `telephones.regardent()`).
    func demarrer(telephones: Telephones) async
}

/// Services du Mac utiles au serveur et hors de `Mains`.
public protocol ServicesServeur: AnyObject, Sendable {
    /// Presse-papiers du Mac (seulement sur appui du bouton du téléphone).
    func pressePapiers() async -> String
    /// Capture JPEG pour Siri, avec le bandeau `message` et, si `numeros`, les numéros des éléments (Mac/ : MainsMac.captureNumerotee).
    func captureSiri(message: String, numeros: Bool) async -> Data?
    /// Adresse du réseau privé (https://nom.ts.net), nil s'il n'est pas prêt.
    func adresseReseau() async -> String?
}

/// Assistant d'installation (/mac) : absent tant qu'il n'est pas porté.
public protocol AssistantInstallation: AnyObject, Sendable {
    func etat(telephones: Int) async -> ValeurJSON
    func action(_ quoi: String) async throws
}

// MARK: - le Voyant composite

/// Ce que le Pilote annonce va à la bulle de l'app ET aux téléphones (état, accords). Les lignes de
/// l'histoire en direct partent par l'observateur du Pilote (texte entier, comme avant).
public final class VoyantTelephones: Voyant, @unchecked Sendable {
    let bulle: Voyant?
    private let v = NSLock()
    private weak var _passerelle: PasserelleServeur?
    var passerelle: PasserelleServeur? {
        get { v.withLock { _passerelle } }
        set { v.withLock { _passerelle = newValue } }
    }
    public init(bulle: Voyant? = nil) { self.bulle = bulle }

    public func annoncer(_ a: Annonce) {
        bulle?.annoncer(a)
        switch a {
        case .accord, .etat: passerelle?.publier(.etat)
        default: break
        }
    }
    public func dire(_ texte: String) { bulle?.dire(texte) }
    public var parle: Bool { bulle?.parle ?? false }
    public func taire() { bulle?.taire() }
    public func interrompre(par entendu: String) { bulle?.interrompre(par: entendu) }
    public var bulleAffichee: BulleAffichee? { bulle?.bulleAffichee }
    public func cacherBulle() { bulle?.cacherBulle() }
}

// MARK: - oreille sur une file unique

/// L'oreille n'est pas faite pour plusieurs fils : tout passe par une file série.
final class FileOreille: @unchecked Sendable {
    let oreille: Oreille
    private let q = DispatchQueue(label: "orso.oreille")
    init(_ o: Oreille) { oreille = o }
    func faire<T>(_ f: @escaping (Oreille) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<T, Error>) in
            q.async { c.resume(with: Result { try f(self.oreille) }) }
        }
    }
}

enum Envoi: Sendable {
    case ligne(String, String)
    case etat
    case memoire
}

/// Micro du Mac SANS traitement vocal (pas d'annulation d'écho) : il entend Orso parler. Tant qu'Orso parle,
/// et 0,8 s après, ce qu'il entend est ignoré — sauf « stop ». Mesuré sur le son : le détecteur ne clôt une
/// phrase que 0,6 s après sa fin, d'où la marge totale de 1,4 s sur l'heure où l'événement sort.
struct SourdineMicro {
    static let MARGE: TimeInterval = 0.8
    static let FIN_PHRASE: TimeInterval = 0.6
    var derniereParole: TimeInterval = -.infinity

    /// À chaque morceau de son, avant de le donner à l'oreille.
    mutating func observer(parle: Bool, maintenant: TimeInterval) {
        if parle { derniereParole = maintenant }
    }

    /// L'événement passe-t-il ? (`maintenant` : heure du morceau de son qui l'a produit)
    func laisser(_ e: Oreille.Evenement, maintenant: TimeInterval) -> Bool {
        switch e {
        case .stop, .voixApprise, .inscription, .inscriptionRatee, .inscriptionArretee, .autre: return true
        default: return maintenant - derniereParole > SourdineMicro.MARGE + SourdineMicro.FIN_PHRASE
        }
    }
}

/// Un événement de l'oreille en attente du Pilote ; `generation` : nombre de « stop » déjà passés.
struct EvenementEnFile: Sendable {
    var evenement: Oreille.Evenement
    var micro: Micro
    var generation: Int
}

struct Son: @unchecked Sendable {
    var octets: Data
    var echantillons: [Float]? = nil      // déjà en Float 16 kHz (MicroMac)
    var telephone: ClientTelephone?      // nil : micro de l'app Orso (Mac)
}

// MARK: - la passerelle

public final class PasserelleServeur: MoteurServeur, @unchecked Sendable {
    public let pilote: Pilote
    public let jeton: String
    public let secretMCP: String?
    public let codeConsignes = hexAleatoire(6)
    let voyant: VoyantTelephones
    let oreille: FileOreille?
    let ecran: SourceEcran?
    let services: ServicesServeur?
    let assistant: AssistantInstallation?
    /// Siri attend au plus ~22 s la fin d'une tâche (il abandonne au-delà d'une trentaine de secondes).
    public var attenteSiri: Double = 22
    /// Pauses (attente Siri, capture) multipliées par ce facteur : réduit dans les essais.
    public var rythme: Double = 1

    private let v = NSLock()
    private var telephones: Telephones?
    private var microTelephone: ClientTelephone?
    private var etatDemande = false
    private var iaConnue = false
    private var taches: [Task<Void, Never>] = []
    private let envois: AsyncStream<Envoi>
    private let entreeEnvois: AsyncStream<Envoi>.Continuation
    private let sons: AsyncStream<Son>
    private let entreeSons: AsyncStream<Son>.Continuation
    // événements de l'oreille : file à part, dans l'ordre, sans limite (le son continue d'être écouté pendant
    // que le Pilote traite une phrase) ; « stop » ne fait pas la queue
    private let evenements: AsyncStream<EvenementEnFile>
    private let entreeEvenements: AsyncStream<EvenementEnFile>.Continuation
    private var stops = 0
    private var _sansTraitement: (@Sendable () -> Bool)?
    /// Le micro du Mac tourne sans traitement vocal (MicroMac.sansTraitement) : branché par le lancement.
    public var microSansTraitement: (@Sendable () -> Bool)? {
        get { v.withLock { _sansTraitement } }
        set { v.withLock { _sansTraitement = newValue } }
    }

    public init(pilote: Pilote, voyant: VoyantTelephones, jeton: String, oreille: Oreille? = nil, ecran: SourceEcran? = nil,
                services: ServicesServeur? = nil, assistant: AssistantInstallation? = nil,
                secretMCP: String? = Securite.jetonURL(32)) {
        self.pilote = pilote; self.voyant = voyant; self.jeton = jeton
        self.oreille = oreille.map(FileOreille.init); self.ecran = ecran; self.services = services
        self.assistant = assistant; self.secretMCP = secretMCP
        (envois, entreeEnvois) = AsyncStream<Envoi>.makeStream()
        // Mac trop lent : on sacrifie le son le plus ancien (500 paquets au plus)
        (sons, entreeSons) = AsyncStream<Son>.makeStream(bufferingPolicy: .bufferingNewest(500))
        (evenements, entreeEvenements) = AsyncStream<EvenementEnFile>.makeStream()
        voyant.passerelle = self
    }

    // MARK: diffusion vers les téléphones (une seule file : l'ordre est gardé)

    func publier(_ e: Envoi) {
        if case .etat = e {
            let deja = v.withLock { () -> Bool in
                if etatDemande { return true }
                etatDemande = true
                return false
            }
            if deja { return }          // un état est déjà en route : il sera à jour
        }
        entreeEnvois.yield(e)
    }

    func boucleEnvois() async {
        for await e in envois {
            guard let t = v.withLock({ telephones }) else { continue }
            switch e {
            case .ligne(let qui, let texte):
                await t.diffuser(["t": "log", "qui": .texte(qui), "texte": .texte(texte)])
            case .etat:
                v.withLock { etatDemande = false }
                await t.diffuser(await etat())
            case .memoire:
                await t.diffuser(["t": "memoire", "notes": await notesMemoire()])
            }
        }
    }

    // MARK: MCP

    public var outilsMCP: (any Outils)? { pilote }
    /// Les précisions de l'utilisateur sont déjà ajoutées aux résultats d'outils par le Pilote.
    public func prendreConsignes() async -> [String] { [] }

    // MARK: cycle de vie

    public func demarrage(telephones: Telephones) async {
        v.withLock { self.telephones = telephones }
        await pilote.observer { [weak self] qui, texte in
            guard let self, !texte.isEmpty else { return }
            self.publier(.ligne(qui, texte))
            if qui == "systeme" { self.publier(.memoire) }       // souvenir proposé, retenu, oublié
        }
        let a = Task<Void, Never> { [weak self] in await self?.boucleEnvois() }
        let b = Task<Void, Never> { [weak self] in await self?.boucleSons() }
        let c = Task<Void, Never> { [weak self] in await self?.boucleEvenements() }
        v.withLock { taches += [a, b, c] }
        await pilote.demarrer()
        await ecran?.demarrer(telephones: telephones)
        let ia = await pilote.iaConnue()
        v.withLock { iaConnue = ia }
    }

    public func extinction() async {
        await pilote.viderFile()
        await pilote.arreter()
        await pilote.fermerConversation()
        await pilote.arreterBoucles()
        entreeEnvois.finish()
        entreeSons.finish()
        entreeEvenements.finish()
        v.withLock { taches.forEach { $0.cancel() } }
    }

    // MARK: téléphone

    public func histoire() async -> [ValeurJSON] {
        await pilote.dernieresLignes.map { ["qui": .texte($0.qui), "texte": .texte($0.texte)] }
    }

    public func notesMemoire() async -> ValeurJSON {
        .tableau(await pilote.notes().map {
            ["id": .texte($0.id), "texte": .texte($0.texte), "sorte": .texte($0.sorte), "date": .texte($0.date), "valide": .booleen($0.valide)]
        })
    }

    /// Même forme que `Pilote.etat()` en Python : app/page.html marche sans changement.
    public func etat() async -> ValeurJSON {
        let p = await pilote.etatServeur()
        let inscrit = (try? await oreille?.faire { $0.voixConnue }) ?? false
        let points = ecran.map { $0.points > 1 ? $0.points : 900 } ?? 900
        var o: [String: ValeurJSON] = [
            "t": "etat", "ecrans": .nombre(Double(ecran?.ecrans ?? 1)), "points": .nombre(points),
            "verrouille": .booleen(ecran?.verrouille ?? false), "actif": .booleen(p.actif), "confirmer": .booleen(p.confirmer),
            "ia": .booleen(v.withLock { iaConnue } || p.session), "confidentialite": .texte(p.mode), "voix": .booleen(oreille != nil),
            "inscrit": .booleen(inscrit), "suite": .nombre(Double(p.suite)), "cout": .nul, "proposees": .nombre(Double(p.proposees)),
            "accord": .nul]
        if let a = p.accord { o["accord"] = ["id": .texte(a.id), "texte": .texte(a.texte)] }
        return .objet(o)
    }

    public func telephoneConnecte(_ t: ClientTelephone) async {
        let ia = await pilote.iaConnue()
        v.withLock { iaConnue = ia }
    }

    public func telephoneParti(_ t: ClientTelephone, restants: Int) async {
        v.withLock { if microTelephone == t { microTelephone = nil } }
        // en mode « confirmer », plus personne ne regarde : on ne continue pas seul
        if restants == 0, await pilote.confirmerTout {
            await pilote.viderFile()
            await pilote.arreter()
        }
    }

    public func instruction(_ texte: String, canal: CanalVoix) async throws {
        await pilote.instruction(texte, parVoix: canal == .mac)
    }

    public func arreter() async {
        await pilote.viderFile()
        await pilote.arreter()
    }

    public func repondreAccord(id: String, ok: Bool) async { await pilote.repondre(id, ok) }

    public func reglerConfirmer(_ oui: Bool) async {
        await pilote.reglerConfirmer(oui)
        publier(.etat)
    }

    public func micro(_ t: ClientTelephone, oui: Bool, direct: Bool) async throws {
        guard oui else {
            v.withLock { if microTelephone == t { microTelephone = nil } }
            return
        }
        guard let fo = oreille else {
            try? await t.envoyer(["t": "voix", "quoi": "erreur", "texte": "Reconnaissance vocale absente sur ce Mac."])
            return
        }
        v.withLock { microTelephone = t }
        // en tâche séparée : « stop » doit répondre pendant le chargement des modèles
        Task {
            do {
                try await fo.faire { try $0.charger() }
                try? await t.envoyer(["t": "voix", "quoi": "pret"])
            } catch {
                try? await t.envoyer(["t": "voix", "quoi": "erreur", "texte": .texte("Voix indisponible : \(error)")])
            }
        }
    }

    /// « Enregistrer ma voix » sur la page : 3 phrases courtes (celles affichées), inscrites tout de suite.
    /// (Sans ça, l'oreille apprend ta voix toute seule en conversation.)
    public func inscrireVoix(_ t: ClientTelephone) async {
        guard let fo = oreille, (try? await fo.faire { $0.demarrerInscription() }) == true else {
            try? await t.envoyer(["t": "voix", "quoi": "inscription", "fait": 4, "texte": "Reconnaissance vocale absente sur ce Mac."])
            return
        }
        try? await t.envoyer(["t": "voix", "quoi": "inscription", "fait": 1,
                              "texte": "Lis les trois phrases affichées, l'une après l'autre."])
    }

    public func oublierVoix() async throws {
        _ = try await oreille?.faire { $0.oublierVoix() }
        publier(.etat)
    }

    public func memoire(quoi: String?, id: ValeurJSON?) async throws {
        let ident = id?.texte ?? id?.enTexte ?? ""
        switch quoi {
        case "garder": await pilote.validerNote(ident)
        case "effacer": await pilote.effacerNote(ident)
        default: break
        }
        publier(.memoire)
        publier(.etat)
    }

    public func geste(_ m: ValeurJSON) async throws {
        func reel(_ k: String) throws -> Double {
            guard let x = m[k]?.reel else { throw ErreurOutil("'\(k)'") }
            return x
        }
        func point(_ k: String) throws -> Point {
            guard let t = m[k]?.tableau, t.count == 2, let x = t[0].reel, let y = t[1].reel else { throw ErreurOutil("'\(k)'") }
            return Point(x: x, y: y)
        }
        let g: Geste
        switch m["t"]?.texte ?? "" {
        case "clic": g = .clic(x: try reel("x"), y: try reel("y"), type: m["type"]?.texte)
        case "defiler": g = .defiler(x: m["x"]?.reel ?? 0.5, y: m["y"]?.reel ?? 0.5, n: Int(try reel("n")), m: Int(try reel("m")))
        case "glisser": g = .glisser(de: try point("de"), a: try point("a"))
        case "ecran_suivant": g = .ecranSuivant
        case "ecrire": g = .ecrire(String((m["texte"]?.enTexte ?? "").prefix(5000)))
        case "touche": g = .touche(m["texte"]?.enTexte ?? "", fois: m["n"]?.entier ?? 1)
        default: return
        }
        await pilote.geste(g)
    }

    public func sonTelephone(_ t: ClientTelephone, _ octets: Data) async {
        guard oreille != nil, v.withLock({ microTelephone == t }) else { return }
        entreeSons.yield(Son(octets: octets, telephone: t))
    }

    public func pressePapiers() async -> String { await services?.pressePapiers() ?? "" }

    // MARK: son → oreille → Pilote

    /// Int16 petit-boutiste 16 kHz mono → échantillons -1…1.
    static func echantillons(_ d: Data) -> [Float] {
        var x = [Float](repeating: 0, count: d.count / 2)
        d.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
            for i in 0..<x.count {
                let v = Int16(bitPattern: UInt16(b[2 * i]) | UInt16(b[2 * i + 1]) << 8)
                x[i] = Float(v) / 32768
            }
        }
        return x
    }

    func boucleSons() async {
        guard let fo = oreille else { return }
        var sourdine = SourdineMicro()
        for await s in sons {
            let x = s.echantillons ?? PasserelleServeur.echantillons(s.octets)
            // micro du Mac sans traitement vocal : il entend Orso ; on note quand Orso parle, sur ce morceau de son
            let brut = s.telephone == nil && (microSansTraitement?() ?? false)
            let instant = ProcessInfo.processInfo.systemUptime
            if brut { sourdine.observer(parle: voyant.parle, maintenant: instant) }
            let evts: [Oreille.Evenement]
            do {
                evts = try await fo.faire { try $0.entendre(x) }
            } catch {
                try? await s.telephone?.envoyer(["t": "voix", "quoi": "erreur", "texte": .texte("Voix indisponible : \(error)")])
                continue
            }
            let gardes = brut ? evts.filter { sourdine.laisser($0, maintenant: instant) } : evts
            for e in gardes {
                if let t = s.telephone, let j = PasserelleServeur.voixJSON(e) { try? await t.envoyer(j) }
            }
            await distribuer(gardes, micro: s.telephone == nil ? .mac : .iphone)
        }
    }

    /// « stop » part tout de suite au Pilote, même s'il est encore en train de traiter une phrase ; le reste va
    /// dans la file ordonnée. Ce qui y attendait encore avant un « stop » (phrase, provisoire) est jeté.
    func distribuer(_ evts: [Oreille.Evenement], micro: Micro) async {
        for e in evts {
            if e == .stop {
                v.withLock { stops += 1 }
                await pilote.evenementVoix(.stop, micro: micro)
            } else {
                entreeEvenements.yield(EvenementEnFile(evenement: e, micro: micro, generation: v.withLock { stops }))
            }
        }
    }

    func boucleEvenements() async {
        for await f in evenements {
            if f.generation < v.withLock({ stops }) {
                switch f.evenement {
                case .ordre, .partiel, .enSuspens, .presence: continue     // dit avant « stop » : annulé avec le reste
                default: break
                }
            }
            await pilote.evenementVoix(f.evenement, micro: f.micro)
        }
    }

    static func nomEvenement(_ e: Oreille.Evenement) -> String {
        switch e {
        case .ordre: return "ordre"
        case .presence: return "oui"
        case .stop: return "stop"
        case .ignore: return "ignore"
        case .autre: return "autre"
        case .enSuspens, .partiel: return "partiel"
        case .voixApprise, .inscription, .inscriptionRatee, .inscriptionArretee: return "inscription"
        case .finSession: return "fin"
        }
    }

    /// Ce que la page du téléphone affiche d'un événement de l'oreille (message « voix »).
    static func voixJSON(_ e: Oreille.Evenement) -> ValeurJSON? {
        switch e {
        case .ordre(let t, let sur, _): return ["t": "voix", "quoi": "ordre", "texte": .texte(t), "sur": .booleen(sur)]
        case .ignore(let t), .enSuspens(let t), .partiel(let t, _): return ["t": "voix", "quoi": .texte(nomEvenement(e)), "texte": .texte(t)]
        case .voixApprise: return ["t": "voix", "quoi": "inscription", "fait": 4, "texte": "C'est bon, je reconnais ta voix."]
        // la page affiche la phrase n° `fait` à lire (1 à 3) ; 4 = terminé
        case .inscription(let reste): return ["t": "voix", "quoi": "inscription", "fait": .nombre(Double(max(1, 4 - reste))),
                                              "texte": .texte("Encore \(reste) phrase\(reste > 1 ? "s" : "").")]
        case .inscriptionArretee(let echec):
            return ["t": "voix", "quoi": "inscription", "fait": 4,
                    "texte": .texte(echec ? "Je n'ai pas réussi à isoler ta voix : réessaie plus tard, au calme." : "Inscription annulée.")]
        case .inscriptionRatee: return ["t": "voix", "quoi": "inscription", "fait": 1,
                                        "texte": "Voix pas assez nette (bruit ?) : recommence les trois phrases."]
        case .finSession: return nil
        default: return ["t": "voix", "quoi": .texte(nomEvenement(e))]
        }
    }

    /// Une phrase déjà transcrite (dictée d'Apple) passe par la même décision que le son : est-ce pour Orso ?
    static func evenementTexte(_ o: Oreille, _ texte: String) -> Oreille.Evenement? {
        if estArret(texte) { return .stop }
        guard lisible(texte) else { return nil }
        let avis = o.attention.analyser(texte)
        if avis.finSession { return .finSession }
        guard avis.pourMoi else { return .ignore(texte) }
        if avis.phrase.isEmpty { return .presence }
        if estArret(avis.phrase) { return .stop }
        return .ordre(texte: avis.phrase, sur: false, nomme: avis.nomme)
    }

    // MARK: app Orso

    public func session(_ quoi: String) async -> Bool {
        if quoi == "stop" {
            await arreter()
            _ = try? await oreille?.faire { $0.attention.fermerSession() }
            return false
        }
        guard let fo = oreille else {
            await pilote.dire(.systeme, "La reconnaissance vocale n'est pas encore prête.")
            return false
        }
        return (try? await fo.faire { o -> Bool in
            let a = o.attention
            o.enVeille = false                       // ⌘⌘ réveille Orso s'il était en veille
            // le raccourci ⌘⌘ : c'est forcément toi, devant le Mac → conversation « de confiance » (apprend ta voix)
            if quoi == "fermer" || (quoi == "basculer" && a.enSession) { a.fermerSession() } else { a.raccourci() }
            return a.enSession
        }) ?? false
    }

    public func entendu(texte: String, partiel: Bool) async -> ValeurJSON {
        guard !texte.isEmpty, let fo = oreille else { return ["ok": false] }
        if partiel {
            await pilote.evenementVoix(.enSuspens(texte), micro: .mac)
            return ["ok": true]
        }
        let e = (try? await fo.faire { PasserelleServeur.evenementTexte($0, texte) }) ?? nil
        if let e { await pilote.evenementVoix(e, micro: .mac) }
        return ["ok": true, "quoi": e.map { .texte(PasserelleServeur.nomEvenement($0)) } ?? .nul]
    }

    public func ouvrirMicroApp() async -> Bool {
        guard let fo = oreille else { return false }
        return Oreille.installes(fo.oreille.modeles)
    }

    public func sonMicroApp(_ octets: Data) async { entreeSons.yield(Son(octets: octets, telephone: nil)) }
    public func fermerMicroApp() async {}

    /// Micro du Mac en direct (MicroMac, 16 kHz Float) : même file série que le reste de l'oreille.
    /// Appelé depuis le fil audio : ne bloque pas (le son le plus ancien est sacrifié si la file déborde).
    public func sonMac(_ x: [Float]) { entreeSons.yield(Son(octets: Data(), echantillons: x, telephone: nil)) }

    // MARK: Siri

    func dort(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(max(0, s * rythme) * 1e9)) }

    static func estStop(_ p: String) -> Bool { ["stop", "arrete", "arrete tout"].contains(simplifier(p)) }

    /// « Dis Siri, Orso » : exécute la phrase, attend un peu la fin et rend une réponse courte que Siri lit.
    public func siriVoix(_ phrase: String) async -> String {
        guard !phrase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "Je n'ai rien entendu." }
        if PasserelleServeur.estStop(phrase) {
            await arreter()
            return "Arrêté."
        }
        let depart = await pilote.dits
        await pilote.instruction(phrase)
        let fin = Date().addingTimeInterval(attenteSiri * rythme)
        await dort(0.5)
        while Date() < fin, await pilote.occupe, await pilote.accordEnAttente == nil { await dort(0.3) }
        let paroles = await pilote.lignesDepuis(depart).filter { $0.qui == "claude" || $0.qui == "systeme" }.map(\.texte)
        if let a = await pilote.accordEnAttente {
            return "J'attends ton feu vert, sur l'écran du Mac ou dans la page Orso : " + String(a.texte.prefix(160))
        }
        if await pilote.actif {
            return (paroles.last.map { String($0.prefix(200)) + " … " } ?? "") + "Je continue, je te tiens au courant à l'écran."
        }
        return paroles.last.map { String($0.prefix(400)) } ?? "C'est fait."
    }

    /// Raccourci Siri : exécute la phrase et rend la capture JPEG annotée (bandeau ; numéros pour « montre les boutons »).
    public func siriImage(_ phrase: String) async -> Data {
        var message: String
        let boutons = comprendre(phrase) == .elements
        if PasserelleServeur.estStop(phrase) {
            await arreter()
            message = "Arrêté."
        } else {
            let depart = await pilote.dits
            await pilote.instruction(phrase)
            let fin = Date().addingTimeInterval(3 * rythme)
            await dort(0.2)
            while Date() < fin, await pilote.enFile > 0, await !pilote.actif { await dort(0.1) }
            let lignes = await pilote.lignesDepuis(depart).filter { $0.qui != "toi" }.map(\.texte)
            if await pilote.actif {
                message = await pilote.confirmerTout ? "C'est parti. Ouvre la page pour valider chaque action."
                                                    : "C'est parti. Demande « où en es-tu » pour suivre."
            } else if boutons {
                message = "Dis « clique » suivi du numéro."
            } else {
                message = lignes.last.map { phraseCourte($0, limite: 100) } ?? "Fait."
            }
            await dort(boutons ? 0.2 : 1)
        }
        let numeros = boutons || message.contains("numéro (")
        if let d = await services?.captureSiri(message: message, numeros: numeros) { return d }
        return (try? await pilote.mains.capturer(zone: nil).jpeg) ?? Data()
    }

    public func adresseReseau() async -> String? { await services?.adresseReseau() }

    // MARK: assistant

    public var avecAssistant: Bool { assistant != nil }
    public func etatAssistant(telephones: Int) async -> ValeurJSON { await assistant?.etat(telephones: telephones) ?? [:] }
    public func actionAssistant(_ quoi: String) async throws {
        guard let a = assistant else { throw ErreurOutil("assistant absent") }
        try await a.action(quoi)
    }

    // MARK: images

    public func imageCourante() -> (version: Int, image: (any ImageEcran)?) { ecran?.imageCourante() ?? (0, nil) }
    public func nouveauFilmeur() -> (any Filmeur)? { ecran?.nouveauFilmeur() }
}

// MARK: - ce que la passerelle demande au Pilote

struct EtatPilote: Sendable {
    var actif: Bool, confirmer: Bool, session: Bool, mode: String, suite: Int, proposees: Int
    var accord: (id: String, texte: String)?
}

extension Pilote {
    public func observer(_ f: @escaping @Sendable (String, String) -> Void) { observateur = f }

    func etatServeur() -> EtatPilote {
        EtatPilote(actif: actif, confirmer: confirmerTout, session: session != nil, mode: politique.mode.rawValue,
                   suite: suite.count, proposees: memoire.notes.filter { !$0.valide }.count, accord: accordEnAttente)
    }

    /// Une IA est-elle joignable (conversation ouverte ou cerveau proposé par le routeur) ?
    func iaConnue() async -> Bool {
        if session != nil { return true }
        return await cerveaux.cerveauPour(tache: "") != nil
    }

    func notes() -> [Memoire.Note] { memoire.notes }
    func validerNote(_ id: String) { memoire.valider(id) }
    func effacerNote(_ id: String) { memoire.effacer(id) }

    public func reglerConfirmer(_ oui: Bool) { confirmerTout = oui }

    /// Lignes dites depuis le compteur `depart` (pour la réponse de Siri).
    func lignesDepuis(_ depart: Int) -> [(qui: String, texte: String)] {
        Array(histoire.suffix(min(max(0, dits - depart), histoire.count)))
    }
}
