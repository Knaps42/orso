import Foundation

/// Une valeur JSON quelconque, pour les messages libres du téléphone, de MCP et des réponses HTTP.
/// Les booléens restent des booléens (le Python testait `d["ok"] is True` : `1` n'est pas `true`).
public enum ValeurJSON: Sendable, Equatable {
    case nul
    case booleen(Bool)
    case nombre(Double)
    case texte(String)
    case tableau([ValeurJSON])
    case objet([String: ValeurJSON])

    // MARK: lecture

    public subscript(_ cle: String) -> ValeurJSON? {
        if case .objet(let o) = self { return o[cle] }
        return nil
    }
    public var texte: String? { if case .texte(let t) = self { return t }; return nil }
    public var nombre: Double? { if case .nombre(let n) = self { return n }; return nil }
    public var booleen: Bool? { if case .booleen(let b) = self { return b }; return nil }
    public var objet: [String: ValeurJSON]? { if case .objet(let o) = self { return o }; return nil }
    public var tableau: [ValeurJSON]? { if case .tableau(let t) = self { return t }; return nil }
    public var estNul: Bool { if case .nul = self { return true }; return false }

    /// Équivalent de `str(v)` en Python, pour les champs lus « tels quels » (`str(d["texte"])`).
    public var enTexte: String {
        switch self {
        case .nul: return "None"
        case .booleen(let b): return b ? "True" : "False"
        case .nombre(let n): return ValeurJSON.ecrireNombre(n)
        case .texte(let t): return t
        default: return serialiser()
        }
    }

    /// Équivalent de `int(v)` en Python (nombre entier ou texte d'entier), sinon nil.
    public var entier: Int? {
        switch self {
        case .nombre(let n) where n.isFinite && abs(n) < 9e15: return Int(n)       // int(2.7) == 2
        case .booleen(let b): return b ? 1 : 0
        case .texte(let t): return Int(t.trimmingCharacters(in: .whitespaces))
        default: return nil
        }
    }

    /// Équivalent de `float(v)` en Python.
    public var reel: Double? {
        switch self {
        case .nombre(let n): return n
        case .booleen(let b): return b ? 1 : 0
        case .texte(let t): return Double(t.trimmingCharacters(in: .whitespaces))
        default: return nil
        }
    }

    // MARK: analyse

    public enum ErreurJSON: Error, CustomStringConvertible, Equatable {
        case invalide(Int)
        public var description: String {
            if case .invalide(let p) = self { return "JSON invalide (position \(p))" }
            return "JSON invalide"
        }
    }

    public static func analyser(_ donnees: Data) throws -> ValeurJSON {
        var a = AnalyseurJSON(octets: [UInt8](donnees))
        a.espaces()
        let v = try a.valeur(profondeur: 0)
        a.espaces()
        guard a.i == a.octets.count else { throw ErreurJSON.invalide(a.i) }
        return v
    }

    public static func analyser(_ texte: String) throws -> ValeurJSON {
        try analyser(Data(texte.utf8))
    }

    // MARK: écriture

    /// JSON compact, UTF-8 non échappé, `/` non échappé. `trie` : clés dans l'ordre (comme `sort_keys=True`).
    public func serialiser(trie: Bool = false) -> String {
        var s = ""
        ecrire(&s, trie: trie)
        return s
    }

    public func donnees(trie: Bool = false) -> Data { Data(serialiser(trie: trie).utf8) }

    private func ecrire(_ s: inout String, trie: Bool) {
        switch self {
        case .nul: s += "null"
        case .booleen(let b): s += b ? "true" : "false"
        case .nombre(let n): s += ValeurJSON.ecrireNombre(n)
        case .texte(let t): ValeurJSON.ecrireTexte(t, dans: &s)
        case .tableau(let t):
            s += "["
            for (i, v) in t.enumerated() {
                if i > 0 { s += "," }
                v.ecrire(&s, trie: trie)
            }
            s += "]"
        case .objet(let o):
            s += "{"
            let cles = trie ? o.keys.sorted() : Array(o.keys)
            for (i, k) in cles.enumerated() {
                if i > 0 { s += "," }
                ValeurJSON.ecrireTexte(k, dans: &s)
                s += ":"
                o[k]!.ecrire(&s, trie: trie)
            }
            s += "}"
        }
    }

    static func ecrireNombre(_ n: Double) -> String {
        guard n.isFinite else { return "null" }
        if n == n.rounded(), abs(n) < 1e15 { return String(Int64(n)) }
        return String(n)
    }

    static func ecrireTexte(_ t: String, dans s: inout String) {
        s += "\""
        for u in t.unicodeScalars {
            switch u {
            case "\"": s += "\\\""
            case "\\": s += "\\\\"
            case "\n": s += "\\n"
            case "\r": s += "\\r"
            case "\t": s += "\\t"
            case "\u{08}": s += "\\b"
            case "\u{0C}": s += "\\f"
            case "\u{2028}": s += "\\u2028"     // séparateurs de ligne : sûrs dans du JavaScript
            case "\u{2029}": s += "\\u2029"
            default:
                if u.value < 0x20 {
                    s += String(format: "\\u%04x", u.value)
                } else {
                    s.unicodeScalars.append(u)
                }
            }
        }
        s += "\""
    }
}

extension ValeurJSON: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral,
                      ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByNilLiteral {
    public init(stringLiteral v: String) { self = .texte(v) }
    public init(integerLiteral v: Int) { self = .nombre(Double(v)) }
    public init(floatLiteral v: Double) { self = .nombre(v) }
    public init(booleanLiteral v: Bool) { self = .booleen(v) }
    public init(arrayLiteral v: ValeurJSON...) { self = .tableau(v) }
    public init(dictionaryLiteral v: (String, ValeurJSON)...) {
        var o: [String: ValeurJSON] = [:]
        for (k, x) in v { o[k] = x }
        self = .objet(o)
    }
    public init(nilLiteral: ()) { self = .nul }
}

extension ValeurJSON {
    public init(_ t: String) { self = .texte(t) }
    public init(_ n: Int) { self = .nombre(Double(n)) }
    public init(_ n: Double) { self = .nombre(n) }
    public init(_ b: Bool) { self = .booleen(b) }
}

/// Analyseur JSON strict (RFC 8259), sans dépendre des particularités de Foundation sur Linux.
struct AnalyseurJSON {
    let octets: [UInt8]
    var i = 0
    static let profondeurMax = 128

    mutating func espaces() {
        while i < octets.count, [0x20, 0x09, 0x0A, 0x0D].contains(octets[i]) { i += 1 }
    }

    mutating func valeur(profondeur: Int) throws -> ValeurJSON {
        guard profondeur < AnalyseurJSON.profondeurMax, i < octets.count else { throw ValeurJSON.ErreurJSON.invalide(i) }
        switch octets[i] {
        case UInt8(ascii: "{"):
            i += 1
            var o: [String: ValeurJSON] = [:]
            espaces()
            if i < octets.count, octets[i] == UInt8(ascii: "}") { i += 1; return .objet(o) }
            while true {
                espaces()
                guard i < octets.count, octets[i] == UInt8(ascii: "\"") else { throw ValeurJSON.ErreurJSON.invalide(i) }
                let k = try texte()
                espaces()
                guard i < octets.count, octets[i] == UInt8(ascii: ":") else { throw ValeurJSON.ErreurJSON.invalide(i) }
                i += 1
                espaces()
                o[k] = try valeur(profondeur: profondeur + 1)
                espaces()
                guard i < octets.count else { throw ValeurJSON.ErreurJSON.invalide(i) }
                if octets[i] == UInt8(ascii: ",") { i += 1; continue }
                if octets[i] == UInt8(ascii: "}") { i += 1; return .objet(o) }
                throw ValeurJSON.ErreurJSON.invalide(i)
            }
        case UInt8(ascii: "["):
            i += 1
            var t: [ValeurJSON] = []
            espaces()
            if i < octets.count, octets[i] == UInt8(ascii: "]") { i += 1; return .tableau(t) }
            while true {
                espaces()
                t.append(try valeur(profondeur: profondeur + 1))
                espaces()
                guard i < octets.count else { throw ValeurJSON.ErreurJSON.invalide(i) }
                if octets[i] == UInt8(ascii: ",") { i += 1; continue }
                if octets[i] == UInt8(ascii: "]") { i += 1; return .tableau(t) }
                throw ValeurJSON.ErreurJSON.invalide(i)
            }
        case UInt8(ascii: "\""):
            return .texte(try texte())
        case UInt8(ascii: "t"): try mot("true"); return .booleen(true)
        case UInt8(ascii: "f"): try mot("false"); return .booleen(false)
        case UInt8(ascii: "n"): try mot("null"); return .nul
        default:
            return .nombre(try nombre())
        }
    }

    mutating func mot(_ m: String) throws {
        let u = Array(m.utf8)
        guard i + u.count <= octets.count, Array(octets[i..<i + u.count]) == u else { throw ValeurJSON.ErreurJSON.invalide(i) }
        i += u.count
    }

    mutating func nombre() throws -> Double {
        let debut = i
        func chiffres() -> Int {
            let d = i
            while i < octets.count, octets[i] >= 0x30, octets[i] <= 0x39 { i += 1 }
            return i - d
        }
        if i < octets.count, octets[i] == UInt8(ascii: "-") { i += 1 }
        guard i < octets.count else { throw ValeurJSON.ErreurJSON.invalide(i) }
        if octets[i] == UInt8(ascii: "0") { i += 1 } else if chiffres() == 0 { throw ValeurJSON.ErreurJSON.invalide(i) }
        if i < octets.count, octets[i] == UInt8(ascii: ".") {
            i += 1
            if chiffres() == 0 { throw ValeurJSON.ErreurJSON.invalide(i) }
        }
        if i < octets.count, octets[i] == UInt8(ascii: "e") || octets[i] == UInt8(ascii: "E") {
            i += 1
            if i < octets.count, octets[i] == UInt8(ascii: "+") || octets[i] == UInt8(ascii: "-") { i += 1 }
            if chiffres() == 0 { throw ValeurJSON.ErreurJSON.invalide(i) }
        }
        guard let s = String(bytes: octets[debut..<i], encoding: .ascii), let d = Double(s) else { throw ValeurJSON.ErreurJSON.invalide(debut) }
        return d
    }

    mutating func hex4() throws -> UInt32 {
        guard i + 4 <= octets.count else { throw ValeurJSON.ErreurJSON.invalide(i) }
        var v: UInt32 = 0
        for _ in 0..<4 {
            let c = octets[i]
            let x: UInt32
            switch c {
            case 0x30...0x39: x = UInt32(c - 0x30)
            case 0x41...0x46: x = UInt32(c - 0x41 + 10)
            case 0x61...0x66: x = UInt32(c - 0x61 + 10)
            default: throw ValeurJSON.ErreurJSON.invalide(i)
            }
            v = v << 4 | x
            i += 1
        }
        return v
    }

    mutating func texte() throws -> String {
        i += 1      // guillemet ouvrant
        var brut: [UInt8] = []
        while true {
            guard i < octets.count else { throw ValeurJSON.ErreurJSON.invalide(i) }
            let c = octets[i]
            if c == UInt8(ascii: "\"") { i += 1; break }
            if c < 0x20 { throw ValeurJSON.ErreurJSON.invalide(i) }
            if c != UInt8(ascii: "\\") { brut.append(c); i += 1; continue }
            i += 1
            guard i < octets.count else { throw ValeurJSON.ErreurJSON.invalide(i) }
            let e = octets[i]
            i += 1
            switch e {
            case UInt8(ascii: "\""): brut.append(0x22)
            case UInt8(ascii: "\\"): brut.append(0x5C)
            case UInt8(ascii: "/"): brut.append(0x2F)
            case UInt8(ascii: "b"): brut.append(0x08)
            case UInt8(ascii: "f"): brut.append(0x0C)
            case UInt8(ascii: "n"): brut.append(0x0A)
            case UInt8(ascii: "r"): brut.append(0x0D)
            case UInt8(ascii: "t"): brut.append(0x09)
            case UInt8(ascii: "u"):
                var u = try hex4()
                if (0xD800..<0xDC00).contains(u), i + 6 <= octets.count, octets[i] == 0x5C, octets[i + 1] == UInt8(ascii: "u") {
                    let sauve = i
                    i += 2
                    let bas = try hex4()
                    if (0xDC00..<0xE000).contains(bas) {
                        u = 0x10000 + ((u - 0xD800) << 10) + (bas - 0xDC00)
                    } else {
                        i = sauve
                    }
                }
                let sc = Unicode.Scalar(u) ?? "\u{FFFD}"     // demi-paire isolée : caractère de remplacement
                brut.append(contentsOf: Array(String(sc).utf8))
            default:
                throw ValeurJSON.ErreurJSON.invalide(i - 1)
            }
        }
        guard let s = String(bytes: brut, encoding: .utf8) else {
            throw ValeurJSON.ErreurJSON.invalide(i)
        }
        return s
    }
}
