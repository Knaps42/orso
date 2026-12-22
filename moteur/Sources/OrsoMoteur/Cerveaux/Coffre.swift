import Foundation
#if os(macOS)
import Security
#endif

/// Où sont gardées les clés d'API. Jamais dans un fichier de réglages, un argument, une URL ou un journal.
public protocol Coffre: Sendable {
    func lire(_ compte: String) -> String?
    func ecrire(_ valeur: String, pour compte: String) throws
    func effacer(_ compte: String) throws
}

/// Coffre en mémoire : tests (Linux) seulement.
public final class CoffreMemoire: Coffre, @unchecked Sendable {
    private var valeurs: [String: String]
    private let verrou = NSLock()
    public init(_ valeurs: [String: String] = [:]) { self.valeurs = valeurs }
    public func lire(_ compte: String) -> String? { verrou.lock(); defer { verrou.unlock() }; return valeurs[compte] }
    public func ecrire(_ valeur: String, pour compte: String) throws { verrou.lock(); valeurs[compte] = valeur; verrou.unlock() }
    public func effacer(_ compte: String) throws { verrou.lock(); valeurs[compte] = nil; verrou.unlock() }
}

#if os(macOS)
/// Trousseau macOS (Security.framework), élément « mot de passe générique » propre à Orso, accessible
/// seulement quand le Mac est déverrouillé et jamais synchronisé vers iCloud.
public struct CoffreTrousseau: Coffre {
    public let service: String
    public init(service: String = "fr.orso.cles-api") { self.service = service }

    private func requete(_ compte: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: compte,
         kSecAttrSynchronizable as String: kCFBooleanFalse as Any]
    }

    public func lire(_ compte: String) -> String? {
        var q = requete(compte)
        q[kSecReturnData as String] = kCFBooleanTrue
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var r: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &r) == errSecSuccess, let d = r as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    public func ecrire(_ valeur: String, pour compte: String) throws {
        let d = Data(valeur.utf8)
        let maj = SecItemUpdate(requete(compte) as CFDictionary, [kSecValueData as String: d] as CFDictionary)
        if maj == errSecSuccess { return }
        guard maj == errSecItemNotFound else { throw ErreurCerveau(.configuration, "Trousseau : écriture impossible (code \(maj)).") }
        var q = requete(compte)
        q[kSecValueData as String] = d
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let s = SecItemAdd(q as CFDictionary, nil)
        guard s == errSecSuccess else { throw ErreurCerveau(.configuration, "Trousseau : ajout impossible (code \(s)).") }
    }

    public func effacer(_ compte: String) throws {
        let s = SecItemDelete(requete(compte) as CFDictionary)
        guard s == errSecSuccess || s == errSecItemNotFound else { throw ErreurCerveau(.configuration, "Trousseau : suppression impossible (code \(s)).") }
    }
}
#endif
