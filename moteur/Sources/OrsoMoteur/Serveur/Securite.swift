import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// SHA-1 (RFC 3174), seulement pour la poignée de main WebSocket (RFC 6455 l'impose).
/// Jamais pour protéger un secret.
public struct SHA1 {
    private var h: (UInt32, UInt32, UInt32, UInt32, UInt32) = (0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0)
    private var tampon: [UInt8] = []
    private var longueur: UInt64 = 0      // en octets

    public init() {}

    public mutating func ajouter<S: Sequence>(_ octets: S) where S.Element == UInt8 {
        for o in octets {
            tampon.append(o)
            longueur &+= 1
            if tampon.count == 64 {
                bloc(tampon)
                tampon.removeAll(keepingCapacity: true)
            }
        }
    }

    public mutating func finir() -> [UInt8] {
        let bits = longueur &* 8
        var fin = tampon
        fin.append(0x80)
        while fin.count % 64 != 56 { fin.append(0) }
        for i in (0..<8).reversed() { fin.append(UInt8(truncatingIfNeeded: bits >> (UInt64(i) * 8))) }
        var i = 0
        while i < fin.count {
            bloc(Array(fin[i..<i + 64]))
            i += 64
        }
        tampon.removeAll()
        var r: [UInt8] = []
        for v in [h.0, h.1, h.2, h.3, h.4] {
            r += [UInt8(v >> 24), UInt8(truncatingIfNeeded: v >> 16), UInt8(truncatingIfNeeded: v >> 8), UInt8(truncatingIfNeeded: v)]
        }
        return r
    }

    public static func empreinte<S: Sequence>(_ octets: S) -> [UInt8] where S.Element == UInt8 {
        var s = SHA1()
        s.ajouter(octets)
        return s.finir()
    }

    private mutating func bloc(_ m: [UInt8]) {
        var w = [UInt32](repeating: 0, count: 80)
        for t in 0..<16 {
            w[t] = UInt32(m[t * 4]) << 24 | UInt32(m[t * 4 + 1]) << 16 | UInt32(m[t * 4 + 2]) << 8 | UInt32(m[t * 4 + 3])
        }
        for t in 16..<80 {
            let x = w[t - 3] ^ w[t - 8] ^ w[t - 14] ^ w[t - 16]
            w[t] = x << 1 | x >> 31
        }
        var (a, b, c, d, e) = h
        for t in 0..<80 {
            let f: UInt32, k: UInt32
            switch t {
            case 0..<20: f = (b & c) | (~b & d); k = 0x5A827999
            case 20..<40: f = b ^ c ^ d; k = 0x6ED9EBA1
            case 40..<60: f = (b & c) | (b & d) | (c & d); k = 0x8F1BBCDC
            default: f = b ^ c ^ d; k = 0xCA62C1D6
            }
            let temp = (a << 5 | a >> 27) &+ f &+ e &+ k &+ w[t]
            e = d; d = c; c = b << 30 | b >> 2; b = a; a = temp
        }
        h = (h.0 &+ a, h.1 &+ b, h.2 &+ c, h.3 &+ d, h.4 &+ e)
    }
}

public enum Securite {
    /// Comparaison en temps constant (comme `hmac.compare_digest`) : la durée ne dépend pas
    /// de l'endroit où les deux textes diffèrent.
    public static func egaux(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        var diff = UInt8(truncatingIfNeeded: x.count ^ y.count)
        diff |= x.count == y.count ? 0 : 1
        let n = max(x.count, y.count)
        for i in 0..<n {
            let p = i < x.count ? x[i] : 0
            let q = i < y.count ? y[i] : 0
            diff |= p ^ q
        }
        return diff == 0
    }

    /// Jeton valable : 32 caractères ou plus, et identique au jeton attendu (temps constant).
    public static func jetonValable(recu: String, attendu: String) -> Bool {
        attendu.utf8.count >= 32 && egaux(recu, attendu)
    }

    /// Octets aléatoires du système (getrandom / arc4random), pour les codes à usage unique.
    public static func aleatoire(_ n: Int) -> [UInt8] {
        var g = SystemRandomNumberGenerator()        // source cryptographique du système
        return (0..<n).map { _ in UInt8.random(in: 0...255, using: &g) }
    }

    /// Équivalent de `secrets.token_urlsafe(n)` : base64 « URL » sans « = ».
    public static func jetonURL(_ n: Int) -> String { base64URL(aleatoire(n)) }

    public static func base64URL(_ o: [UInt8]) -> String {
        Data(o).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// `Authorization: Bearer xxx` → `xxx` (comme `removeprefix("Bearer ").strip()`).
    public static func porteur(_ entete: String?, retirerEspaces: Bool = true) -> String {
        var r = entete ?? ""
        if r.hasPrefix("Bearer ") { r.removeFirst(7) }
        return retirerEspaces ? r.trimmingCharacters(in: .whitespacesAndNewlines) : r
    }
}
