import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Une requête vers un fournisseur d'IA. Les clés vont dans `entetes`, JAMAIS dans l'URL.
public struct RequeteAPI: Sendable {
    public var url: URL
    public var methode: String
    public var entetes: [String: String]
    public var corps: Data?
    public init(url: URL, methode: String = "POST", entetes: [String: String] = [:], corps: Data? = nil) {
        self.url = url; self.methode = methode; self.entetes = entetes; self.corps = corps
    }
}

/// Réponse lue ligne à ligne (flux SSE ou JSON d'un bloc).
public struct FluxHTTP: Sendable {
    public var statut: Int
    public var lignes: AsyncThrowingStream<String, Error>
    public init(statut: Int, lignes: AsyncThrowingStream<String, Error>) { self.statut = statut; self.lignes = lignes }
    /// Tout le corps (pour les erreurs et les réponses non diffusées).
    public func corps() async throws -> String {
        var s = ""
        for try await l in lignes { s += l + "\n" }
        return s
    }
}

public protocol TransportHTTP: Sendable {
    func envoyer(_ r: RequeteAPI) async throws -> FluxHTTP
}

/// Transport réel (URLSession, éphémère : ni cache, ni cookies). Sur Linux, URLSession vient de
/// FoundationNetworking ; le flux passe par un délégué (pas d'`AsyncBytes` sur Linux).
public final class TransportURLSession: TransportHTTP, @unchecked Sendable {
    let configuration: URLSessionConfiguration
    public init(configuration: URLSessionConfiguration? = nil, delai: TimeInterval = 300) {
        let c = configuration ?? .ephemeral
        c.timeoutIntervalForRequest = delai
        c.urlCache = nil
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        self.configuration = c
    }

    public func envoyer(_ r: RequeteAPI) async throws -> FluxHTTP {
        var q = URLRequest(url: r.url)
        q.httpMethod = r.methode
        for (k, v) in r.entetes { q.setValue(v, forHTTPHeaderField: k) }
        q.httpBody = r.corps
        let recepteur = Recepteur()
        let session = URLSession(configuration: configuration, delegate: recepteur, delegateQueue: nil)
        let tache = session.dataTask(with: q)
        let statut: Int = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                recepteur.surReponse = c
                tache.resume()
            }
        } onCancel: { tache.cancel() }
        let lignes = recepteur.flux
        return FluxHTTP(statut: statut, lignes: AsyncThrowingStream { cont in
            let t = Task {
                do { for try await l in lignes { cont.yield(l) }; cont.finish() } catch { cont.finish(throwing: error) }
                session.finishTasksAndInvalidate()
            }
            cont.onTermination = { _ in t.cancel(); tache.cancel() }
        })
    }

    final class Recepteur: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        var surReponse: CheckedContinuation<Int, Error>?
        let flux: AsyncThrowingStream<String, Error>
        private let cont: AsyncThrowingStream<String, Error>.Continuation
        private var tampon = Data()
        private let verrou = NSLock()

        override init() {
            var c: AsyncThrowingStream<String, Error>.Continuation!
            flux = AsyncThrowingStream(bufferingPolicy: .unbounded) { c = $0 }
            cont = c
        }

        private func prendreReponse() -> CheckedContinuation<Int, Error>? {
            verrou.lock(); defer { verrou.unlock() }
            let r = surReponse; surReponse = nil; return r
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            prendreReponse()?.resume(returning: (response as? HTTPURLResponse)?.statusCode ?? 0)
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            verrou.lock()
            tampon.append(data)
            var sorties: [String] = []
            while let i = tampon.firstIndex(of: 0x0A) {
                var ligne = tampon[tampon.startIndex..<i]
                if ligne.last == 0x0D { ligne = ligne.dropLast() }
                sorties.append(String(decoding: ligne, as: UTF8.self))
                tampon.removeSubrange(tampon.startIndex...i)
            }
            verrou.unlock()
            sorties.forEach { cont.yield($0) }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            verrou.lock()
            let reste = tampon.isEmpty ? nil : String(decoding: tampon, as: UTF8.self)
            tampon = Data()
            verrou.unlock()
            if let e = error {
                let erreur = ErreurCerveau(.reseau, "Connexion impossible au fournisseur : " + e.localizedDescription)
                prendreReponse()?.resume(throwing: erreur)
                cont.finish(throwing: erreur)
                return
            }
            prendreReponse()?.resume(returning: (task.response as? HTTPURLResponse)?.statusCode ?? 0)
            if let r = reste { cont.yield(r) }
            cont.finish()
        }
    }
}

/// Lecture d'un flux SSE : renvoie le contenu de chaque champ `data:` (événements multi-lignes recollés).
func evenementsSSE(_ lignes: AsyncThrowingStream<String, Error>) -> AsyncThrowingStream<(evenement: String?, donnees: String), Error> {
    AsyncThrowingStream { cont in
        let t = Task {
            var evenement: String?, donnees: [String] = []
            func emettre() {
                if !donnees.isEmpty { cont.yield((evenement, donnees.joined(separator: "\n"))) }
                evenement = nil; donnees = []
            }
            do {
                for try await l in lignes {
                    if l.isEmpty { emettre(); continue }
                    if l.hasPrefix(":") { continue }
                    if l.hasPrefix("event:") { evenement = l.dropFirst(6).trimmingCharacters(in: .whitespaces) }
                    else if l.hasPrefix("data:") {
                        var d = String(l.dropFirst(5)); if d.hasPrefix(" ") { d.removeFirst() }
                        donnees.append(d)
                    }
                }
                emettre()
                cont.finish()
            } catch { cont.finish(throwing: error) }
        }
        cont.onTermination = { _ in t.cancel() }
    }
}
