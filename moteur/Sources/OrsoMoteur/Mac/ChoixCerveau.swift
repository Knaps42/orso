import Foundation

// Sous-menu « Cerveau » de la barre des menus : la liste des IA et celle qu'Orso utilise.
// Le menu (mac/main.swift) ne parle qu'au protocole `ChoixDeCerveau` ; l'implémentation actuelle passe
// par l'ordre de préférence du routeur (Cerveaux/RouteurCerveaux) et le garde dans ~/.pilote-mac/cerveaux.json
// (clé « ordre », les autres réglages ne sont pas touchés). Le choix reste soumis à la confidentialité :
// un cerveau refusé par le mode en cours apparaît, mais grisé.

/// Une IA proposée dans le menu.
public struct CerveauPropose: Sendable, Equatable {
    public var identifiant: String
    public var nom: String
    /// « reste sur le Mac » ou « envoyé à … » (vrai destinataire des données).
    public var destinataire: String
    public var disponible: Bool
    public var actuel: Bool
    public init(identifiant: String, nom: String, destinataire: String, disponible: Bool, actuel: Bool) {
        self.identifiant = identifiant; self.nom = nom; self.destinataire = destinataire; self.disponible = disponible; self.actuel = actuel
    }
    /// Titre de la ligne du menu.
    public var titre: String { nom + (disponible ? "" : " (indisponible)") }
}

public protocol ChoixDeCerveau: AnyObject, Sendable {
    func cerveaux() async -> [CerveauPropose]
    /// Mettre ce cerveau en premier. Rend son nom, ou nil s'il est inconnu.
    func choisir(_ identifiant: String) async -> String?
}

/// Le cerveau qu'Orso prendra : le premier disponible dans l'ordre préféré, sinon le premier disponible
/// dans l'ordre du routeur (même règle que `RouteurCerveaux.classement` pour une tâche ordinaire).
public func cerveauActuel(ordre: [String], etats: [EtatCerveau]) -> String? {
    let dispo = etats.filter(\.disponible)
    for id in ordre where dispo.contains(where: { $0.identifiant == id }) { return id }
    return dispo.first?.identifiant
}

/// L'ordre après avoir choisi `id` : lui d'abord, puis les autres dans leur ordre.
public func ordreApresChoix(_ id: String, ordre: [String]) -> [String] { [id] + ordre.filter { $0 != id } }

/// Écrit la clé « ordre » de cerveaux.json sans toucher au reste (fichier privé, 0600).
public func enregistrerOrdre(_ ordre: [String], dossier: URL) throws {
    let f = dossier.appendingPathComponent("cerveaux.json")
    var d: [String: Any] = [:]
    if let brut = try? Data(contentsOf: f), let o = (try? JSONSerialization.jsonObject(with: brut)) as? [String: Any] { d = o }
    d["ordre"] = ordre
    let data = try JSONSerialization.data(withJSONObject: d, options: [.prettyPrinted, .sortedKeys])
    try FileManager.default.createDirectory(at: dossier, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try data.write(to: f, options: .atomic)
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: f.path)
}

/// Choix par l'ordre de préférence du routeur.
public final class ChoixParRouteur: ChoixDeCerveau, @unchecked Sendable {
    let routeur: RouteurCerveaux
    let dossier: URL
    public init(routeur: RouteurCerveaux, dossier: URL) { self.routeur = routeur; self.dossier = dossier }

    public func cerveaux() async -> [CerveauPropose] {
        let etats = await routeur.etat()
        let actuel = cerveauActuel(ordre: await routeur.ordre, etats: etats)
        return etats.map { CerveauPropose(identifiant: $0.identifiant, nom: $0.nom, destinataire: $0.destinataire,
                                          disponible: $0.disponible, actuel: $0.identifiant == actuel) }
    }

    public func choisir(_ identifiant: String) async -> String? {
        let etats = await routeur.etat()
        guard let e = etats.first(where: { $0.identifiant == identifiant }) else { return nil }
        let o = ordreApresChoix(identifiant, ordre: await routeur.ordre)
        await routeur.changerOrdre(o)
        try? enregistrerOrdre(o, dossier: dossier)
        return e.nom
    }
}
