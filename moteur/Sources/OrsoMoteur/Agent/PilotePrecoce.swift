import Foundation

// Commencer avant la fin de la phrase (comme Skydive) : l'oreille transcrit la phrase pendant que tu parles
// (`Oreille.Evenement.partiel`). Dès qu'un début de phrase désigne SANS AMBIGUÏTÉ une action sûre et
// réversible — ouvrir une appli ou un site, préparer le terminal — elle est lancée tout de suite ; le cerveau
// est réveillé en même temps. La phrase finale complète ensuite la même demande (« [Déjà fait] … »).
// Jamais d'action sensible sur une phrase partielle ; une transcription provisoire n'est jamais traitée comme finale.
// Une action n'est lancée en avance que sur un provisoire « fiable » : il contient le nom « Orso », ou la voix
// est reconnue comme la tienne (empreinte). Une voix de fond (télé, vidéo) pendant la conversation ne lance rien.
// Un provisoire ne compte pas comme « tu parles » (paroleLe) : seule une phrase finale retient les actions.

/// Mots qui terminent sûrement le nom de l'appli ou du site (ce qui suit est la suite de la demande).
let LIAISONS: Set<String> = ["et", "puis", "ensuite", "pour", "sur", "dans", "avec", "afin", "qu'on", "que", "parce"]

extension Pilote {

    /// Un début de phrase sans ambiguïté : (ordre sûr, clause, reste de la phrase). Seulement ouvrir une appli
    /// installée ou un site (pas une recherche : la requête n'est pas finie). Le nom doit être suivi d'un mot de
    /// liaison ou d'une virgule : un nom en fin de phrase partielle peut être coupé (« ouvre Saf »).
    static func intentionPrecoce(_ texte: String, _ ctx: ContexteLocal) -> (ordre: Ordre, clause: String, reste: String)? {
        let mots = nettoyer(texte).split(separator: " ").map(String.init)
        guard mots.count >= 3 else { return nil }      // au moins « ouvre X et »
        for i in 1..<mots.count {
            let mot = simplifier(mots[i])
            var fin: Int?
            if LIAISONS.contains(mot) { fin = i }                         // « ouvre Safari et … »
            else if mots[i].hasSuffix(",") { fin = i + 1 }                 // « ouvre Safari, … »
            guard let f = fin, f >= 2 else { continue }
            let clause = mots[0..<f].joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
            guard let o = comprendre(clause, ctx) else { continue }
            switch o {
            case .appli: break
            case .url(let u) where !u.contains("/search?q="): break
            default: return nil                                              // tout autre ordre attend la fin de la phrase
            }
            let reste = mots[f...].joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
            return (o, clause, reste)
        }
        return nil
    }

    /// Transcription provisoire pendant que tu parles. `fiable` : nommé « Orso » ou ta voix reconnue.
    func partiel(_ texte: String, fiable: Bool) async {
        guard !testEnCours, !actif, accord == nil, enFile == 0 else { return }
        // réveiller le cerveau (choix, état de connexion) pendant que tu finis ta phrase ; rien n'est envoyé
        if horloge().timeIntervalSince(prechauffeLe) > 60 {
            prechauffeLe = horloge()
            Task { [weak self] in
                guard let self else { return }
                if let c = await self.cerveauDisponible(texte), await self.iaPermise(c), let p = c as? CerveauPrechauffable {
                    await p.prechauffer()
                }
            }
        }
        let phrase = numeroPhrase
        guard fiable, precoce == nil, let (o, clause, _) = Pilote.intentionPrecoce(texte, await contexteLocal()) else { return }
        // la phrase finale (ou un « stop ») est arrivée pendant l'attente : ce provisoire est périmé
        guard phrase == numeroPhrase, precoce == nil, !actif, accord == nil, enFile == 0 else { return }
        await lancerPrecoce(o, clause)
    }

    /// Phrase finale mais inachevée (« Est-ce que tu peux aller sur Netflix et me trouver euh ») : la partie
    /// claire et sûre (ouvrir l'appli ou le site) est faite tout de suite, pendant qu'Orso attend la suite ;
    /// la phrase complète (recollée par l'oreille) la retrouve ensuite comme « déjà fait ». Ici la phrase est
    /// passée par l'attention (adressée à Orso) et n'est plus provisoire : son dernier mot n'est pas coupé.
    func phraseEnSuspens(_ texte: String) async {
        guard !testEnCours, !actif, accord == nil, enFile == 0, precoce == nil else { return }
        let ctx = await contexteLocal()
        var trouve = Pilote.intentionPrecoce(texte, ctx).map { ($0.ordre, $0.clause) }
        if trouve == nil {
            let net = nettoyer(Motif(#"(?i)(?:[ ,]+(?:euh+|heu+|hum+|bah|ben|du coup|enfin|et|puis|pour|avec|sur|dans|de|des|le|la|les|un|une))+[ ,.]*$"#)
                .remplacer(texte, par: ""))
            switch comprendre(net, ctx) {
            case .appli(let a)?: trouve = (.appli(a), net)
            case .url(let u)? where !u.contains("/search?q="): trouve = (.url(u), net)
            default: break
            }
        }
        guard let (o, clause) = trouve, precoce == nil, !actif else { return }
        await lancerPrecoce(o, clause)
    }

    /// Ouvre tout de suite l'appli ou le site d'un début de phrase ; la phrase finale le retrouve (`consommerPrecoce`).
    func lancerPrecoce(_ o: Ordre, _ clause: String) async {
        let cible: String
        switch o {
        case .appli(let a): cible = a
        case .url(let u): cible = u
        default: return
        }
        precoce = (o, clause, horloge())
        repartir()
        dire(.action, "ouvrir « \(clause.split(separator: " ").dropFirst().joined(separator: " ")) »")
        do { _ = try await mains.ouvrir(cible) } catch {
            irritants.noter("outil_echec", "ouverture anticipée : \(error)")
            precoce = nil
        }
    }

    /// La phrase finale arrive : ce qui a déjà été lancé en fait-il partie ? (ordre, clause, reste à faire)
    /// `lance` : ce qui avait été lancé (déjà retiré de `precoce` par l'appelant).
    func consommerPrecoce(_ lance: (ordre: Ordre, clause: String, quand: Date)?, _ texte: String,
                          _ ctx: ContexteLocal) -> (ordre: Ordre, clause: String, reste: String)? {
        guard let p = lance else { return nil }
        guard horloge().timeIntervalSince(p.quand) < 90 else { return nil }
        if let f = Pilote.intentionPrecoce(texte, ctx), f.ordre == p.ordre { return (p.ordre, f.clause, f.reste) }
        if comprendre(texte, ctx) == p.ordre { return (p.ordre, p.clause, "") }             // la phrase s'arrêtait là
        if let premier = decouper(texte, ctx).first, premier == p.ordre { return (p.ordre, p.clause, texte) }
        irritants.noter("precoce_divergente", "lancé « \(p.clause) », phrase finale « \(texte) »")
        return nil
    }

    /// Corrections et répétitions : des irritants pour l'audit.
    func noterCorrection(_ texte: String, _ s: String) {
        let maintenant = horloge()
        if CORRECTION.trouve(s), accord == nil { irritants.noter("correction", texte) }
        demandesRecentes.removeAll { maintenant.timeIntervalSince($0.quand) > 120 }
        if s.split(separator: " ").count >= 3, demandesRecentes.contains(where: { $0.texte == s }) {
            irritants.noter("repetition", "même demande répétée en moins de 2 min : " + texte)
        }
        demandesRecentes.append((s, maintenant))
    }

    public func reglerVersion(_ v: String) { irritants.reglerVersion(v) }
}

/// Un cerveau qui peut démarrer (processus, session) avant de recevoir la demande. Facultatif.
public protocol CerveauPrechauffable: AnyObject {
    func prechauffer() async
}
