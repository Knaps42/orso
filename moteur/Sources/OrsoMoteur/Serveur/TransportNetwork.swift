#if canImport(Network)
import Foundation
import Network

// Transport macOS par Network.framework (NWListener / NWConnection, TCP).
// Non compilé sur Linux : À VÉRIFIER sur un vrai Mac (voir docs/MIGRATION_SWIFT.md, étape 2).

/// Écoute TCP réservée à ce Mac (127.0.0.1, interface de bouclage), port 8765 par défaut.
public final class EcouteurNetwork: Ecouteur, @unchecked Sendable {
    public let hote: String
    public let port: UInt16
    private var ecoute: NWListener?
    private let file = DispatchQueue(label: "orso.ecoute.network")

    public init(hote: String = "127.0.0.1", port: UInt16 = 8765) {
        self.hote = hote
        self.port = port
    }

    public func demarrer(accueil: @escaping @Sendable (any FluxOctets) -> Void) throws -> UInt16 {
        let p = NWParameters.tcp
        p.allowLocalEndpointReuse = true
        if hote == "127.0.0.1" || hote == "::1" { p.requiredInterfaceType = .loopback }
        let numero = port == 0 ? NWEndpoint.Port.any : (NWEndpoint.Port(rawValue: port) ?? .any)
        p.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(hote), port: numero)
        if let tcp = p.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcp.noDelay = true
        }
        let l = try NWListener(using: p)
        let pret = DispatchSemaphore(value: 0)
        let etat = EtatDemarrage()
        l.stateUpdateHandler = { s in
            switch s {
            case .ready:
                etat.poser(nil)
                pret.signal()
            case .failed(let e):
                etat.poser(e)
                pret.signal()
            default:
                break
            }
        }
        l.newConnectionHandler = { c in
            let f = FluxNetwork(c)
            c.start(queue: DispatchQueue(label: "orso.connexion"))
            accueil(f)
        }
        l.start(queue: file)
        guard pret.wait(timeout: .now() + 5) == .success else {
            l.cancel()
            throw ErreurTransport.systeme("NWListener : délai dépassé", 0)
        }
        if let e = etat.erreur {
            l.cancel()
            throw ErreurTransport.systeme("NWListener : \(e)", 0)
        }
        ecoute = l
        return l.port?.rawValue ?? port
    }

    public func arreter() {
        ecoute?.cancel()
        ecoute = nil
    }

    private final class EtatDemarrage: @unchecked Sendable {
        private let v = NSLock()
        private(set) var erreur: NWError?
        func poser(_ e: NWError?) { v.lock(); erreur = e; v.unlock() }
    }
}

/// Une connexion Network.framework vue comme un flux d'octets. Aussi utilisable pour une
/// connexion ouverte ailleurs (`FluxNetwork(connexionDejaDemarree)`).
public final class FluxNetwork: FluxOctets, @unchecked Sendable {
    public let connexion: NWConnection
    private let verrou = NSLock()
    private var ferme = false

    public init(_ c: NWConnection) { connexion = c }

    public func lire(max: Int) async throws -> Data {
        if estFerme { return Data() }
        return try await withCheckedThrowingContinuation { k in
            connexion.receive(minimumIncompleteLength: 1, maximumLength: Swift.max(1, max)) { [weak self] donnees, _, complet, erreur in
                if let d = donnees, !d.isEmpty {
                    k.resume(returning: d)
                } else if complet || (self?.estFerme ?? true) {
                    k.resume(returning: Data())
                } else if let e = erreur {
                    if case .posix(let code) = e, code == .ECANCELED || code == .ECONNRESET {
                        k.resume(returning: Data())
                    } else {
                        k.resume(throwing: e)
                    }
                } else {
                    k.resume(returning: Data())
                }
            }
        }
    }

    public func ecrire(_ d: Data) async throws {
        if estFerme { throw ErreurTransport.ferme }
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
            connexion.send(content: d, completion: .contentProcessed { e in
                if let e { k.resume(throwing: e) } else { k.resume() }
            })
        }
    }

    private var estFerme: Bool { verrou.lock(); defer { verrou.unlock() }; return ferme }

    /// Fin d'envoi (FIN) après les données en attente, puis annulation ; au plus tard 1 s après.
    public func fermer() {
        verrou.lock()
        if ferme { verrou.unlock(); return }
        ferme = true
        verrou.unlock()
        let c = connexion
        c.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
            c.cancel()
        })
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) { c.cancel() }
    }
}
#endif
