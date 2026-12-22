import Foundation
import Dispatch
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// Transport TCP par sockets BSD : fonctionne sur Linux (tests de bout en bout) et sur macOS.
// Sur le Mac, l'app utilise de préférence `EcouteurNetwork` (Network.framework).

#if os(Linux)
private let typeFlux = Int32(SOCK_STREAM.rawValue)
private let pasDeSignal = Int32(MSG_NOSIGNAL)
#else
private let typeFlux = SOCK_STREAM
private let pasDeSignal: Int32 = 0
#endif

/// Écoute TCP sur une adresse IPv4 (127.0.0.1:8765 par défaut).
public final class EcouteurPOSIX: Ecouteur, @unchecked Sendable {
    public let hote: String
    public let port: UInt16
    private var fd: Int32 = -1
    private let verrou = NSLock()
    private var actif = false

    public init(hote: String = "127.0.0.1", port: UInt16 = 8765) {
        self.hote = hote
        self.port = port
    }

    public func demarrer(accueil: @escaping @Sendable (any FluxOctets) -> Void) throws -> UInt16 {
        let s = socket(AF_INET, typeFlux, 0)
        guard s >= 0 else { throw ErreurTransport.systeme("socket", errno) }
        var oui: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &oui, socklen_t(MemoryLayout<Int32>.size))
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = port.bigEndian
        guard inet_pton(AF_INET, hote, &a.sin_addr) == 1 else {
            close(s)
            throw ErreurTransport.systeme("adresse", EINVAL)
        }
        #if !os(Linux)
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        let lie = withUnsafePointer(to: &a) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard lie == 0 else {
            let e = errno
            close(s)
            throw ErreurTransport.systeme("bind", e)
        }
        guard listen(s, 64) == 0 else {
            let e = errno
            close(s)
            throw ErreurTransport.systeme("listen", e)
        }
        var reel = sockaddr_in()
        var l = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &reel) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(s, $0, &l) }
        }
        verrou.lock(); fd = s; actif = true; verrou.unlock()
        let t = Thread { [weak self] in self?.boucle(s, accueil) }
        t.name = "orso.ecoute"
        t.start()
        return UInt16(bigEndian: reel.sin_port)
    }

    private func boucle(_ s: Int32, _ accueil: @escaping @Sendable (any FluxOctets) -> Void) {
        while true {
            verrou.lock(); let continuer = actif; verrou.unlock()
            guard continuer else { break }
            var p = pollfd(fd: s, events: Int16(POLLIN), revents: 0)
            let r = poll(&p, 1, 200)
            if r <= 0 { continue }
            let c = accept(s, nil, nil)
            if c < 0 { continue }
            var oui: Int32 = 1
            setsockopt(c, Int32(IPPROTO_TCP), TCP_NODELAY, &oui, socklen_t(MemoryLayout<Int32>.size))
            #if !os(Linux)
            setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &oui, socklen_t(MemoryLayout<Int32>.size))
            #endif
            accueil(FluxPOSIX(fd: c))
        }
        close(s)
    }

    public func arreter() {
        verrou.lock(); actif = false; verrou.unlock()
    }
}

/// Une connexion TCP ouverte (socket BSD bloquant, lectures et écritures sur des files dédiées).
public final class FluxPOSIX: FluxOctets, @unchecked Sendable {
    let fd: Int32
    private let lectures = DispatchQueue(label: "orso.flux.lecture")
    private let ecritures = DispatchQueue(label: "orso.flux.ecriture")
    private let verrou = NSLock()
    private var ferme = false

    public init(fd: Int32) { self.fd = fd }

    public func lire(max: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Data, Error>) in
            lectures.async { [self] in
                if estFerme { k.resume(returning: Data()); return }
                var b = [UInt8](repeating: 0, count: Swift.max(1, max))
                while true {
                    let n = b.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, 0) }
                    if n > 0 { k.resume(returning: Data(b[0..<n])); return }
                    if n == 0 || estFerme { k.resume(returning: Data()); return }
                    if errno == EINTR { continue }
                    k.resume(throwing: ErreurTransport.systeme("recv", errno))
                    return
                }
            }
        }
    }

    public func ecrire(_ d: Data) async throws {
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
            ecritures.async { [self] in
                if estFerme { k.resume(throwing: ErreurTransport.ferme); return }
                let ok: Bool = d.withUnsafeBytes { brut in
                    var envoye = 0
                    while envoye < brut.count {
                        let n = send(fd, brut.baseAddress! + envoye, brut.count - envoye, pasDeSignal)
                        if n > 0 { envoye += n; continue }
                        if n < 0 && errno == EINTR { continue }
                        return false
                    }
                    return true
                }
                ok ? k.resume() : k.resume(throwing: ErreurTransport.systeme("send", errno))
            }
        }
    }

    private var estFerme: Bool { verrou.lock(); defer { verrou.unlock() }; return ferme }

    /// Fermeture « douce » : les écritures déjà demandées partent, puis FIN ; on laisse au client
    /// jusqu'à 1 s pour finir (sinon Linux envoie un RST qui peut perdre la dernière réponse).
    public func fermer() {
        verrou.lock()
        if ferme { verrou.unlock(); return }
        verrou.unlock()
        ecritures.async { [self] in
            verrou.lock(); ferme = true; verrou.unlock()
            shutdown(fd, Int32(SHUT_WR))
            let fin = Date().addingTimeInterval(1)
            var poubelle = [UInt8](repeating: 0, count: 4096)
            while Date() < fin {
                var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                if poll(&p, 1, 100) > 0 {
                    let n = poubelle.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, Int32(MSG_DONTWAIT)) }
                    if n == 0 { break }
                    if n < 0 && errno != EAGAIN && errno != EINTR { break }
                }
            }
            shutdown(fd, Int32(SHUT_RDWR))       // débloque une lecture en cours
            lectures.async { [fd] in close(fd) }  // après la dernière lecture : pas de réutilisation du descripteur
        }
    }
}

/// Client TCP minimal (tests de bout en bout sur Linux).
public enum ClientPOSIX {
    public static func connecter(hote: String = "127.0.0.1", port: UInt16) throws -> FluxPOSIX {
        let s = socket(AF_INET, typeFlux, 0)
        guard s >= 0 else { throw ErreurTransport.systeme("socket", errno) }
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = port.bigEndian
        inet_pton(AF_INET, hote, &a.sin_addr)
        #if !os(Linux)
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        var oui: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &oui, socklen_t(MemoryLayout<Int32>.size))
        #endif
        let r = withUnsafePointer(to: &a) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard r == 0 else {
            let e = errno
            close(s)
            throw ErreurTransport.systeme("connect", e)
        }
        return FluxPOSIX(fd: s)
    }
}
