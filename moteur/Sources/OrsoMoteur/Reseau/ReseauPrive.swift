import Foundation
#if canImport(CReseau)
import CReseau

/// Réseau privé Tailscale intégré à l'app (bibliothèque Go liée statiquement) : plus de programme
/// « orso-reseau » séparé. Sert Orso en HTTPS (.ts.net) aux seuls appareils du compte de l'utilisateur
/// et écrit son état (lien de connexion, adresse, souci) dans `etat`.
public enum ReseauPrive {
    /// Lance le réseau en arrière-plan ; faux s'il tournait déjà dans ce processus.
    @discardableResult
    public static func demarrer(dossier: URL, etat: URL, port: Int, nom: String = "orso") -> Bool {
        let d = strdup(dossier.path), e = strdup(etat.path), n = strdup(nom)
        defer { free(d); free(e); free(n) }      // Go recopie les chaînes avant de rendre la main
        return OrsoReseauDemarrer(d, e, Int32(port), n) == 0
    }

    public static func arreter() { OrsoReseauArreter() }
}
#endif
