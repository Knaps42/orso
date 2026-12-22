import Foundation

// Protocole du téléphone (page iPhone) sur /ws : portage fidèle de `Pilote.websocket` (app/pilote_mac.py).

/// Un téléphone connecté et authentifié.
public final class ClientTelephone: @unchecked Sendable, Hashable {
    public let id = UUID()
    public let ws: ConnexionWebSocket
    let images = FluxImages()
    private let v = NSLock()
    private var _iaApple = false
    /// La page de ce téléphone a le raccourci « OrsoIA » (IA d'Apple) : {"t":"ia_pret"}.
    public var iaApple: Bool {
        get { v.withLock { _iaApple } }
        set { v.withLock { _iaApple = newValue } }
    }

    init(ws: ConnexionWebSocket) { self.ws = ws }

    /// Message JSON vers ce téléphone seulement (événements de voix, presse-papiers…).
    public func envoyer(_ m: ValeurJSON) async throws { try await ws.envoyer(json: m) }

    public static func == (a: ClientTelephone, b: ClientTelephone) -> Bool { a.id == b.id }
    public func hash(into h: inout Hasher) { h.combine(id) }
}

/// Les téléphones connectés.
public actor Telephones {
    private var clients: [UUID: ClientTelephone] = [:]
    public init() {}

    public var nombre: Int { clients.count }
    public var tous: [ClientTelephone] { Array(clients.values) }

    /// Un téléphone au moins affiche l'écran (page ouverte et visible) : il faut filmer.
    public func regardent() async -> Bool {
        for c in clients.values where await c.images.pret { return true }
        return false
    }

    /// Téléphones prêts pour l'IA d'Apple (page ouverte, raccourci installé).
    public var prets: Int { clients.values.filter(\.iaApple).count }

    /// Demande aux téléphones prêts de lancer le raccourci « OrsoIA » (aucun texte dans ce message).
    /// Rend le nombre de téléphones prévenus.
    public func lancerIA() async -> Int {
        let liste = clients.values.filter(\.iaApple)
        var n = 0
        for c in liste where (try? await c.envoyer(["t": "ia"])) != nil { n += 1 }
        return n
    }

    func ajouter(_ c: ClientTelephone) { clients[c.id] = c }
    func retirer(_ c: ClientTelephone) { clients[c.id] = nil }

    /// Envoie à tous ; un téléphone qui ne répond pas en 3 s (veille, réseau coupé) est retiré et fermé.
    public func diffuser(_ m: ValeurJSON) async {
        let texte = m.serialiser()
        let liste = Array(clients.values)
        await withTaskGroup(of: (ClientTelephone, Bool).self) { g in
            for c in liste {
                g.addTask {
                    let ok = await course(delai: 3) { (try? await c.ws.envoyer(texte: texte)) != nil } ?? false
                    return (c, ok)
                }
            }
            for await (c, ok) in g where !ok {
                clients[c.id] = nil
                Task { await c.ws.fermer(code: CodeFermeture.partie) }
            }
        }
    }
}

/// Lance `op` et rend son résultat s'il arrive avant `delai` secondes, sinon nil (l'opération continue seule).
func course<T: Sendable>(delai: Double, _ op: @escaping @Sendable () async -> T) async -> T? {
    let une = UneFois<T?>()
    return await withCheckedContinuation { (k: CheckedContinuation<T?, Never>) in
        une.attacher(k)
        Task { une.rendre(await op()) }
        Task {
            try? await Task.sleep(nanoseconds: UInt64(max(0, delai) * 1e9))
            une.rendre(nil)
        }
    }
}

final class UneFois<T>: @unchecked Sendable {
    private let v = NSLock()
    private var k: CheckedContinuation<T, Never>?
    private var fait = false
    func attacher(_ c: CheckedContinuation<T, Never>) { v.lock(); k = c; v.unlock() }
    func rendre(_ x: T) {
        v.lock()
        guard !fait, let c = k else { v.unlock(); return }
        fait = true
        k = nil
        v.unlock()
        c.resume(returning: x)
    }
}

/// Champ manquant ou invalide dans un message (texte d'erreur proche de l'ancien `KeyError`).
struct ErreurMessage: Error, CustomStringConvertible {
    let description: String
    static func champ(_ n: String) -> ErreurMessage { ErreurMessage(description: "'\(n)'") }
}

/// Vérité au sens de Python (`bool(x)`).
func vrai(_ v: ValeurJSON?) -> Bool {
    switch v {
    case .none, .some(.nul): return false
    case .some(.booleen(let b)): return b
    case .some(.nombre(let n)): return n != 0
    case .some(.texte(let t)): return !t.isEmpty
    case .some(.tableau(let t)): return !t.isEmpty
    case .some(.objet(let o)): return !o.isEmpty
    }
}

/// `urlsplit(origin).netloc`.
func hoteOrigine(_ origine: String?) -> String {
    guard let o = origine, let r = o.range(of: "://") else { return "" }
    let reste = o[r.upperBound...]
    return String(reste.prefix { $0 != "/" && $0 != "?" && $0 != "#" })
}

extension ServeurOrso {
    /// GET /ws : refuse les autres sites ouverts dans le navigateur, puis passe en WebSocket.
    func routeTelephone(_ req: RequeteHTTP) async -> ReponseHTTP {
        guard hoteOrigine(req.entetes["Origin"]) == (req.entetes["Host"] ?? ""), !(req.entetes["Host"] ?? "").isEmpty else {
            return .erreur(403)
        }
        return versWebSocket(req) { [self] ws in await self.sessionTelephone(ws) }
    }

    func sessionTelephone(_ ws: ConnexionWebSocket) async {
        let jeton = moteur.jeton
        // premier message : {"jeton": "..."} en 10 s au plus
        let premier = await course(delai: 10) { await ws.recevoir() } ?? nil
        var bon = false
        if case .texte(let t) = premier, let d = try? ValeurJSON.analyser(t), let o = d.objet {
            bon = Securite.jetonValable(recu: (o["jeton"] ?? .texte("")).enTexte, attendu: jeton)
        }
        guard bon else {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            await ws.fermer(code: CodeFermeture.jeton, raison: "jeton")
            return
        }
        journal("téléphone connecté")
        let client = ClientTelephone(ws: ws)
        await telephones.ajouter(client)
        try? await client.envoyer(["t": "histoire", "lignes": .tableau(await moteur.histoire())])
        try? await client.envoyer(["t": "memoire", "notes": await moteur.notesMemoire()])
        try? await client.envoyer(await moteur.etat())
        await moteur.telephoneConnecte(client)
        var images: Task<Void, Never>?
        if let filmeur = moteur.nouveauFilmeur() {
            let moteur = self.moteur
            images = Task { await client.images.envoyer(source: { moteur.imageCourante() }, filmeur: filmeur, ws: ws) }
        }
        while let m = await ws.recevoir() {
            switch m {
            case .binaire(let d):
                await moteur.sonTelephone(client, d)
            case .texte(let t):
                do {
                    try await messageTelephone(t, client)
                } catch {
                    try? await client.envoyer(["t": "log", "qui": "systeme", "texte": .texte("Erreur : \(error)")])
                }
            }
        }
        images?.cancel()
        await client.images.arreter()
        await telephones.retirer(client)
        journal("téléphone parti")
        await moteur.telephoneParti(client, restants: await telephones.nombre)
    }

    func messageTelephone(_ texte: String, _ client: ClientTelephone) async throws {
        let d = try ValeurJSON.analyser(texte)
        guard let t = d["t"] else { throw ErreurMessage.champ("t") }
        func champ(_ n: String) throws -> ValeurJSON {
            guard let v = d[n] else { throw ErreurMessage.champ(n) }
            return v
        }
        switch t.texte ?? "" {
        case "vu":
            guard let n = try champ("n").entier else { throw ErreurMessage(description: "n invalide") }
            await client.images.confirmer(n)
        case "vue":
            try await client.images.regler(d)
        case "cache":           // page en arrière-plan : plus rien à filmer
            await client.images.cacher()
        case "cle":
            await client.images.demanderCle()
        case "presse":          // seulement sur appui du bouton, et vers ce téléphone seul
            try await client.envoyer(["t": "presse", "texte": .texte(await moteur.pressePapiers())])
        case "consigne":
            try await moteur.instruction(try champ("texte").enTexte, canal: .telephone)
        case "stop":
            await moteur.arreter()
        case "accord":
            let id = try champ("id")
            let ok = try champ("ok")
            await moteur.repondreAccord(id: id.enTexte, ok: ok == .booleen(true))
        case "confirmer":
            await moteur.reglerConfirmer(try champ("oui") != .booleen(false))
        case "micro":
            try await moteur.micro(client, oui: d["oui"] == .booleen(true), direct: vrai(d["direct"]))
        case "inscrire":
            await moteur.inscrireVoix(client)
        case "ia_pret":         // la page a le raccourci « OrsoIA » : ce téléphone peut prêter l'IA d'Apple
            client.iaApple = d["oui"] != .booleen(false)
        case "oublier_voix":
            try await moteur.oublierVoix()
        case "memoire":
            try await moteur.memoire(quoi: d["quoi"]?.texte, id: d["id"])
        case "clic", "defiler", "ecrire", "touche", "glisser", "ecran_suivant":
            try await moteur.geste(d)
        default:
            break       // message inconnu : ignoré, comme avant
        }
    }
}

// MARK: - Images vers un téléphone (portage de la classe Flux de video.py)

/// Le téléphone dit quelle zone il regarde et combien de pixels il peut afficher : un zoom montre
/// les vrais pixels du Mac. Il confirme chaque image reçue : quand le réseau ralentit, on baisse
/// la qualité et on saute des images au lieu de prendre du retard.
actor FluxImages {
    /// (grand côté maximal, compression H.264) par niveau réseau.
    static let niveaux: [(maxi: Int, crf: Int)] = [(2048, 23), (1600, 26), (1200, 29), (800, 32)]

    var zone: (Double, Double, Double, Double) = (0, 0, 1, 1)
    var demande: (Int, Int) = (1280, 1280)
    var h264 = false
    var cle = true
    var niveau = 0
    var numero = 0
    var partis: [Int: Double] = [:]
    var retard = 0.1
    var calmeDepuis = FluxImages.maintenant()
    var trajet = 9.0
    var change = true
    var pret = false
    private var filmeurAOublier = false
    private var fini = false

    static func maintenant() -> Double { ProcessInfo.processInfo.systemUptime }

    /// Demande du téléphone (t=vue) : zone regardée, pixels affichables, format.
    func regler(_ d: ValeurJSON) throws {
        guard let zs = d["zone"]?.tableau else { throw ErreurMessage.champ("zone") }
        guard zs.count == 4 else { throw ErreurMessage(description: "zone invalide") }
        var z: [Double] = []
        for v in zs {
            guard let x = v.reel, x.isFinite else { throw ErreurMessage(description: "zone invalide") }
            z.append(min(max(x, 0), 1))
        }
        if z[2] - z[0] < 0.02 || z[3] - z[1] < 0.02 { throw ErreurMessage(description: "zone trop petite") }
        guard let px = d["px"]?.tableau else { throw ErreurMessage.champ("px") }
        guard px.count == 2, let l = px[0].entier, let h = px[1].entier else { throw ErreurMessage(description: "px invalide") }
        zone = (z[0], z[1], z[2], z[3])
        demande = (min(max(l, 64), 4096), min(max(h, 64), 4096))
        if h264 != vrai(d["h264"]) {
            h264 = vrai(d["h264"])
            filmeurAOublier = true
        }
        pret = true
        change = true
    }

    func cacher() { pret = false }
    func demanderCle() { cle = true; change = true }
    func arreter() { fini = true; pret = false }

    /// Le téléphone a reçu l'image n (t=vu).
    func confirmer(_ n: Int, maintenant t0: Double = FluxImages.maintenant()) {
        let t = partis.removeValue(forKey: n)
        for k in partis.keys where k < n { partis[k] = nil }
        guard let t else { return }
        let mesure = t0 - t
        // trajet normal de ce réseau (la 4G est lointaine sans être encombrée) : seul l'excès compte
        trajet = min(mesure, trajet * 1.002)
        retard = 0.8 * retard + 0.2 * (mesure - trajet)
        if retard > 0.3 && niveau < FluxImages.niveaux.count - 1 {
            niveau += 1
            retard = 0.1
            calmeDepuis = t0
        } else if retard > 0.12 {
            calmeDepuis = t0
        } else if niveau > 0 && t0 - calmeDepuis > 8 {
            niveau -= 1
            calmeDepuis = t0
            change = true
        }
    }

    /// Portion de l'écran demandée, en nombre pair de pixels, et zone réellement obtenue.
    static func decouper(largeur l: Int, hauteur h: Int, zone: (Double, Double, Double, Double))
        -> (x: Int, y: Int, l: Int, h: Int, zone: (Double, Double, Double, Double)) {
        let (x0, y0, x1, y1) = zone
        var a = Int(x0 * Double(l)), b = Int(y0 * Double(h))
        var c = max(a + 32, Int((x1 * Double(l)).rounded(.toNearestOrEven)))
        var d = max(b + 32, Int((y1 * Double(h)).rounded(.toNearestOrEven)))
        c = min(c, l); d = min(d, h)
        a = max(0, min(a, c - 32)); b = max(0, min(b, d - 32))
        c -= (c - a) % 2
        d -= (d - b) % 2
        return (a, b, c - a, d - b, (Double(a) / Double(l), Double(b) / Double(h), Double(c) / Double(l), Double(d) / Double(h)))
    }

    /// Jamais plus que les vrais pixels, que l'écran du téléphone, ni que le niveau réseau.
    static func tailleEnvoi(_ l: Int, _ h: Int, demande: (Int, Int), maxi: Int) -> (Int, Int) {
        let r = min(1, Double(demande.0) / Double(l), Double(demande.1) / Double(h), Double(maxi) / Double(max(l, h)))
        return (max(32, Int(Double(l) * r) / 2 * 2), max(32, Int(Double(h) * r) / 2 * 2))
    }

    /// En-tête d'une image : genre (1 octet), numéro (4), zone montrée (4 × 2, de 0 à 65535), gros-boutiste.
    static func entete(genre: GenreImage, numero: Int, zone: (Double, Double, Double, Double)) -> Data {
        var o: [UInt8] = [genre.rawValue]
        let n = UInt32(truncatingIfNeeded: numero)
        o += [UInt8(n >> 24), UInt8(truncatingIfNeeded: n >> 16), UInt8(truncatingIfNeeded: n >> 8), UInt8(truncatingIfNeeded: n)]
        for v in [zone.0, zone.1, zone.2, zone.3] {
            let u = UInt16(max(0, min(65535, (v * 65535).rounded(.toNearestOrEven))))
            o += [UInt8(u >> 8), UInt8(u & 0xFF)]
        }
        return Data(o)
    }

    private var vue = -1
    private var finitions = 0

    /// Faut-il envoyer une image maintenant ? nil : non ; sinon la pause à faire avant (finition H.264).
    /// Même ordre que la boucle Python : décision, pause éventuelle, puis `preparer`.
    func decider(version: Int, image: (any ImageEcran)?) -> Double? {
        guard image != nil, pret else { return nil }
        let t0 = FluxImages.maintenant()
        if partis.count >= 3 {
            if t0 - (partis.values.min() ?? t0) > 3 {     // réponses perdues : on repart d'une image entière
                partis.removeAll()
                cle = true
                niveau = min(niveau + 1, FluxImages.niveaux.count - 1)
            }
            return nil
        }
        if version != vue || change {
            finitions = 3       // puis quelques images de finition : le texte devient net
            return 0
        }
        if finitions > 0 && h264 {
            finitions -= 1
            return 0.06
        }
        if niveau > 0 && partis.isEmpty && t0 - calmeDepuis > 3 {
            // plus rien à envoyer : on profite du calme pour affiner l'image
            niveau -= 1
            retard = 0
            calmeDepuis = t0
            finitions = 2
            return 0
        }
        return nil
    }

    /// Commande pour l'image décidée ; zone réellement montrée ; encodeur à oublier.
    func preparer(version: Int, image: any ImageEcran) -> (CommandeImage, (Double, Double, Double, Double), Bool) {
        vue = version
        change = false
        let c = cle
        cle = false
        let dec = FluxImages.decouper(largeur: image.largeur, hauteur: image.hauteur, zone: zone)
        let (maxi, crf) = FluxImages.niveaux[niveau]
        let (l, h) = FluxImages.tailleEnvoi(dec.l, dec.h, demande: demande, maxi: maxi)
        let oublier = filmeurAOublier
        filmeurAOublier = false
        return (CommandeImage(x: dec.x, y: dec.y, largeur: dec.l, hauteur: dec.h, sortieLargeur: l, sortieHauteur: h,
                              h264: h264, crf: crf, qualiteJPEG: 82 - 12 * niveau, cle: c), dec.zone, oublier)
    }

    func parti() -> Int {
        numero += 1
        partis[numero] = FluxImages.maintenant()
        return numero
    }

    var termine: Bool { fini }

    /// Boucle d'envoi : tourne tant que le téléphone est là.
    func envoyer(source: @escaping @Sendable () -> (version: Int, image: (any ImageEcran)?), filmeur: any Filmeur,
                 ws: ConnexionWebSocket) async {
        while !Task.isCancelled, !fini {
            try? await Task.sleep(nanoseconds: 12_000_000)
            if await ws.ferme { return }
            let (version, image) = source()
            guard let image, let pause = decider(version: version, image: image) else { continue }
            if pause > 0 { try? await Task.sleep(nanoseconds: UInt64(pause * 1e9)) }
            let (commande, zoneMontree, oublier) = preparer(version: version, image: image)
            if oublier { await filmeur.oublierEncodeur() }
            guard let (genre, octets) = try? await filmeur.fabriquer(image, commande), !octets.isEmpty else { continue }
            let n = parti()
            do {
                try await ws.envoyer(binaire: FluxImages.entete(genre: genre, numero: n, zone: zoneMontree) + octets)
            } catch {
                return
            }
        }
    }
}
