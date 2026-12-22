import Foundation

/// L'oreille d'Orso, entièrement sur le Mac : détection de parole (Silero), empreinte vocale (CAM++),
/// transcription (Parakeet TDT v3), puis décision « est-ce pour Orso ? » (Attention).
///
/// Changements par rapport au moteur Python (défauts relevés dans le journal du 21/12) :
/// - conversation ouverte : toute phrase passe, sans redire le nom (voir Attention) ;
/// - l'empreinte de ta voix s'apprend toute seule à partir des phrases qui commencent par « Orso »
///   (4 phrases cohérentes), sans te faire répéter de phrases ;
/// - une phrase peut durer 60 s (20 s avant) ; une phrase qui finit en suspens (« … et que tu ») attend
///   sa suite 2,5 s au lieu d'être envoyée coupée.
/// À utiliser depuis une seule file d'exécution.
public final class Oreille {
    public static let SEUIL: Float = 0.48          // ressemblance minimale avec ta voix (phrases d'au moins 1,2 s)
    public static let SEUIL_COURT: Float = 0.42    // phrases plus courtes
    public static let PHRASES_APPRISES = 4

    public enum Evenement: Equatable, Sendable {
        case ordre(texte: String, sur: Bool, nomme: Bool)
        case presence                  // « Orso ? » tout seul
        case stop
        case ignore(String)            // entendu mais pas pour Orso (jamais gardé)
        case autre                     // une autre voix que la tienne, jamais transcrite
        case enSuspens(String)         // phrase inachevée : on attend la suite
        /// Transcription provisoire pendant que tu parles (jamais une phrase finale) : sert à commencer tôt.
        /// `fiable` : le provisoire nomme « Orso » ou la voix est reconnue comme la tienne (empreinte).
        case partiel(String, fiable: Bool = false)
        case voixApprise
        case finSession
    }

    public let attention: Attention
    public var attendAccord = false
    /// Mesures pour le diagnostic : durée de transcription et rapport au temps réel.
    public private(set) var derniereMesure: (calcul: Double, audio: Double) = (0, 0)
    public private(set) var notes: [Float] = []

    let modeles: URL, fichierVoix: URL
    var vad: DetecteurParole!
    var asr: Transcripteur!
    var locuteur: EmpreinteVocale?
    public private(set) var profil: [Float]?
    var appris: [[Float]] = []
    var passe: [Float] = []        // son récent, pour reprendre le début des mots
    var base = 0                   // index absolu du premier échantillon de `passe`
    var reste: [Float] = []
    var enAttente: (texte: String, quand: TimeInterval, sur: Bool, nomme: Bool, longue: Bool)?
    var refusNommes = 0
    /// Une empreinte vocale périmée vient d'être oubliée (pour le journal des irritants).
    public var surRepliVoix: (() -> Void)?
    /// Ce que le micro entend est-il l'écho d'Orso (ce qu'il vient de dire) ? Branché sur `Pilote.echo`.
    /// Appelé sur la file de l'oreille : doit être sûr entre fils (EchoOrso l'est).
    public var estEcho: ((String) -> Bool)?
    // transcription en direct (pendant que tu parles)
    public static let PAS_PARTIEL = 0.7            // secondes de son entre deux transcriptions provisoires
    public static let PARTIEL_MAX = 15.0           // au-delà, le début est connu : plus de transcription provisoire
    public static let ATTENTE_SUITE = 4.0          // phrase en suspens : temps laissé pour la compléter
    public var partielsActifs = true
    var debutParole: Int?                          // index absolu du début de la phrase en cours
    var dernierPartiel = 0
    var pasPartiel = Oreille.PAS_PARTIEL
    var derniereParoleT: TimeInterval = 0
    public private(set) var dernierTextePartiel = ""
    var partielSur = false                         // la voix de la phrase en cours a déjà été reconnue

    public init(modeles: URL, dossier: URL, nom: String = "Orso") {
        self.modeles = modeles
        self.fichierVoix = dossier.appendingPathComponent("voix_mac.json")
        attention = Attention(nom: nom)
        if let d = try? Data(contentsOf: fichierVoix),
           let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
           let v = j["empreinte"] as? [Double] { profil = v.map(Float.init) }
    }

    public static func installes(_ d: URL) -> Bool {
        ["silero_vad.onnx", "3dspeaker_speech_campplus_sv_en_voxceleb_16k.onnx"].allSatisfy {
            FileManager.default.fileExists(atPath: d.appendingPathComponent($0).path)
        } && ModelesVoix.complet(d.appendingPathComponent(ModelesVoix.PARAKEET))
    }

    public func charger() throws {
        guard asr == nil else { return }
        vad = try DetecteurParole(modele: modeles.appendingPathComponent("silero_vad.onnx").path, silenceFin: 0.6, dureeMax: 60)
        let coeurs = ProcessInfo.processInfo.activeProcessorCount
        asr = try Transcripteur(dossier: modeles.appendingPathComponent("sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8").path,
                                fils: max(1, min(4, coeurs)))
    }

    func empreinte(_ x: [Float]) -> [Float] {
        if locuteur == nil {
            locuteur = try? EmpreinteVocale(modele: modeles.appendingPathComponent("3dspeaker_speech_campplus_sv_en_voxceleb_16k.onnx").path)
        }
        return locuteur?.calculer(x) ?? []
    }

    public func transcrire(_ x: [Float]) -> String {
        let t0 = Date()
        let t = asr.transcrire(x)
        derniereMesure = (Date().timeIntervalSince(t0), Double(x.count) / 16000)
        return t
    }

    /// Reçoit du son 16 kHz mono (valeurs -1…1). Renvoie les événements de ce morceau.
    public func entendre(_ son: [Float]) throws -> [Evenement] {
        try charger()
        reste += son
        passe += son
        var n = 0
        while reste.count - n >= 512 {
            vad.accepter(Array(reste[n..<(n + 512)]))
            n += 512
        }
        reste.removeFirst(n)
        var evts: [Evenement] = []
        let fin = base + passe.count
        let parle = vad.parleEnCe
        if parle { derniereParoleT = attention.horloge() }
        let segs = vad.segments()
        if !segs.isEmpty {
            // la phrase en cours est finie (ou coupée à 60 s : la suite repart d'ici)
            debutParole = parle ? fin - 3200 : nil
            dernierPartiel = fin
            dernierTextePartiel = ""
            partielSur = false
        }
        for seg in segs {
            // le détecteur réagit avec retard : on reprend 0,35 s avant et 0,2 s après
            let debut = seg.debut - base
            let a = max(0, debut - 5600), b = min(passe.count, debut + seg.echantillons.count + 3200)
            let x = a < b ? Array(passe[a..<b]) : seg.echantillons
            evts += phrase(x, duree: Double(seg.echantillons.count) / 16000)
        }
        if segs.isEmpty, parle { evts += partiel(fin) }
        if !parle && segs.isEmpty && debutParole != nil && attention.horloge() - derniereParoleT > 1.5 { debutParole = nil; partielSur = false }
        if let p = enAttente, attention.horloge() - max(p.quand, derniereParoleT) > (p.longue ? 2.0 : Oreille.ATTENTE_SUITE), !vad.parleEnCe {
            enAttente = nil              // personne n'a complété la phrase : on la traite telle quelle
            evts.append(.ordre(texte: p.texte, sur: p.sur, nomme: p.nomme))
        }
        let trop = passe.count - 75 * 16000
        if trop > 0 { passe.removeFirst(trop); base += trop }
        return evts
    }

    /// Pendant que tu parles : retranscrit le début de la phrase toutes les ~0,7 s (plus si le Mac est lent).
    /// Rien n'est rendu si la phrase ne s'adresse visiblement pas à Orso. Jamais une phrase finale.
    func partiel(_ fin: Int) -> [Evenement] {
        if debutParole == nil {
            debutParole = max(base, fin - 13600)        // le détecteur réagit avec ~0,5 s de retard, plus 0,35 s de marge
            dernierPartiel = fin
            return []
        }
        guard partielsActifs, !attendAccord, let d = debutParole,
              Double(fin - d) / 16000 <= Oreille.PARTIEL_MAX,
              Double(fin - dernierPartiel) / 16000 >= pasPartiel else { return [] }
        dernierPartiel = fin
        let a = max(0, d - base)
        guard a < passe.count else { return [] }
        let texte = transcrire(Array(passe[a...]))
        // le Mac est lent : on espace les transcriptions provisoires plutôt que de prendre du retard
        pasPartiel = max(Oreille.PAS_PARTIEL, 1.5 * derniereMesure.calcul)
        guard !texte.isEmpty, lisible(texte), texte != dernierTextePartiel else { return [] }
        dernierTextePartiel = texte
        if estEcho?(texte) == true { return [] }       // Orso s'entend parler : rien à commencer
        var t = texte
        var nomme = enAttente?.nomme ?? false
        if let (k, _) = attention.couper(texte) {
            nomme = true
            t = texte.split(separator: " ").dropFirst(k).joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ,.:!?"))
        } else if !(attention.enSession || ORDI.debut(simple(texte))) {
            return []
        }
        // sans le nom, une action n'est commencée en avance que si c'est ta voix (une vidéo ne lance rien)
        if !nomme, !partielSur, let p = profil {
            let x = Array(passe[a...])
            let e = empreinte(x)
            if !e.isEmpty {
                partielSur = ressemblance(e, p) >= (Double(x.count) / 16000 >= 1.2 ? Oreille.SEUIL : Oreille.SEUIL_COURT)
            }
        }
        if let p = enAttente { t = p.texte + " " + t }
        return t.isEmpty ? [] : [.partiel(t, fiable: nomme || partielSur)]
    }

    func phrase(_ x: [Float], duree: Double) -> [Evenement] {
        var note: Float?
        if let p = profil {
            let e = empreinte(x)
            if !e.isEmpty {
                note = ressemblance(e, p)
                notes = Array((notes + [note!]).suffix(8))
            }
        }
        let texte = transcrire(x)
        // l'écho d'Orso : jeté ici, AVANT tout recollage avec une phrase en suspens (qui reste en attente)
        if !texte.isEmpty, estEcho?(texte) == true { return [.ignore("(écho) " + texte)] }
        if let n = note, duree >= 1.2, n < Oreille.SEUIL {
            // voix qui ne ressemble pas à l'empreinte : on ne la jette plus en silence. Si elle appelle Orso par son
            // nom, c'est toi (l'empreinte est périmée : micro ou pièce différents) → acceptée, et l'empreinte est
            // réapprise après 2 refus de suite. Sinon : une autre voix (télé…), ignorée mais notée.
            if estArret(texte) { return [.stop] }
            if attention.couper(texte) != nil {
                refusNommes += 1
                if refusNommes >= 2 { oublierVoix(); surRepliVoix?() }
            } else {
                return texte.isEmpty ? [] : [.ignore("(autre voix) " + texte)]
            }
        } else if note != nil {
            refusNommes = 0
        }
        guard !texte.isEmpty else { return [] }
        if ARRETS.contains(simple(texte)) || estArret(texte) { return [.stop] }
        guard lisible(texte) else { return [] }
        let sureDeVoix = note.map { $0 >= (duree >= 1.2 ? Oreille.SEUIL : Oreille.SEUIL_COURT) } ?? false
        let avis = attention.analyser(texte, voixSure: sureDeVoix, voixConnue: profil != nil)
        if avis.finSession { enAttente = nil; return [.finSession] }
        guard avis.pourMoi else { return [.ignore(texte)] }
        var evts: [Evenement] = []
        if profil == nil && avis.nomme && duree >= 1.5 { evts += apprendre(x) }
        if avis.phrase.isEmpty { return evts + [.presence] }
        if estArret(avis.phrase) { enAttente = nil; return evts + [.stop] }
        let sur = note.map { $0 >= (duree >= 1.2 ? Oreille.SEUIL : Oreille.SEUIL_COURT) } ?? false
        // une pause au milieu d'une phrase la coupait : on recolle avec le morceau précédent resté en suspens
        var texteFinal = avis.phrase, nomme = avis.nomme
        if let p = enAttente, p.longue || attention.horloge() - max(p.quand, derniereParoleT) < Oreille.ATTENTE_SUITE + 2 {
            texteFinal = p.texte + " " + avis.phrase
            nomme = nomme || p.nomme
        }
        enAttente = nil
        if duree >= 59 {             // coupée par la limite de 60 s : tu parles encore, la suite sera recollée
            enAttente = (texteFinal, attention.horloge(), sur, nomme, true)
            return evts
        }
        if phraseInachevee(texteFinal) && !attendAccord {
            enAttente = (texteFinal, attention.horloge(), sur, nomme, false)
            return evts + [.enSuspens(texteFinal)]
        }
        return evts + [.ordre(texte: texteFinal, sur: sur, nomme: nomme)]
    }

    /// Apprentissage discret de ta voix : phrases qui commencent par « Orso », assez longues et cohérentes entre elles.
    func apprendre(_ x: [Float]) -> [Evenement] {
        let e = empreinte(x)
        guard !e.isEmpty else { return [] }
        if let premier = appris.first, ressemblance(premier, e) < Oreille.SEUIL {
            appris = [e]            // voix différente ou trop de bruit : on repart de cette phrase
            return []
        }
        appris.append(e)
        guard appris.count >= Oreille.PHRASES_APPRISES else { return [] }
        let somme = appris.dropFirst().reduce(appris[0]) { zip($0, $1).map(+) }
        let v = normaliser(somme)
        profil = v
        appris = []
        if let d = try? JSONSerialization.data(withJSONObject: ["empreinte": v.map(Double.init)]) {
            try? d.write(to: fichierVoix, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fichierVoix.path)
        }
        return [.voixApprise]
    }

    public func oublierVoix() {
        profil = nil
        appris = []
        try? FileManager.default.removeItem(at: fichierVoix)
    }

    /// Un « oui » parlé ne vaut accord que si la voix est sûre — ou si personne n'a encore de profil
    /// et que c'est le micro du Mac (la personne devant le Mac). Décidé par le moteur.
    public var voixConnue: Bool { profil != nil }
}
