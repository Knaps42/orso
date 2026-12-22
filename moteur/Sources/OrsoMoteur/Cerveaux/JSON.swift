import Foundation

/// Valeur JSON indépendante de Foundation (Sendable, comparable), pour construire et lire les
/// requêtes des fournisseurs sans dictionnaires `[String: Any]`.
public indirect enum JSON: Sendable, Equatable {
    case null
    case bool(Bool)
    case nombre(Double)
    case texte(String)
    case tableau([JSON])
    case objet([String: JSON])

    // MARK: lecture
    public subscript(_ cle: String) -> JSON? {
        if case .objet(let o) = self { return o[cle] }
        return nil
    }
    public subscript(_ i: Int) -> JSON? {
        if case .tableau(let t) = self, t.indices.contains(i) { return t[i] }
        return nil
    }
    public var chaine: String? { if case .texte(let s) = self { return s }; return nil }
    public var double: Double? { if case .nombre(let n) = self { return n }; return nil }
    public var entier: Int? { double.map { Int($0) } }
    public var booleen: Bool? { if case .bool(let b) = self { return b }; return nil }
    public var liste: [JSON]? { if case .tableau(let t) = self { return t }; return nil }
    public var dictionnaire: [String: JSON]? { if case .objet(let o) = self { return o }; return nil }

    // MARK: analyse
    public static func lire(_ donnees: Data) throws -> JSON {
        try JSONDecoder().decode(JSON.self, from: donnees)
    }
    public static func lire(_ texte: String) throws -> JSON {
        try lire(Data(texte.utf8))
    }

    // MARK: écriture (clés triées : sortie stable pour les tests)
    public var texteJSON: String {
        var s = ""
        ecrire(&s)
        return s
    }
    public var donnees: Data { Data(texteJSON.utf8) }

    private func ecrire(_ s: inout String) {
        switch self {
        case .null: s += "null"
        case .bool(let b): s += b ? "true" : "false"
        case .nombre(let n):
            if n.isFinite, n == n.rounded(), abs(n) < 1e15 { s += String(Int64(n)) }
            else if n.isFinite { s += String(n) }
            else { s += "null" }
        case .texte(let t): JSON.echapper(t, dans: &s)
        case .tableau(let t):
            s += "["
            for (i, v) in t.enumerated() { if i > 0 { s += "," }; v.ecrire(&s) }
            s += "]"
        case .objet(let o):
            s += "{"
            for (i, k) in o.keys.sorted().enumerated() {
                if i > 0 { s += "," }
                JSON.echapper(k, dans: &s); s += ":"; o[k]!.ecrire(&s)
            }
            s += "}"
        }
    }

    private static func echapper(_ t: String, dans s: inout String) {
        s += "\""
        for u in t.unicodeScalars {
            switch u {
            case "\"": s += "\\\""
            case "\\": s += "\\\\"
            case "\n": s += "\\n"
            case "\r": s += "\\r"
            case "\t": s += "\\t"
            case _ where u.value < 0x20:
                s += String(format: "\\u%04x", u.value)
            default: s.unicodeScalars.append(u)
            }
        }
        s += "\""
    }
}

extension JSON: Codable {
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null; return }
        if let b = try? c.decode(Bool.self) { self = .bool(b); return }
        if let n = try? c.decode(Double.self) { self = .nombre(n); return }
        if let t = try? c.decode(String.self) { self = .texte(t); return }
        if let t = try? c.decode([JSON].self) { self = .tableau(t); return }
        if let o = try? c.decode([String: JSON].self) { self = .objet(o); return }
        throw DecodingError.dataCorruptedError(in: c, debugDescription: "JSON illisible")
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .nombre(let n): try c.encode(n)
        case .texte(let t): try c.encode(t)
        case .tableau(let t): try c.encode(t)
        case .objet(let o): try c.encode(o)
        }
    }
}

extension JSON: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral,
                ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByNilLiteral {
    public init(stringLiteral v: String) { self = .texte(v) }
    public init(integerLiteral v: Int) { self = .nombre(Double(v)) }
    public init(floatLiteral v: Double) { self = .nombre(v) }
    public init(booleanLiteral v: Bool) { self = .bool(v) }
    public init(arrayLiteral v: JSON...) { self = .tableau(v) }
    public init(dictionaryLiteral v: (String, JSON)...) { self = .objet(Dictionary(v, uniquingKeysWith: { $1 })) }
    public init(nilLiteral: ()) { self = .null }
}
