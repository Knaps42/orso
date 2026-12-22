import Foundation

/// Ce qu'Orso a dit à voix haute ces 30 dernières secondes, quelle que soit la voix (Piper ou voix du Mac).
/// Ce que le micro en renvoie est son écho : jamais une nouvelle demande, jamais un refus d'accord, jamais
/// recollé à une phrase en suspens. Partagé entre le Pilote (acteur) et l'oreille (sa file) : verrouillé.
///
/// Règle : au moins 2 mots entendus, dont 70 % au moins ont été dits par Orso, et
/// - 4 mots ou plus (un morceau de réponse), ou
/// - une suite de mots d'une même phrase d'Orso qui en couvre au moins 60 % (« c'est ouvert »,
///   « supprimer le dossier » après « Je peux supprimer le dossier ? »).
/// Une réponse courte qui reprend quelques mots d'Orso (« ouvre Safari » après « j'ouvre Safari ou Chrome ? »)
/// reste donc une demande.
public final class EchoOrso: @unchecked Sendable {
    public static let DUREE: TimeInterval = 30
    private let v = NSLock()
    private var dites: [(mots: [String], quand: Date)] = []
    let horloge: @Sendable () -> Date

    public init(horloge: @escaping @Sendable () -> Date = { Date() }) { self.horloge = horloge }

    static func mots(_ t: String) -> [String] {
        simple(t).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count > 1 }
    }

    /// Orso va dire ce texte à voix haute.
    public func noter(_ texte: String) {
        let m = EchoOrso.mots(texte)
        guard !m.isEmpty else { return }
        let t = horloge()
        v.withLock {
            dites.append((m, t))
            dites.removeAll { t.timeIntervalSince($0.quand) > EchoOrso.DUREE }
        }
    }

    public func vider() { v.withLock { dites.removeAll() } }

    public func estEcho(_ entendu: String) -> Bool {
        let m = EchoOrso.mots(entendu)
        guard m.count >= 2 else { return false }
        let t = horloge()
        let recents = v.withLock { dites.filter { t.timeIntervalSince($0.quand) <= EchoOrso.DUREE } }
        guard !recents.isEmpty else { return false }
        let connus = recents.reduce(into: Set<String>()) { $0.formUnion($1.mots) }
        let communs = m.filter { connus.contains($0) }.count
        guard Double(communs) / Double(m.count) >= 0.7 else { return false }
        if m.count >= 4 { return true }
        // court : une suite de mots d'une même phrase d'Orso, qui en couvre une bonne part
        return recents.contains { d in
            guard d.mots.count >= m.count, Double(m.count) / Double(d.mots.count) >= 0.6 else { return false }
            return (0...(d.mots.count - m.count)).contains { i in Array(d.mots[i..<(i + m.count)]) == m }
        }
    }
}
