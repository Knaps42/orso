import Foundation

// HTTP/1.1 minimal et strict : ce dont ont besoin la page iPhone, Siri, l'app Orso et les agents (MCP).
// Remplace aiohttp, sans dépendance externe.

/// En-têtes HTTP : noms insensibles à la casse, ordre conservé.
public struct EntetesHTTP: Sendable, Equatable, Sequence {
    public private(set) var liste: [(nom: String, valeur: String)] = []
    public init() {}
    public init(_ l: [(String, String)]) { for (n, v) in l { ajouter(n, v) } }

    public subscript(_ nom: String) -> String? {
        get {
            let n = nom.lowercased()
            let v = liste.filter { $0.nom.lowercased() == n }.map(\.valeur)
            return v.isEmpty ? nil : v.joined(separator: ", ")
        }
        set {
            let n = nom.lowercased()
            liste.removeAll { $0.nom.lowercased() == n }
            if let v = newValue { liste.append((nom, v)) }
        }
    }
    public mutating func ajouter(_ nom: String, _ valeur: String) { liste.append((nom, valeur)) }
    public func makeIterator() -> IndexingIterator<[(nom: String, valeur: String)]> { liste.makeIterator() }
    public static func == (a: EntetesHTTP, b: EntetesHTTP) -> Bool {
        a.liste.count == b.liste.count && zip(a.liste, b.liste).allSatisfy { $0.nom == $1.nom && $0.valeur == $1.valeur }
    }
    /// L'en-tête contient-il ce mot (liste séparée par des virgules, casse ignorée) ? Ex. `Connection: keep-alive, Upgrade`.
    public func contientMot(_ nom: String, _ mot: String) -> Bool {
        (self[nom] ?? "").split(separator: ",").contains { $0.trimmingCharacters(in: .whitespaces).lowercased() == mot.lowercased() }
    }
}

public struct RequeteHTTP: Sendable {
    public var methode: String
    /// Cible brute (chemin + « ?requête »).
    public var cible: String
    /// Chemin décodé (%xx), sans la requête.
    public var chemin: String
    /// Paramètres de la requête (`?voix=1`), décodés ; le premier gagne en cas de doublon.
    public var requete: [String: String]
    public var version: String          // « HTTP/1.1 »
    public var entetes: EntetesHTTP
    public var corps: Data
    /// Paramètres du chemin trouvés par le routeur (`{code}`).
    public var parametres: [String: String] = [:]
    /// La connexion est arrivée par l'écoute locale (127.0.0.1) et non par le réseau privé intégré.
    public var connexionLocale: Bool = true

    public init(methode: String, cible: String, version: String = "HTTP/1.1", entetes: EntetesHTTP = EntetesHTTP(), corps: Data = Data()) {
        self.methode = methode
        self.cible = cible
        self.version = version
        self.entetes = entetes
        self.corps = corps
        let (c, r) = RequeteHTTP.decouper(cible)
        self.chemin = c
        self.requete = r
    }

    /// `Host` sans le port (comme `req.host.rsplit(":", 1)[0]` en Python).
    public var hoteSansPort: String {
        let h = entetes["Host"] ?? ""
        if h.hasPrefix("[") { return String(h.split(separator: "]").first ?? "") + "]" }
        if let i = h.lastIndex(of: ":") { return String(h[..<i]) }
        return h
    }

    /// Requête venue de ce Mac : par l'écoute locale ET avec `Host: 127.0.0.1` (le nom diffère via Tailscale).
    public var depuisCeMac: Bool { connexionLocale && hoteSansPort == "127.0.0.1" }

    public var json: ValeurJSON? { try? ValeurJSON.analyser(corps) }

    static func decouper(_ cible: String) -> (String, [String: String]) {
        var c = cible
        var q = ""
        if let i = c.firstIndex(of: "?") {
            q = String(c[c.index(after: i)...])
            c = String(c[..<i])
        }
        if let i = c.firstIndex(of: "#") { c = String(c[..<i]) }
        var r: [String: String] = [:]
        for paire in q.split(separator: "&", omittingEmptySubsequences: true) {
            let morceaux = paire.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let k = decoderPourcent(String(morceaux[0]), plusEspace: true)
            let v = morceaux.count > 1 ? decoderPourcent(String(morceaux[1]), plusEspace: true) : ""
            if r[k] == nil { r[k] = v }
        }
        return (decoderPourcent(c, plusEspace: false), r)
    }

    static func decoderPourcent(_ s: String, plusEspace: Bool) -> String {
        var o: [UInt8] = []
        let u = Array(s.utf8)
        var i = 0
        func hex(_ c: UInt8) -> UInt8? {
            switch c {
            case 0x30...0x39: return c - 0x30
            case 0x41...0x46: return c - 0x41 + 10
            case 0x61...0x66: return c - 0x61 + 10
            default: return nil
            }
        }
        while i < u.count {
            if u[i] == UInt8(ascii: "%"), i + 2 < u.count, let a = hex(u[i + 1]), let b = hex(u[i + 2]) {
                o.append(a << 4 | b)
                i += 3
            } else if plusEspace, u[i] == UInt8(ascii: "+") {
                o.append(0x20)
                i += 1
            } else {
                o.append(u[i])
                i += 1
            }
        }
        return String(decoding: o, as: UTF8.self)
    }
}

/// Écrit le corps d'une réponse en flux (événements MCP) : morceaux « chunked ».
public protocol EcrivainFlux: Sendable {
    func ecrire(_ d: Data) async throws
}

public struct ReponseHTTP: Sendable {
    public enum Corps: Sendable {
        case donnees(Data)
        /// Corps envoyé au fil de l'eau (Transfer-Encoding: chunked).
        case flux(@Sendable (EcrivainFlux) async throws -> Void)
        /// Passage en WebSocket : le serveur répond 101 puis confie la connexion à la fonction.
        case websocket(@Sendable (ConnexionWebSocket) async -> Void)
    }

    public var statut: Int
    public var entetes: EntetesHTTP
    public var corps: Corps

    public init(statut: Int = 200, entetes: EntetesHTTP = EntetesHTTP(), corps: Corps = .donnees(Data())) {
        self.statut = statut
        self.entetes = entetes
        self.corps = corps
    }

    public static func donnees(_ d: Data, type: String, statut: Int = 200, entetes: [(String, String)] = []) -> ReponseHTTP {
        var e = EntetesHTTP(entetes)
        e["Content-Type"] = type
        return ReponseHTTP(statut: statut, entetes: e, corps: .donnees(d))
    }

    /// Comme `web.Response(text=…, content_type=…)` : UTF-8 annoncé.
    public static func texte(_ t: String, type: String = "text/plain", statut: Int = 200, entetes: [(String, String)] = []) -> ReponseHTTP {
        donnees(Data(t.utf8), type: type + "; charset=utf-8", statut: statut, entetes: entetes)
    }

    /// Comme `web.json_response`.
    public static func json(_ v: ValeurJSON, statut: Int = 200, entetes: [(String, String)] = []) -> ReponseHTTP {
        donnees(v.donnees(), type: "application/json; charset=utf-8", statut: statut, entetes: entetes)
    }

    /// Erreur au format d'aiohttp : « 401: Unauthorized », ou le texte donné.
    public static func erreur(_ statut: Int, _ message: String? = nil, entetes: [(String, String)] = []) -> ReponseHTTP {
        ReponseHTTP.texte(message ?? "\(statut): \(raison(statut))", statut: statut, entetes: entetes)
    }

    public static func raison(_ s: Int) -> String {
        switch s {
        case 100: return "Continue"
        case 101: return "Switching Protocols"
        case 200: return "OK"
        case 202: return "Accepted"
        case 204: return "No Content"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 408: return "Request Timeout"
        case 413: return "Request Entity Too Large"
        case 414: return "Request-URI Too Long"
        case 426: return "Upgrade Required"
        case 431: return "Request Header Fields Too Large"
        case 500: return "Internal Server Error"
        case 501: return "Not Implemented"
        case 503: return "Service Unavailable"
        case 505: return "HTTP Version Not Supported"
        default: return "Statut"
        }
    }

    /// Ligne d'état et en-têtes (le corps est ajouté par le serveur).
    public func entete(longueur: Int?, garderOuvert: Bool, enFlux: Bool = false) -> Data {
        var s = "HTTP/1.1 \(statut) \(ReponseHTTP.raison(statut))\r\n"
        var e = entetes
        if statut != 101 {
            if enFlux {
                e["Transfer-Encoding"] = "chunked"
                e["Content-Length"] = nil
            } else if let n = longueur {
                e["Content-Length"] = String(n)
            }
            if e["Connection"] == nil { e["Connection"] = garderOuvert ? "keep-alive" : "close" }
            if e["Server"] == nil { e["Server"] = "Orso" }
            if e["Date"] == nil { e["Date"] = ReponseHTTP.dateHTTP(Date()) }
        }
        for (n, v) in e.liste {
            // pas d'injection d'en-tête : retours à la ligne retirés
            let nn = n.filter { !$0.isNewline }, vv = v.filter { !$0.isNewline }
            s += "\(nn): \(vv)\r\n"
        }
        s += "\r\n"
        return Data(s.utf8)
    }

    static func dateHTTP(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return f.string(from: d)
    }
}

/// Types MIME des fichiers servis.
public enum TypesMIME {
    public static func pour(_ nomFichier: String) -> String {
        switch (nomFichier as NSString).pathExtension.lowercased() {
        case "html", "htm": return "text/html; charset=utf-8"
        case "js", "mjs": return "text/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "json": return "application/json; charset=utf-8"
        case "txt": return "text/plain; charset=utf-8"
        case "svg": return "image/svg+xml"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "ico": return "image/x-icon"
        case "wasm": return "application/wasm"
        case "shortcut": return "application/octet-stream"
        default: return "application/octet-stream"
        }
    }
}

/// Limites de taille (comme avant avec aiohttp).
public struct LimitesHTTP: Sendable {
    /// Ligne de requête + en-têtes.
    public var entetes = 16 * 1024
    /// Corps d'une requête (aiohttp : `client_max_size=4 Mio`).
    public var corps = 4 * 1024 * 1024
    /// Message WebSocket texte (aiohttp : `max_msg_size=64 Kio`).
    public var messageTexte = 64 * 1024
    /// Message WebSocket binaire (son du micro : 3 200 octets par 100 ms ; marge large).
    public var messageBinaire = 64 * 1024
    public init() {}
}

public enum ErreurHTTP: Error, Equatable, CustomStringConvertible {
    case malFormee(String)
    case tropGrand(Int)        // statut à renvoyer : 413, 414 ou 431
    case versionNonPriseEnCharge
    case nonImplemente(String)

    public var statut: Int {
        switch self {
        case .malFormee: return 400
        case .tropGrand(let s): return s
        case .versionNonPriseEnCharge: return 505
        case .nonImplemente: return 501
        }
    }
    public var description: String {
        switch self {
        case .malFormee(let m): return "requête mal formée (\(m))"
        case .tropGrand(let s): return "requête trop grande (\(s))"
        case .versionNonPriseEnCharge: return "version HTTP non prise en charge"
        case .nonImplemente(let m): return "non pris en charge (\(m))"
        }
    }
}

/// Analyse incrémentale des requêtes : on lui donne les octets reçus, elle rend les requêtes complètes.
/// Gère Content-Length, le corps « chunked », plusieurs requêtes à la suite (keep-alive) et `Expect: 100-continue`.
public struct AnalyseurHTTP: Sendable {
    public var limites: LimitesHTTP
    private var tampon: [UInt8] = []
    private var enCours: RequeteHTTP?
    private var resteCorps = 0
    private var morceaux = false
    private var corpsMorceaux: [UInt8] = []
    /// `Expect: 100-continue` vu pour la requête en cours : le serveur doit répondre « 100 Continue ».
    public private(set) var attendContinuer = false

    public init(limites: LimitesHTTP = LimitesHTTP()) { self.limites = limites }

    /// Octets reçus mais pas encore utilisés (après une mise à niveau WebSocket, ce sont déjà des trames).
    public var reste: Data { Data(tampon) }

    public mutating func continuerVu() { attendContinuer = false }

    public mutating func ajouter(_ d: Data) { tampon.append(contentsOf: d) }

    /// Rend la prochaine requête complète, ou nil s'il faut plus d'octets.
    public mutating func suivante() throws -> RequeteHTTP? {
        if enCours == nil {
            // lignes vides tolérées avant une requête (RFC 9112 §2.2)
            while tampon.count >= 2, tampon[0] == 0x0D, tampon[1] == 0x0A { tampon.removeFirst(2) }
            guard let fin = chercher([0x0D, 0x0A, 0x0D, 0x0A], dans: tampon) else {
                if tampon.count > limites.entetes {
                    throw ErreurHTTP.tropGrand(chercher([0x0D, 0x0A], dans: tampon) == nil ? 414 : 431)
                }
                return nil
            }
            guard fin + 4 <= limites.entetes else { throw ErreurHTTP.tropGrand(431) }
            let tete = Array(tampon[0..<fin])
            tampon.removeFirst(fin + 4)
            var r = try AnalyseurHTTP.tete(tete)
            let te = r.entetes["Transfer-Encoding"]?.lowercased()
            if let te {
                guard te.split(separator: ",").last?.trimmingCharacters(in: .whitespaces) == "chunked" else {
                    throw ErreurHTTP.nonImplemente("Transfer-Encoding")
                }
                if r.entetes["Content-Length"] != nil { throw ErreurHTTP.malFormee("Content-Length et chunked") }
                morceaux = true
                corpsMorceaux = []
            } else if let cl = r.entetes["Content-Length"] {
                // doublons « 5, 5 » refusés aussi : une seule valeur numérique
                guard let n = Int(cl.trimmingCharacters(in: .whitespaces)), n >= 0, cl.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == " ") }) else {
                    throw ErreurHTTP.malFormee("Content-Length")
                }
                guard n <= limites.corps else { throw ErreurHTTP.tropGrand(413) }
                resteCorps = n
                morceaux = false
            } else {
                resteCorps = 0
                morceaux = false
            }
            attendContinuer = r.version == "HTTP/1.1" && r.entetes["Expect"]?.lowercased() == "100-continue"
                && (morceaux || resteCorps > 0)
            r.corps = Data()
            enCours = r
        }
        if morceaux {
            guard try lireMorceaux() else { return nil }
            var r = enCours!
            r.corps = Data(corpsMorceaux)
            enCours = nil
            morceaux = false
            corpsMorceaux = []
            attendContinuer = false
            return r
        }
        guard tampon.count >= resteCorps else { return nil }
        var r = enCours!
        r.corps = Data(tampon[0..<resteCorps])
        tampon.removeFirst(resteCorps)
        enCours = nil
        attendContinuer = false
        return r
    }

    /// Corps « chunked » : vrai quand le dernier morceau (taille 0) et les en-têtes de fin sont lus.
    private mutating func lireMorceaux() throws -> Bool {
        while true {
            guard let eol = chercher([0x0D, 0x0A], dans: tampon) else {
                if tampon.count > 1024 { throw ErreurHTTP.malFormee("taille de morceau") }
                return false
            }
            let ligne = String(decoding: tampon[0..<eol], as: UTF8.self)
            let hex = ligne.split(separator: ";", maxSplits: 1).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            guard !hex.isEmpty, hex.count <= 8, let n = Int(hex, radix: 16) else { throw ErreurHTTP.malFormee("taille de morceau") }
            if n == 0 {
                // en-têtes de fin (ignorés) puis ligne vide
                guard let fin = chercher([0x0D, 0x0A, 0x0D, 0x0A], dans: tampon, depuis: eol) else {
                    if tampon.count > limites.entetes { throw ErreurHTTP.tropGrand(431) }
                    return false
                }
                tampon.removeFirst(fin + 4)
                return true
            }
            guard corpsMorceaux.count + n <= limites.corps else { throw ErreurHTTP.tropGrand(413) }
            guard tampon.count >= eol + 2 + n + 2 else { return false }
            guard tampon[eol + 2 + n] == 0x0D, tampon[eol + 2 + n + 1] == 0x0A else { throw ErreurHTTP.malFormee("fin de morceau") }
            corpsMorceaux.append(contentsOf: tampon[(eol + 2)..<(eol + 2 + n)])
            tampon.removeFirst(eol + 2 + n + 2)
        }
    }

    static func tete(_ o: [UInt8]) throws -> RequeteHTTP {
        guard let texte = String(bytes: o, encoding: .utf8) ?? String(bytes: o, encoding: .isoLatin1) else {
            throw ErreurHTTP.malFormee("encodage")
        }
        var lignes = texte.components(separatedBy: "\r\n")
        let premiere = lignes.removeFirst()
        let p = premiere.split(separator: " ", omittingEmptySubsequences: false)
        guard p.count == 3 else { throw ErreurHTTP.malFormee("ligne de requête") }
        let methode = String(p[0]), cible = String(p[1]), version = String(p[2])
        guard !methode.isEmpty, methode.allSatisfy({ $0.isASCII && ($0.isUppercase || $0 == "-") }) else {
            throw ErreurHTTP.malFormee("méthode")
        }
        guard version == "HTTP/1.1" || version == "HTTP/1.0" else {
            if version.hasPrefix("HTTP/") { throw ErreurHTTP.versionNonPriseEnCharge }
            throw ErreurHTTP.malFormee("version")
        }
        guard cible.hasPrefix("/") || cible == "*" || cible.hasPrefix("http://") || cible.hasPrefix("https://"),
              !cible.contains(where: { $0.isWhitespace || ($0.asciiValue ?? 0x20) < 0x20 }) else {
            throw ErreurHTTP.malFormee("cible")
        }
        var e = EntetesHTTP()
        for l in lignes where !l.isEmpty {
            guard let i = l.firstIndex(of: ":"), i != l.startIndex else { throw ErreurHTTP.malFormee("en-tête") }
            let nom = String(l[..<i])
            // pas d'espace avant « : » ni de ligne repliée (obs-fold) : source d'attaques par contrebande
            guard !nom.contains(where: { $0 == " " || $0 == "\t" }), !(l.first == " " || l.first == "\t") else {
                throw ErreurHTTP.malFormee("en-tête")
            }
            e.ajouter(nom, l[l.index(after: i)...].trimmingCharacters(in: CharacterSet(charactersIn: " \t")))
        }
        if version == "HTTP/1.1", e["Host"] == nil { throw ErreurHTTP.malFormee("Host absent") }
        // forme absolue : on garde le chemin
        var c = cible
        if c.hasPrefix("http://") || c.hasPrefix("https://"), let u = URLComponents(string: c) {
            c = (u.percentEncodedPath.isEmpty ? "/" : u.percentEncodedPath) + (u.percentEncodedQuery.map { "?" + $0 } ?? "")
        }
        return RequeteHTTP(methode: methode, cible: c, version: version, entetes: e)
    }

    /// La connexion reste-t-elle ouverte après cette requête ?
    public static func garderOuvert(_ r: RequeteHTTP) -> Bool {
        if r.entetes.contientMot("Connection", "close") { return false }
        if r.version == "HTTP/1.0" { return r.entetes.contientMot("Connection", "keep-alive") }
        return true
    }
}

func chercher(_ motif: [UInt8], dans t: [UInt8], depuis: Int = 0) -> Int? {
    guard t.count >= motif.count, depuis <= t.count - motif.count else { return nil }
    var i = depuis
    while i <= t.count - motif.count {
        if t[i] == motif[0] {
            var ok = true
            for j in 1..<motif.count where t[i + j] != motif[j] { ok = false; break }
            if ok { return i }
        }
        i += 1
    }
    return nil
}
