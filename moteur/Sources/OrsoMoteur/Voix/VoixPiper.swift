import Foundation

/// Ce qui parle pour Orso (voix Piper, ou voix du Mac en repli).
public protocol Parole: AnyObject, Sendable {
    /// Dit des phrases à la suite ; coupe ce qui était en cours.
    func direPhrases(_ phrases: [String])
    /// Se tait tout de suite (« stop », l'utilisateur reprend la parole).
    func taire()
    var parle: Bool { get }
}

/// Où va le son (haut-parleurs du Mac ; mémoire dans les essais).
public protocol SortieSon: AnyObject, Sendable {
    /// Met un morceau en file de lecture et rend la main aussitôt.
    func jouer(_ echantillons: [Float], frequence: Int)
    /// Coupe la lecture en cours et vide la file, immédiatement.
    func arreter()
    var joue: Bool { get }
}

/// La voix choisie par l'utilisateur : Piper fr_FR UPMC (Jessica), tout en local.
/// Phrase par phrase : la première est jouée dès qu'elle est prête, les suivantes sont calculées
/// pendant qu'elle joue. `taire` coupe le son et abandonne les calculs en attente.
public final class VoixPiper: Parole, @unchecked Sendable {
    public let phonemiseur: PhonemiseurEspeak
    public let synthese: SynthesePiper
    public let sortie: SortieSon
    public var vitesse: Float = 1.0
    private let file = DispatchQueue(label: "orso.voix.piper")
    private let v = NSLock()
    private var generation = 0
    private var calcule = 0
    private var ditRecemment: [(mots: Set<String>, quand: Date)] = []
    /// Durées mesurées (première phrase prête, en secondes), pour le diagnostic.
    public private(set) var dernierDelaiPremierSon: Double?

    public init(phonemiseur: PhonemiseurEspeak, synthese: SynthesePiper, sortie: SortieSon) {
        self.phonemiseur = phonemiseur
        self.synthese = synthese
        self.sortie = sortie
    }

    /// Voix de secours (celle du Mac) : dit toute phrase que Piper n'a pas pu phonémiser ou synthétiser,
    /// pour qu'Orso ne reste jamais muet.
    public var secours: Parole?

    /// La voix complète si le modèle et espeak-ng sont là et fonctionnent ; nil sinon (l'appelant garde la voix du Mac).
    /// `espeak` : dossier contenant le programme `espeak-ng` et `espeak-ng-data/`. Au chargement, « Bonjour »
    /// est phonémisé : un espeak-ng qui ne répond pas (archi, données manquantes) laisse la voix du Mac.
    /// `modeleAbime` : appelé si les fichiers du modèle sont là mais ne s'ouvrent pas (à retélécharger).
    public static func charger(modele: URL, espeak: URL, sortie: SortieSon, locuteur: Int32 = 0,
                               secours: Parole? = nil, modeleAbime: (() -> Void)? = nil) -> VoixPiper? {
        let symboles = PhonemiseurEspeak.symboles(tokens: modele.appendingPathComponent("tokens.txt"))
        guard !symboles.isEmpty, let s = try? SynthesePiper(dossier: modele, locuteur: locuteur) else {
            modeleAbime?()
            return nil
        }
        guard let ph = PhonemiseurEspeak(executable: espeak.appendingPathComponent("espeak-ng"), racineDonnees: espeak, symboles: symboles),
              let essai = try? ph.phrases("Bonjour"), essai.contains(where: { !$0.isEmpty }) else { return nil }
        let voix = VoixPiper(phonemiseur: ph, synthese: s, sortie: sortie)
        voix.secours = secours
        return voix
    }

    public var parle: Bool { v.withLock { calcule > 0 } || sortie.joue }

    public func direPhrases(_ phrases: [String]) {
        let liste = phrases.map { texteAPrononcer(String($0.prefix(600))) }.filter { lisible($0) }
        guard !liste.isEmpty else { return }
        let g: Int = v.withLock {
            generation += 1
            calcule += 1
            ditRecemment.append((Set(liste.flatMap { motsSimples($0) }), Date()))
            ditRecemment.removeAll { Date().timeIntervalSince($0.quand) > 60 }
            return generation
        }
        sortie.arreter()
        secours?.taire()
        let debut = Date()
        file.async { [self] in
            var premier = true
            defer { v.withLock { calcule -= 1 } }
            let annule = { [self] in v.withLock { generation != g } }
            for p in liste {
                guard !annule() else { return }
                // toute erreur (phonèmes ou synthèse) : la phrase est dite par la voix du Mac, jamais tue
                var echec = false
                let morceaux: [[Int32]]
                do { morceaux = try phonemiseur.phrases(p) } catch {
                    NSLog("Orso : phonèmes impossibles (\(error)) ; phrase dite par la voix du Mac")
                    morceaux = []
                    echec = true
                }
                if morceaux.allSatisfy({ $0.isEmpty }) { echec = true }
                if !echec {
                    for ph in morceaux where !ph.isEmpty {
                        let son = synthese.synthetiser(ph, vitesse: vitesse, annule: annule)
                        guard !annule() else { return }
                        guard !son.isEmpty else { echec = true; break }
                        if premier {
                            premier = false
                            dernierDelaiPremierSon = Date().timeIntervalSince(debut)
                        }
                        sortie.jouer(son + [Float](repeating: 0, count: synthese.frequence / 8), frequence: synthese.frequence)
                    }
                }
                if echec { direAvecSecours(p, annule: annule) }
            }
        }
    }

    /// Dit `p` avec la voix de secours, après ce qui est déjà en file, et attend qu'elle ait fini
    /// (les phrases suivantes ne passent pas par-dessus).
    private func direAvecSecours(_ p: String, annule: () -> Bool) {
        guard let s = secours else { return }
        while sortie.joue && !annule() { Thread.sleep(forTimeInterval: 0.02) }
        guard !annule() else { return }
        s.direPhrases([p])
        let depart = Date()
        // la voix du Mac démarre sur le fil principal : on lui laisse le temps de commencer
        while !s.parle && !annule() && Date().timeIntervalSince(depart) < 1 { Thread.sleep(forTimeInterval: 0.02) }
        while s.parle && !annule() { Thread.sleep(forTimeInterval: 0.02) }
    }

    public func dire(_ texte: String) { direPhrases([texte]) }

    public func taire() {
        v.withLock { generation += 1 }
        sortie.arreter()
        secours?.taire()
    }

    /// Ce que le micro du Mac vient d'entendre est-il Orso lui-même (son écho dans les haut-parleurs) ?
    public func estEcho(_ entendu: String) -> Bool {
        let m = motsSimples(entendu)
        guard m.count >= 2 else { return false }
        let recents = v.withLock { ditRecemment.filter { Date().timeIntervalSince($0.quand) < 30 } }
        guard parle || !recents.isEmpty else { return false }
        let connus = recents.reduce(into: Set<String>()) { $0.formUnion($1.mots) }
        let communs = m.filter { connus.contains($0) }.count
        return Double(communs) / Double(m.count) >= 0.7
    }

    func motsSimples(_ t: String) -> [String] {
        simple(t).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count > 1 }
    }
}
