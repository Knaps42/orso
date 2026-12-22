import Foundation

/// Icône de la page iPhone (écran d'accueil) : même dessin que l'ancien `icone()` (PIL) — un écran
/// clair sur fond bleu avec un pointeur — rendu ici sans dépendance, en PNG.
public enum Icone {
    public static let png: Data = dessiner()

    static func dessiner() -> Data {
        let l = 180, h = 180
        var px = [UInt8](repeating: 0, count: l * h * 3)
        func remplir(_ c: (UInt8, UInt8, UInt8), _ dedans: (Double, Double) -> Bool) {
            for y in 0..<h {
                for x in 0..<l where dedans(Double(x) + 0.5, Double(y) + 0.5) {
                    let i = (y * l + x) * 3
                    px[i] = c.0; px[i + 1] = c.1; px[i + 2] = c.2
                }
            }
        }
        // rectangle arrondi au sens de PIL : bornes incluses
        func arrondi(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, _ r: Double) -> (Double, Double) -> Bool {
            let x1 = x1 + 1, y1 = y1 + 1
            return { x, y in
                guard x >= x0, x <= x1, y >= y0, y <= y1 else { return false }
                let cx = x < x0 + r ? x0 + r : (x > x1 - r ? x1 - r : x)
                let cy = y < y0 + r ? y0 + r : (y > y1 - r ? y1 - r : y)
                return (x - cx) * (x - cx) + (y - cy) * (y - cy) <= r * r
            }
        }
        func polygone(_ p: [(Double, Double)]) -> (Double, Double) -> Bool {
            { x, y in
                var dedans = false
                var j = p.count - 1
                for i in 0..<p.count {
                    let (xi, yi) = p[i], (xj, yj) = p[j]
                    if (yi > y) != (yj > y), x < (xj - xi) * (y - yi) / (yj - yi) + xi { dedans.toggle() }
                    j = i
                }
                return dedans
            }
        }
        let clair: (UInt8, UInt8, UInt8) = (0xec, 0xef, 0xf2)
        remplir((0x2b, 0x5f, 0x8f)) { _, _ in true }
        remplir(clair, arrondi(30, 42, 150, 118, 10))
        remplir(clair, arrondi(72, 118, 108, 134, 2))
        remplir(clair, arrondi(54, 132, 126, 140, 4))
        remplir((0x15, 0x18, 0x1c), polygone([(78, 58), (78, 102), (89, 92), (97, 110), (105, 106), (97, 89), (111, 88)]))
        return PNG.rvb(largeur: l, hauteur: h, pixels: px)
    }
}

/// Encodeur PNG minimal (RVB 8 bits), compression « deflate » à codes de Huffman fixes.
enum PNG {
    static func rvb(largeur: Int, hauteur: Int, pixels: [UInt8]) -> Data {
        var brut: [UInt8] = []
        brut.reserveCapacity((largeur * 3 + 1) * hauteur)
        for y in 0..<hauteur {
            brut.append(0)      // pas de filtre
            brut += pixels[(y * largeur * 3)..<((y + 1) * largeur * 3)]
        }
        var o: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        func morceau(_ type: String, _ d: [UInt8]) {
            o += be32(UInt32(d.count))
            let t = Array(type.utf8) + d
            o += t
            o += be32(crc32(t))
        }
        morceau("IHDR", be32(UInt32(largeur)) + be32(UInt32(hauteur)) + [8, 2, 0, 0, 0])
        morceau("IDAT", zlib(brut, distances: [3, largeur * 3 + 1]))
        morceau("IEND", [])
        return Data(o)
    }

    static func be32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8(truncatingIfNeeded: v >> 16), UInt8(truncatingIfNeeded: v >> 8), UInt8(truncatingIfNeeded: v)] }

    static func crc32(_ d: [UInt8]) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for o in d {
            c ^= UInt32(o)
            for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        }
        return ~c
    }

    static func adler32(_ d: [UInt8]) -> UInt32 {
        var a: UInt32 = 1, b: UInt32 = 0
        for o in d {
            a = (a + UInt32(o)) % 65521
            b = (b + a) % 65521
        }
        return b << 16 | a
    }

    /// Flux zlib : un seul bloc à codes fixes ; répétitions cherchées aux `distances` données (pixel précédent, ligne précédente).
    static func zlib(_ d: [UInt8], distances: [Int]) -> [UInt8] {
        var bits = Bits()
        bits.ecrire(1, 1)       // dernier bloc
        bits.ecrire(1, 2)       // codes fixes
        var i = 0
        while i < d.count {
            var meilleure = (longueur: 0, distance: 0)
            for dist in distances where dist <= i {
                var n = 0
                while n < 258, i + n < d.count, d[i + n] == d[i + n - dist] { n += 1 }
                if n > meilleure.longueur { meilleure = (n, dist) }
            }
            if meilleure.longueur >= 3 {
                bits.longueur(meilleure.longueur)
                bits.distance(meilleure.distance)
                i += meilleure.longueur
            } else {
                bits.litteral(Int(d[i]))
                i += 1
            }
        }
        bits.litteral(256)      // fin du bloc
        return [0x78, 0x01] + bits.octets() + be32(adler32(d))
    }

    struct Bits {
        private var o: [UInt8] = []
        private var acc: UInt32 = 0
        private var n: UInt32 = 0

        /// Bits de poids faible d'abord (en-têtes, bits supplémentaires).
        mutating func ecrire(_ v: Int, _ nb: Int) {
            acc |= UInt32(v) << n
            n += UInt32(nb)
            while n >= 8 {
                o.append(UInt8(truncatingIfNeeded: acc))
                acc >>= 8
                n -= 8
            }
        }
        /// Code de Huffman : bit de poids fort d'abord.
        mutating func code(_ c: Int, _ nb: Int) {
            var r = 0
            for k in 0..<nb { r |= ((c >> k) & 1) << (nb - 1 - k) }
            ecrire(r, nb)
        }
        mutating func litteral(_ s: Int) {
            switch s {
            case 0...143: code(0x30 + s, 8)
            case 144...255: code(0x190 + s - 144, 9)
            case 256...279: code(s - 256, 7)
            default: code(0xC0 + s - 280, 8)
            }
        }
        static let basesLongueur = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
        static let extrasLongueur = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
        static let basesDistance = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073,
                                    4097, 6145, 8193, 12289, 16385, 24577]
        static let extrasDistance = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]

        mutating func longueur(_ l: Int) {
            var k = Bits.basesLongueur.count - 1
            while Bits.basesLongueur[k] > l { k -= 1 }
            litteral(257 + k)
            ecrire(l - Bits.basesLongueur[k], Bits.extrasLongueur[k])
        }
        mutating func distance(_ d: Int) {
            var k = Bits.basesDistance.count - 1
            while Bits.basesDistance[k] > d { k -= 1 }
            code(k, 5)
            ecrire(d - Bits.basesDistance[k], Bits.extrasDistance[k])
        }
        mutating func octets() -> [UInt8] {
            if n > 0 { o.append(UInt8(truncatingIfNeeded: acc)); acc = 0; n = 0 }
            return o
        }
    }
}
