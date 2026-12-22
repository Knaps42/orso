import Foundation

// MARK: - Transport

/// Une connexion déjà ouverte, vue comme un flux d'octets dans les deux sens.
/// Implémentée par le transport POSIX (Linux, macOS), Network.framework (macOS) et, plus tard,
/// par le réseau Tailscale intégré : il suffira d'appeler `ServeurHTTP.servir(_:locale: false)`.
/// Règles : `ecrire` garde l'ordre des appels et n'entrelace jamais deux écritures ;
/// `lire` rend `Data()` à la fin du flux ; `fermer` débloque une lecture en cours.
public protocol FluxOctets: AnyObject, Sendable {
    func lire(max: Int) async throws -> Data
    func ecrire(_ d: Data) async throws
    func fermer()
}

/// Une écoute TCP qui confie chaque nouvelle connexion à `accueil`.
public protocol Ecouteur: AnyObject, Sendable {
    /// Démarre l'écoute ; rend le port réellement ouvert (utile avec le port 0 dans les tests).
    func demarrer(accueil: @escaping @Sendable (any FluxOctets) -> Void) throws -> UInt16
    func arreter()
}

public enum ErreurTransport: Error, CustomStringConvertible {
    case systeme(String, Int32)
    case ferme
    public var description: String {
        switch self {
        case .systeme(let quoi, let e): return "\(quoi) : erreur système \(e)"
        case .ferme: return "connexion fermée"
        }
    }
}

// MARK: - Routeur

public typealias Traitement = @Sendable (RequeteHTTP) async -> ReponseHTTP

/// Routeur méthode + chemin. Motifs : `/raccourci/{code}/Orso.shortcut` ; méthode `*` = toutes.
/// GET accepte aussi HEAD (comme aiohttp).
public struct Routeur: Sendable {
    struct Route: Sendable {
        var methode: String
        var segments: [String]
        var traitement: Traitement
    }
    private var routes: [Route] = []

    public init() {}

    public enum Resultat {
        case trouve(Traitement, [String: String])
        case methodeInterdite([String])
        case absent
    }

    public mutating func ajouter(_ methode: String, _ motif: String, _ t: @escaping Traitement) {
        routes.append(Route(methode: methode.uppercased(), segments: Routeur.segments(motif), traitement: t))
    }

    static func segments(_ chemin: String) -> [String] {
        chemin.split(separator: "/", omittingEmptySubsequences: false).dropFirst().map(String.init)
    }

    public func trouver(_ methode: String, _ chemin: String) -> Resultat {
        let s = Routeur.segments(chemin)
        var permises: [String] = []
        for r in routes {
            guard let p = Routeur.correspond(r.segments, s) else { continue }
            if r.methode == "*" || r.methode == methode || (methode == "HEAD" && r.methode == "GET") {
                return .trouve(r.traitement, p)
            }
            permises.append(r.methode)
            if r.methode == "GET" { permises.append("HEAD") }
        }
        return permises.isEmpty ? .absent : .methodeInterdite(permises)
    }

    static func correspond(_ motif: [String], _ s: [String]) -> [String: String]? {
        guard motif.count == s.count else { return nil }
        var p: [String: String] = [:]
        for (m, x) in zip(motif, s) {
            if m.hasPrefix("{"), m.hasSuffix("}") {
                guard !x.isEmpty else { return nil }
                p[String(m.dropFirst().dropLast())] = x
            } else if m != x {
                return nil
            }
        }
        return p
    }
}

// MARK: - Serveur

/// Serveur HTTP/1.1 + WebSocket sur n'importe quel `FluxOctets`.
public final class ServeurHTTP: @unchecked Sendable {
    public let routeur: Routeur
    public var limites: LimitesHTTP
    /// Fermeture d'une connexion inactive entre deux requêtes (aiohttp : 75 s).
    public var inactiviteMax: Double = 75
    /// Temps maximal pour recevoir une requête complète une fois commencée.
    public var lectureMax: Double = 30
    /// Battement WebSocket (secondes), nil pour aucun.
    public var battementWebSocket: Double? = 20
    let journal: @Sendable (String) -> Void
    private let verrou = NSLock()
    private var ecouteurs: [any Ecouteur] = []

    public init(routeur: Routeur, limites: LimitesHTTP = LimitesHTTP(), journal: @escaping @Sendable (String) -> Void = { _ in }) {
        self.routeur = routeur
        self.limites = limites
        self.journal = journal
    }

    /// Démarre une écoute (127.0.0.1:8765 par défaut avec les transports fournis). Rend le port.
    @discardableResult
    public func ecouter(_ e: any Ecouteur, locale: Bool = true) throws -> UInt16 {
        let port = try e.demarrer { [weak self] flux in
            guard let self else { flux.fermer(); return }
            Task { await self.servir(flux, locale: locale) }
        }
        verrou.lock(); ecouteurs.append(e); verrou.unlock()
        return port
    }

    public func arreter() {
        verrou.lock(); let e = ecouteurs; ecouteurs = []; verrou.unlock()
        e.forEach { $0.arreter() }
    }

    /// Sert une connexion déjà ouverte jusqu'à sa fin. Entrée générique : écoute locale, réseau
    /// Tailscale intégré, tests. `locale` : la connexion vient de 127.0.0.1 (sinon, les routes
    /// réservées à ce Mac la refusent quel que soit l'en-tête Host).
    public func servir(_ flux: any FluxOctets, locale: Bool) async {
        var analyseur = AnalyseurHTTP(limites: limites)
        var attente = Delai(secondes: inactiviteMax) { flux.fermer() }
        defer { attente.annuler() }
        while true {
            let requete: RequeteHTTP
            do {
                guard let r = try await lireRequete(flux, &analyseur, &attente) else { flux.fermer(); return }
                requete = r
            } catch let e as ErreurHTTP {
                journal("http : \(e.description)")
                let rep = ReponseHTTP.erreur(e.statut)
                if case .donnees(let d) = rep.corps { try? await flux.ecrire(rep.entete(longueur: d.count, garderOuvert: false) + d) }
                flux.fermer()
                return
            } catch {
                flux.fermer()
                return
            }
            attente.annuler()
            var req = requete
            req.connexionLocale = locale
            let ouvert = AnalyseurHTTP.garderOuvert(req)
            let reponse = await traiter(req)
            do {
                switch reponse.corps {
                case .donnees(let d):
                    var tete = reponse.entete(longueur: d.count, garderOuvert: ouvert)
                    if req.methode != "HEAD", reponse.statut != 204, reponse.statut != 304 { tete.append(d) }
                    try await flux.ecrire(tete)
                case .flux(let f):
                    try await flux.ecrire(reponse.entete(longueur: nil, garderOuvert: ouvert, enFlux: true))
                    let e = EcrivainMorceaux(flux: flux)
                    try await f(e)
                    try await flux.ecrire(Data("0\r\n\r\n".utf8))
                case .websocket(let f):
                    // même si l'envoi du 101 échoue, la fonction tourne (et voit tout de suite la fin) : ses
                    // finalisations (micro de l'app…) s'exécutent toujours
                    try? await flux.ecrire(reponse.entete(longueur: nil, garderOuvert: true))
                    let ws = ConnexionWebSocket(flux: flux, requete: req, dejaRecu: analyseur.reste, limites: limites,
                                                battement: battementWebSocket, journal: journal)
                    await f(ws)
                    await ws.fermer()
                    return
                }
            } catch {
                flux.fermer()
                return
            }
            guard ouvert else { flux.fermer(); return }
            attente = Delai(secondes: inactiviteMax) { flux.fermer() }
        }
    }

    private func lireRequete(_ flux: any FluxOctets, _ a: inout AnalyseurHTTP, _ attente: inout Delai) async throws -> RequeteHTTP? {
        var commencee = false
        while true {
            if let r = try a.suivante() { return r }
            if a.attendContinuer {
                try await flux.ecrire(Data("HTTP/1.1 100 Continue\r\n\r\n".utf8))
                a.continuerVu()
            }
            let d = try await flux.lire(max: 65536)
            if d.isEmpty { return nil }
            if !commencee {         // la requête commence : on lui laisse `lectureMax` pour arriver entière
                commencee = true
                attente.annuler()
                attente = Delai(secondes: lectureMax) { flux.fermer() }
            }
            a.ajouter(d)
        }
    }

    /// Route une requête (utilisable sans réseau dans les tests).
    public func traiter(_ r: RequeteHTTP) async -> ReponseHTTP {
        switch routeur.trouver(r.methode, r.chemin) {
        case .trouve(let t, let p):
            var req = r
            req.parametres = p
            return await t(req)
        case .methodeInterdite(let m):
            return .erreur(405, entetes: [("Allow", Array(Set(m)).sorted().joined(separator: ","))])
        case .absent:
            return .erreur(404)
        }
    }
}

/// Corps en morceaux (chunked).
struct EcrivainMorceaux: EcrivainFlux {
    let flux: any FluxOctets
    func ecrire(_ d: Data) async throws {
        guard !d.isEmpty else { return }
        var m = Data(String(d.count, radix: 16).utf8)
        m.append(contentsOf: [0x0D, 0x0A])
        m.append(d)
        m.append(contentsOf: [0x0D, 0x0A])
        try await flux.ecrire(m)
    }
}

/// Délai annulable : appelle `action` au bout de `secondes`, sauf annulation.
struct Delai {
    private var tache: Task<Void, Never>?
    init(secondes: Double, action: @escaping @Sendable () -> Void) {
        tache = Task {
            try? await Task.sleep(nanoseconds: UInt64(max(0, secondes) * 1e9))
            if !Task.isCancelled { action() }
        }
    }
    mutating func annuler() { tache?.cancel(); tache = nil }
}
