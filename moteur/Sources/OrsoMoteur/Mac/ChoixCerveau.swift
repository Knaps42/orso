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
    /// État vu par le catalogue (nil : cerveau hors catalogue, ancien affichage).
    public var etat: String?
    /// La choisir lance quelque chose (installation, connexion, site) même si elle n'est pas disponible.
    public var actionnable: Bool
    public init(identifiant: String, nom: String, destinataire: String, disponible: Bool, actuel: Bool,
                etat: String? = nil, actionnable: Bool = false) {
        self.identifiant = identifiant; self.nom = nom; self.destinataire = destinataire; self.disponible = disponible; self.actuel = actuel
        self.etat = etat; self.actionnable = actionnable
    }
    /// Titre de la ligne du menu.
    public var titre: String {
        if let e = etat { return e == EtatIA.prete.libelle ? nom : nom + " — " + e }
        return nom + (disponible ? "" : " (indisponible)")
    }
    /// La ligne est cliquable.
    public var cliquable: Bool { disponible || actionnable }
}

public protocol ChoixDeCerveau: AnyObject, Sendable {
    func cerveaux() async -> [CerveauPropose]
    /// Choisir ce cerveau (l'installer ou le connecter s'il le faut). Rend la phrase à montrer, ou nil s'il est inconnu.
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

/// Choix par le routeur (même mécanisme que la commande vocale « utilise ChatGPT ») : le menu et la voix sont d'accord.
/// Avec un `GestionnaireIA`, toutes les IA du catalogue apparaissent, même absentes, avec leur état ; en
/// choisir une absente l'installe puis ouvre sa connexion officielle.
public final class ChoixParRouteur: ChoixDeCerveau, @unchecked Sendable {
    let routeur: RouteurCerveaux
    let dossier: URL
    let gestionnaire: GestionnaireIA?
    public init(routeur: RouteurCerveaux, dossier: URL, gestionnaire: GestionnaireIA? = nil) {
        self.routeur = routeur; self.dossier = dossier; self.gestionnaire = gestionnaire
    }

    public func cerveaux() async -> [CerveauPropose] {
        let lignes = await routeur.liste()
        let etats = await routeur.etat()
        let auto = cerveauActuel(ordre: await routeur.ordre, etats: etats)
        let actuel = lignes.first(where: \.choisi)?.id ?? auto
        func propose(_ l: LigneCerveau, etat: String? = nil) -> CerveauPropose {
            CerveauPropose(identifiant: l.id, nom: l.nom, destinataire: l.destinataire, disponible: l.disponible, actuel: l.id == actuel,
                           etat: etat, actionnable: etat != nil)
        }
        guard let g = gestionnaire else { return lignes.map { propose($0) } }
        var r: [CerveauPropose] = []
        var vus = Set<String>()
        for ia in CatalogueIA.toutes {
            let e = g.etat(ia, lignes: lignes)
            let libelle = CatalogueIA.libelle(e, pour: ia)
            let miennes = lignes.filter { ia.correspond($0.id) }
            if miennes.isEmpty {
                r.append(CerveauPropose(identifiant: ia.identifiantMenu, nom: ia.nom, destinataire: ia.destinataire, disponible: false,
                                        actuel: false, etat: libelle, actionnable: e.actionnable))
            } else {
                for l in miennes {
                    vus.insert(l.id)
                    var p = propose(l, etat: l.disponible ? EtatIA.prete.libelle : libelle)
                    p.actionnable = e.actionnable
                    r.append(p)
                }
            }
        }
        return r + lignes.filter { !vus.contains($0.id) }.map { propose($0) }
    }

    public func choisir(_ identifiant: String) async -> String? {
        if let g = gestionnaire {
            if identifiant.hasPrefix("ia:"), let ia = CatalogueIA.par(cle: String(identifiant.dropFirst(3))) { return await g.choisir(ia) }
            let lignes = await routeur.liste()
            if let l = lignes.first(where: { $0.id == identifiant }), !l.disponible, !l.raison.hasPrefix("Confidentialité"),
               let ia = CatalogueIA.pour(cerveau: identifiant) {
                return await g.choisir(ia)          // installé mais pas connecté : connexion officielle
            }
        }
        guard await routeur.liste().contains(where: { $0.id == identifiant }) else { return nil }
        return await routeur.choisirCerveau(identifiant)
    }
}
