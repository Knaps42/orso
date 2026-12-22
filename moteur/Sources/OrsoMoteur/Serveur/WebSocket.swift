import Foundation

// WebSocket (RFC 6455) : poignée de main, trames, messages fragmentés, ping/pong, fermeture avec code.

public enum PoigneeWebSocket {
    public static let guid = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

    /// `Sec-WebSocket-Accept` pour une clé `Sec-WebSocket-Key`.
    public static func accepter(cle: String) -> String {
        Data(SHA1.empreinte(Array((cle.trimmingCharacters(in: .whitespaces) + guid).utf8))).base64EncodedString()
    }

    /// Vérifie la demande de passage en WebSocket ; rend la clé acceptée, ou le statut d'erreur (400 / 426).
    public static func verifier(_ r: RequeteHTTP) -> Result<String, ErreurPoignee> {
        guard r.methode == "GET" else { return .failure(.init(statut: 405, texte: "GET attendu")) }
        guard r.version == "HTTP/1.1" else { return .failure(.init(statut: 400, texte: "HTTP/1.1 attendu")) }
        guard r.entetes.contientMot("Upgrade", "websocket") else {
            return .failure(.init(statut: 400, texte: "No WebSocket UPGRADE hdr: \(r.entetes["Upgrade"] ?? "None")\n Can \"Upgrade\" only to \"WebSocket\"."))
        }
        guard r.entetes.contientMot("Connection", "upgrade") else { return .failure(.init(statut: 400, texte: "No CONNECTION upgrade hdr")) }
        guard r.entetes["Sec-WebSocket-Version"]?.trimmingCharacters(in: .whitespaces) == "13" else {
            return .failure(.init(statut: 400, texte: "Unsupported version", entetes: [("Sec-WebSocket-Version", "13")]))
        }
        guard let cle = r.entetes["Sec-WebSocket-Key"]?.trimmingCharacters(in: .whitespaces),
              let brut = Data(base64Encoded: cle), brut.count == 16 else {
            return .failure(.init(statut: 400, texte: "Handshake error"))
        }
        return .success(accepter(cle: cle))
    }

    public struct ErreurPoignee: Error, Equatable {
        public var statut: Int
        public var texte: String
        public var entetes: [(String, String)] = []
        public static func == (a: ErreurPoignee, b: ErreurPoignee) -> Bool { a.statut == b.statut && a.texte == b.texte }
    }

    public static func reponse101(accept: String) -> ReponseHTTP {
        var e = EntetesHTTP()
        e["Upgrade"] = "websocket"
        e["Connection"] = "Upgrade"
        e["Sec-WebSocket-Accept"] = accept
        return ReponseHTTP(statut: 101, entetes: e)
    }
}

public enum CodeOp: UInt8, Sendable {
    case suite = 0x0, texte = 0x1, binaire = 0x2, fermeture = 0x8, ping = 0x9, pong = 0xA
    var controle: Bool { rawValue & 0x8 != 0 }
}

public struct Trame: Sendable, Equatable {
    public var fin: Bool
    public var op: CodeOp
    public var charge: Data
    public init(fin: Bool = true, op: CodeOp, charge: Data = Data()) { self.fin = fin; self.op = op; self.charge = charge }

    /// Encode la trame. `masque` : obligatoire côté client (4 octets), absent côté serveur.
    public func encoder(masque: [UInt8]? = nil) -> Data {
        var o: [UInt8] = [(fin ? 0x80 : 0) | op.rawValue]
        let n = charge.count
        let m: UInt8 = masque == nil ? 0 : 0x80
        if n < 126 {
            o.append(m | UInt8(n))
        } else if n <= 0xFFFF {
            o.append(m | 126)
            o += [UInt8(n >> 8), UInt8(n & 0xFF)]
        } else {
            o.append(m | 127)
            for i in (0..<8).reversed() { o.append(UInt8(truncatingIfNeeded: UInt64(n) >> (UInt64(i) * 8))) }
        }
        if let masque {
            precondition(masque.count == 4)
            o += masque
            var c = [UInt8](charge)
            for i in 0..<c.count { c[i] ^= masque[i & 3] }
            o += c
        } else {
            o += charge
        }
        return Data(o)
    }

    public static func fermeture(code: UInt16, raison: String = "") -> Trame {
        var d = Data([UInt8(code >> 8), UInt8(code & 0xFF)])
        d.append(contentsOf: Array(raison.utf8.prefix(123)))
        return Trame(op: .fermeture, charge: d)
    }
}

/// Codes de fermeture utilisés.
public enum CodeFermeture {
    public static let normale: UInt16 = 1000
    public static let partie: UInt16 = 1001
    public static let protocole: UInt16 = 1002
    public static let donneesInvalides: UInt16 = 1007
    public static let tropGrand: UInt16 = 1009
    public static let erreurInterne: UInt16 = 1011
    /// Jeton refusé (comme l'ancien moteur).
    public static let jeton: UInt16 = 4401
}

public enum ErreurWebSocket: Error, Equatable {
    case protocole(String)
    case tropGrand
    case texteInvalide
    case fermee

    public var code: UInt16 {
        switch self {
        case .protocole: return CodeFermeture.protocole
        case .tropGrand: return CodeFermeture.tropGrand
        case .texteInvalide: return CodeFermeture.donneesInvalides
        case .fermee: return CodeFermeture.normale
        }
    }
}

/// Décodeur incrémental de trames.
public struct DecodeurTrames: Sendable {
    /// Le serveur exige des trames masquées (client → serveur) ; le client de test, l'inverse.
    public var exigerMasque: Bool
    public var tailleMax: Int
    private var tampon: [UInt8] = []

    public init(exigerMasque: Bool = true, tailleMax: Int = 1 << 20) {
        self.exigerMasque = exigerMasque
        self.tailleMax = tailleMax
    }

    public mutating func ajouter(_ d: Data) { tampon.append(contentsOf: d) }
    public mutating func ajouter(_ d: [UInt8]) { tampon.append(contentsOf: d) }

    public mutating func suivante() throws -> Trame? {
        guard tampon.count >= 2 else { return nil }
        let b0 = tampon[0], b1 = tampon[1]
        guard b0 & 0x70 == 0 else { throw ErreurWebSocket.protocole("bits réservés") }
        guard let op = CodeOp(rawValue: b0 & 0x0F) else { throw ErreurWebSocket.protocole("code inconnu") }
        let fin = b0 & 0x80 != 0
        let masque = b1 & 0x80 != 0
        if exigerMasque != masque { throw ErreurWebSocket.protocole(masque ? "trame masquée" : "trame non masquée") }
        var n = Int(b1 & 0x7F)
        var i = 2
        if n == 126 {
            guard tampon.count >= 4 else { return nil }
            n = Int(tampon[2]) << 8 | Int(tampon[3])
            guard n >= 126 else { throw ErreurWebSocket.protocole("longueur non minimale") }
            i = 4
        } else if n == 127 {
            guard tampon.count >= 10 else { return nil }
            var v: UInt64 = 0
            for k in 2..<10 { v = v << 8 | UInt64(tampon[k]) }
            guard v >> 63 == 0 else { throw ErreurWebSocket.protocole("longueur") }
            guard v > 0xFFFF else { throw ErreurWebSocket.protocole("longueur non minimale") }
            guard v <= UInt64(tailleMax) else { throw ErreurWebSocket.tropGrand }
            n = Int(v)
            i = 10
        }
        if op.controle {
            guard fin else { throw ErreurWebSocket.protocole("contrôle fragmenté") }
            guard n <= 125 else { throw ErreurWebSocket.protocole("contrôle trop long") }
        }
        guard n <= tailleMax else { throw ErreurWebSocket.tropGrand }
        var cle: [UInt8] = []
        if masque {
            guard tampon.count >= i + 4 else { return nil }
            cle = Array(tampon[i..<i + 4])
            i += 4
        }
        guard tampon.count >= i + n else { return nil }
        var charge = Array(tampon[i..<i + n])
        if masque { for k in 0..<charge.count { charge[k] ^= cle[k & 3] } }
        tampon.removeFirst(i + n)
        return Trame(fin: fin, op: op, charge: Data(charge))
    }
}

/// Un message complet (fragments réassemblés).
public enum MessageWS: Sendable, Equatable {
    case texte(String)
    case binaire(Data)
}

/// Réassemble les fragments et applique les limites de taille par sorte de message.
public struct Reassembleur: Sendable {
    public var limiteTexte: Int
    public var limiteBinaire: Int
    private var op: CodeOp?
    private var morceaux = Data()

    public init(limiteTexte: Int, limiteBinaire: Int) {
        self.limiteTexte = limiteTexte
        self.limiteBinaire = limiteBinaire
    }

    /// Ajoute une trame de données ; rend le message quand il est complet.
    public mutating func ajouter(_ t: Trame) throws -> MessageWS? {
        switch t.op {
        case .texte, .binaire:
            guard op == nil else { throw ErreurWebSocket.protocole("message entamé non terminé") }
            op = t.op
            morceaux = Data()
        case .suite:
            guard op != nil else { throw ErreurWebSocket.protocole("suite sans début") }
        default:
            throw ErreurWebSocket.protocole("trame de contrôle")
        }
        morceaux.append(t.charge)
        if morceaux.count > (op == .texte ? limiteTexte : limiteBinaire) {
            op = nil
            morceaux = Data()
            throw ErreurWebSocket.tropGrand
        }
        guard t.fin else { return nil }
        defer { op = nil; morceaux = Data() }
        if op == .texte {
            guard let s = String(bytes: morceaux, encoding: .utf8) else { throw ErreurWebSocket.texteInvalide }
            return .texte(s)
        }
        return .binaire(morceaux)
    }
}

/// Une connexion WebSocket côté serveur, au-dessus d'un flux d'octets.
/// Répond seule aux ping, envoie un battement toutes les 20 s (comme `heartbeat=20` d'aiohttp)
/// et ferme si le pong ne revient pas.
public actor ConnexionWebSocket {
    public let flux: any FluxOctets
    public nonisolated let requete: RequeteHTTP
    private var decodeur: DecodeurTrames
    private var reassembleur: Reassembleur
    private var fermeEnvoye = false
    public private(set) var ferme = false
    /// Code de fermeture reçu du client, s'il y en a un.
    public private(set) var codeRecu: UInt16?
    private var dernierPong = Date()
    private var battement: Task<Void, Never>?
    private let journal: @Sendable (String) -> Void

    public init(flux: any FluxOctets, requete: RequeteHTTP, dejaRecu: Data = Data(), limites: LimitesHTTP = LimitesHTTP(),
                battement: Double? = 20, journal: @escaping @Sendable (String) -> Void = { _ in }) {
        self.flux = flux
        self.requete = requete
        self.journal = journal
        decodeur = DecodeurTrames(exigerMasque: true, tailleMax: max(limites.messageTexte, limites.messageBinaire))
        decodeur.ajouter(dejaRecu)
        reassembleur = Reassembleur(limiteTexte: limites.messageTexte, limiteBinaire: limites.messageBinaire)
        if let b = battement { Task { await self.lancerBattement(b) } }
    }

    private func lancerBattement(_ periode: Double) {
        battement = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(periode * 1e9))
                guard let self, !Task.isCancelled else { return }
                if await self.ferme { return }
                let envoi = Date()
                try? await self.envoyerTrame(Trame(op: .ping, charge: Data("o".utf8)))
                try? await Task.sleep(nanoseconds: UInt64(periode / 2 * 1e9))
                if await self.ferme { return }
                if await self.dernierPong < envoi {      // plus de réponse : téléphone parti sans le dire
                    await self.fermer(code: CodeFermeture.partie, raison: "")
                    return
                }
            }
        }
    }

    /// Prochain message (texte ou binaire), ou nil quand la connexion est fermée.
    public func recevoir() async -> MessageWS? {
        while !ferme {
            do {
                while let t = try decodeur.suivante() {
                    switch t.op {
                    case .ping:
                        try await envoyerTrame(Trame(op: .pong, charge: t.charge))
                    case .pong:
                        dernierPong = Date()
                    case .fermeture:
                        var code = CodeFermeture.normale
                        if t.charge.count >= 2 {
                            code = UInt16(t.charge[t.charge.startIndex]) << 8 | UInt16(t.charge[t.charge.startIndex + 1])
                            codeRecu = code
                        } else if t.charge.count == 1 {
                            code = CodeFermeture.protocole
                        }
                        await fermer(code: t.charge.isEmpty ? CodeFermeture.normale : code, raison: "")
                        return nil
                    default:
                        if let m = try reassembleur.ajouter(t) { return m }
                    }
                }
                let d = try await flux.lire(max: 65536)
                if d.isEmpty {
                    terminer()
                    return nil
                }
                decodeur.ajouter(d)
            } catch let e as ErreurWebSocket {
                journal("websocket : trame refusée (code \(e.code))")
                await fermer(code: e.code, raison: "")
                return nil
            } catch {
                terminer()
                return nil
            }
        }
        return nil
    }

    func envoyerTrame(_ t: Trame) async throws {
        guard !fermeEnvoye else { throw ErreurWebSocket.fermee }
        try await flux.ecrire(t.encoder())
    }

    public func envoyer(texte: String) async throws { try await envoyerTrame(Trame(op: .texte, charge: Data(texte.utf8))) }
    public func envoyer(binaire: Data) async throws { try await envoyerTrame(Trame(op: .binaire, charge: binaire)) }
    public func envoyer(json: ValeurJSON) async throws { try await envoyer(texte: json.serialiser()) }

    /// Ferme proprement : trame de fermeture avec code, puis fin du flux.
    public func fermer(code: UInt16 = CodeFermeture.normale, raison: String = "") async {
        if !fermeEnvoye {
            fermeEnvoye = true
            try? await flux.ecrire(Trame.fermeture(code: code, raison: raison).encoder())
        }
        terminer()
    }

    private func terminer() {
        guard !ferme else { return }
        ferme = true
        battement?.cancel()
        flux.fermer()
    }
}
