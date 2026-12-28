import Foundation

/// L'oreille d'Orso, entièrement sur le Mac : détection de parole (Silero), empreinte vocale (CAM++),
/// transcription (Parakeet TDT v3), puis décision « est-ce pour Orso ? » (Attention).
///
/// Changements par rapport au moteur Python (défauts relevés dans le journal du 21/12) :
/// - conversation ouverte : toute phrase passe, sans redire le nom (voir Attention) ;
/// - l'empreinte de ta voix s'apprend toute seule (23/12 : elle ne l'était jamais, le nom étant mal transcrit) :
///   chaque phrase d'au moins 1,2 s, dite dans une conversation que TU as ouverte (nom ou raccourci ⌘⌘), qui a
///   donné une action ou une réponse, sans écho d'Orso ni télé dominante, compte. AVANT l'inscription, seules les
///   phrases qui commencent par le nom bien reconnu (« Orso, … ») ou la première phrase après ⌘⌘ comptent
///   (une vidéo qui parle pendant la conversation ne doit jamais devenir « ta voix ») ; 4 phrases cohérentes
///   suffisent, puis l'empreinte suit ta voix (moyenne glissante). Une phrase suivie de « c'est pas moi / pas à
///   toi » n'est jamais apprise. « Orso, apprends ma voix » : 3 phrases courtes, inscrit tout de suite (2 essais
///   au plus, 2 min en tout, « annule » pour arrêter) ;
/// - une phrase peut durer 60 s (20 s avant) ; une phrase qui finit en suspens (« … et que tu ») attend
///   sa suite 2,5 s au lieu d'être envoyée coupée.
/// À utiliser depuis une seule file d'exécution.
public final class Oreille {
    public static let SEUIL: Float = 0.48          // ressemblance minimale avec ta voix (phrases d'au moins 1,2 s)
    public static let SEUIL_COURT: Float = 0.42    // phrases plus courtes
    public static let PHRASES_APPRISES = 4
    /// Durée minimale d'une phrase pour apprendre ta voix (1,5 s avant : trop peu de phrases retenues).
    public static let DUREE_APPRENTISSAGE = 1.2
    /// Une phrase utile n'est apprise qu'après ce délai : « c'est pas moi » dit entre-temps l'annule.
    public static let DELAI_VALIDATION: TimeInterval = 20
    /// Poids d'une nouvelle phrase dans l'empreinte déjà apprise (moyenne glissante).
    public static let POIDS_MISE_A_JOUR: Float = 0.1
    /// « Apprends ma voix » : nombre de phrases demandées, durée minimale de chacune, temps laissé.
    public static let PHRASES_INSCRIPTION = 3
    public static let DUREE_INSCRIPTION = 0.8
    public static let ATTENTE_INSCRIPTION: TimeInterval = 120
    /// Essais d'inscription (une série de 3 phrases chacun) avant d'abandonner.
    public static let ESSAIS_INSCRIPTION = 2
    /// Fenêtre où l'on compte les phrases de tiers (télé, vidéo) : à partir de 2, l'audio tiers domine.
    public static let FENETRE_TIERS: TimeInterval = 30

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
        /// « Apprends ma voix » : encore `reste` phrases courtes à dire.
        case inscription(reste: Int)
        /// Les phrases de l'inscription ne se ressemblaient pas assez (bruit, autre voix) : on recommence.
        case inscriptionRatee
        /// L'inscription s'arrête : « annule » (echec faux) ou essais épuisés (echec vrai).
        case inscriptionArretee(echec: Bool)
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
    /// L'audio de la phrase en suspens (pour apprendre ta voix) : sans lui, une phrase « Orso, … » coupée par une pause
    /// perdait le nom à la reprise et n'était jamais apprise (voix jamais inscrite, 23/12).
    var transcrireTest: (([Float]) -> String)?     // tests : sans modèles
    var empreinteTest: (([Float]) -> [Float])?
    var attenteVoix: (x: [Float], fort: Bool, raccourci: Bool, duree: Double)?
    var refusNommes = 0
    // apprentissage de ta voix (`verrou` : le Pilote valide une phrase depuis un autre fil)
    struct Candidate { var texte: String; var empreinte: [Float]; var quand: TimeInterval }
    let verrou = NSLock()
    var candidates: [Candidate] = []          // phrases rendues au Pilote : ont-elles servi ?
    var aApprendre: [Candidate] = []          // ont servi : apprises après DELAI_VALIDATION sans « c'est pas moi »
    var inscription: (reste: Int, jusqua: TimeInterval, empreintes: [[Float]], essai: Int)?
    var tiersRecents: [TimeInterval] = []     // phrases de tiers entendues récemment (télé, vidéo, autre voix)
    var orsoParleT: TimeInterval = -.infinity
    /// Orso parle-t-il en ce moment ? (Branché sur la voix d'Orso.) Son écho ne sert jamais à apprendre ta voix.
    public var orsoParle: (() -> Bool)?
    /// De l'audio tiers (vidéo, musique) joue-t-il sur le Mac ? Facultatif : sinon, déduit des phrases ignorées.
    public var audioTiers: (() -> Bool)?
    /// Une empreinte vocale périmée vient d'être oubliée (pour le journal des irritants).
    public var surRepliVoix: (() -> Void)?
    /// Ce que le micro entend est-il l'écho d'Orso (ce qu'il vient de dire) ? Branché sur `Pilote.echo`.
    /// Appelé sur la file de l'oreille : doit être sûr entre fils (EchoOrso l'est).
    public var estEcho: ((String) -> Bool)?
    // transcription en direct (pendant que tu parles)
    public static let PAS_PARTIEL = 0.7            // secondes de son entre deux transcriptions provisoires
    public static let PARTIEL_MAX = 15.0           // au-delà, le début est connu : plus de transcription provisoire
    public static let ATTENTE_SUITE = 4.0          // phrase en suspens : temps laissé pour la compléter
    public static let ATTENTE_SUITE_FORTE = 9.0    // « Il faut que tu » : il cherche ses mots, on lui laisse le temps

    /// Temps laissé pour compléter une phrase en suspens.
    static func attenteSuite(_ texte: String, longue: Bool) -> Double {
        longue ? 2.0 : (finImpossible(texte) ? ATTENTE_SUITE_FORTE : ATTENTE_SUITE)
    }
    public var partielsActifs = true
    /// « Coupe-toi », « n'écoute plus » : plus rien n'est écouté ni transcrit jusqu'au raccourci ⌘⌘ (ou le menu).
    public var enVeille = false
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
           let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            if let v = j["empreinte"] as? [Double], !v.isEmpty { profil = v.map(Float.init) }
            // phrases déjà retenues avant un redémarrage : l'apprentissage reprend où il en était
            if let c = j["en_cours"] as? [[Double]] { appris = c.map { $0.map(Float.init) } }
        }
    }

    public static func installes(_ d: URL) -> Bool {
        ["silero_vad.onnx", "3dspeaker_speech_campplus_sv_en_voxceleb_16k.onnx"].allSatisfy {
            FileManager.default.fileExists(atPath: d.appendingPathComponent($0).path)
        } && ModelesVoix.complet(d.appendingPathComponent(ModelesVoix.PARAKEET))
    }

    public func charger() throws {
        guard asr == nil else { return }
        vad = try DetecteurParole(modele: modeles.appendingPathComponent("silero_vad.onnx").path, silenceFin: 0.85, dureeMax: 60)   // 0,6 s coupait ses phrases en morceaux (23/12)
        let coeurs = ProcessInfo.processInfo.activeProcessorCount
        asr = try Transcripteur(dossier: modeles.appendingPathComponent("sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8").path,
                                fils: max(1, min(4, coeurs)))
    }

    func empreinte(_ x: [Float]) -> [Float] {
        if let f = empreinteTest { return f(x) }
        if locuteur == nil {
            locuteur = try? EmpreinteVocale(modele: modeles.appendingPathComponent("3dspeaker_speech_campplus_sv_en_voxceleb_16k.onnx").path)
        }
        return locuteur?.calculer(x) ?? []
    }

    public func transcrire(_ x: [Float]) -> String {
        if let f = transcrireTest { return f(x) }
        let t0 = Date()
        let t = asr.transcrire(x)
        derniereMesure = (Date().timeIntervalSince(t0), Double(x.count) / 16000)
        return t
    }

    /// Reçoit du son 16 kHz mono (valeurs -1…1). Renvoie les événements de ce morceau.
    public func entendre(_ son: [Float]) throws -> [Evenement] {
        if enVeille { reste = []; return [] }
        try charger()
        if orsoParle?() == true { orsoParleT = attention.horloge() }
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
        evts += expirerAttente(parleEnCe: vad.parleEnCe)
        let trop = passe.count - 75 * 16000
        if trop > 0 { passe.removeFirst(trop); base += trop }
        evts += validerApprentissage()
        return evts
    }

    /// Personne n'a complété la phrase en suspens : elle est traitée telle quelle (et peut servir à apprendre ta voix).
    func expirerAttente(parleEnCe: Bool) -> [Evenement] {
        var evts: [Evenement] = []
        if let p = enAttente, attention.horloge() - max(p.quand, derniereParoleT) > Oreille.attenteSuite(p.texte, longue: p.longue), !parleEnCe {
            enAttente = nil              // personne n'a complété la phrase : on la traite telle quelle
            let v = attenteVoix
            attenteVoix = nil
            if estFragment(p.texte) && !p.nomme { evts.append(.ignore("(fragment) " + p.texte)) }
            else {
                if let v {               // elle peut servir à apprendre ta voix, comme une phrase entière
                    noterCandidate(v.x, nil, texte: p.texte, duree: v.duree, nomme: v.fort, s: simple(p.texte),
                                   question: p.texte.trimmingCharacters(in: .whitespaces).hasSuffix("?"),
                                   maintenant: attention.horloge(), raccourci: v.raccourci)
                }
                evts.append(.ordre(texte: p.texte, sur: p.sur, nomme: p.nomme))
            }
        }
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
        } else if !(attention.enSession || (profil != nil && ORDI.debut(simple(texte)))) {
            return []          // sans le nom, avant que ta voix soit apprise : rien ne commence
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
        let maintenant = attention.horloge()
        var note: Float?
        var emp: [Float]?
        if let p = profil {
            let e = empreinte(x)
            if !e.isEmpty {
                emp = e
                note = ressemblance(e, p)
                notes = Array((notes + [note!]).suffix(8))
            }
        }
        let texte = transcrire(x)
        // l'écho d'Orso : jeté ici, AVANT tout recollage avec une phrase en suspens (qui reste en attente)
        if !texte.isEmpty, estEcho?(texte) == true { return [.ignore("(écho) " + texte)] }
        // « apprends ma voix » en cours : les phrases servent à l'inscription, rien n'est lancé
        if let r = phraseInscription(x, emp, texte: texte, duree: duree, maintenant: maintenant) { return r }
        let s0 = simple(texte)
        // la première phrase après ⌘⌘ (consommée ici, qu'elle serve ou non)
        let apresRaccourci = !texte.isEmpty && attention.prendreRaccourci()
        // « c'est pas moi », « pas à toi » : ce qui vient d'être entendu ne servira jamais à apprendre ta voix
        if pasMoi(s0) { rejeterVoix() }
        if let r = jugerVoix(note: note, duree: duree, texte: texte, maintenant: maintenant) { return r }
        guard !texte.isEmpty else { return [] }
        if ARRETS.contains(s0) || estArret(texte) { return [.stop] }
        guard lisible(texte) else { return [] }
        let sureDeVoix = note.map { $0 >= (duree >= 1.2 ? Oreille.SEUIL : Oreille.SEUIL_COURT) } ?? false
        let avis = attention.analyser(texte, voixSure: sureDeVoix, voixConnue: profil != nil)
        if avis.finSession { enAttente = nil; attenteVoix = nil; return [.finSession] }
        guard avis.pourMoi else {
            if avis.nomProche { return [.ignore("(nom mal compris) " + texte)] }
            if avis.sansNomAvantVoix { return [.ignore("(voix pas apprise) " + texte)] }
            if !avis.nomme { tiersRecents.append(maintenant) }
            return [.ignore(texte)]
        }
        if avis.phrase.isEmpty { return [.presence] }
        if estArret(avis.phrase) { enAttente = nil; attenteVoix = nil; return [.stop] }
        let sur = sureDeVoix
        // une pause au milieu d'une phrase la coupait : on recolle avec le morceau précédent resté en suspens
        var texteFinal = avis.phrase, nomme = avis.nomme
        var xVoix = x, empVoix = emp, dureeVoix = duree, fortVoix = avis.nomFort, raccVoix = apresRaccourci
        if let p = enAttente, p.longue || maintenant - max(p.quand, derniereParoleT) < Oreille.attenteSuite(p.texte, longue: false) + 2 {
            texteFinal = p.texte + " " + avis.phrase
            nomme = nomme || p.nomme
            if let a = attenteVoix {     // la voix de toute la phrase : le nom dit au début compte pour la suite
                xVoix = Array((a.x + x).suffix(60 * 16000))
                empVoix = nil
                dureeVoix += a.duree
                fortVoix = fortVoix || a.fort
                raccVoix = raccVoix || a.raccourci
            }
        }
        enAttente = nil
        attenteVoix = nil
        if duree >= 59 {             // coupée par la limite de 60 s : tu parles encore, la suite sera recollée
            enAttente = (texteFinal, maintenant, sur, nomme, true)
            attenteVoix = (xVoix, fortVoix, raccVoix, dureeVoix)
            return []
        }
        // un bout de 1-2 mots (« But », « osm ») : très souvent le début d'une phrase coupée par une pause ;
        // on attend la suite EN SILENCE, et s'il n'y en a pas, il est jeté (avant : Orso répondait à chaque bout)
        if estFragment(texteFinal) && !nomme && !ORDI.debut(simple(texteFinal)) && !Attention.ADRESSEE.debut(simple(texteFinal)) && !attendAccord {
            enAttente = (texteFinal, maintenant, sur, nomme, false)
            attenteVoix = (xVoix, fortVoix, raccVoix, dureeVoix)
            return []
        }
        if phraseInachevee(texteFinal) && !attendAccord {
            enAttente = (texteFinal, maintenant, sur, nomme, false)
            attenteVoix = (xVoix, fortVoix, raccVoix, dureeVoix)
            return [.enSuspens(texteFinal)]
        }
        noterCandidate(xVoix, empVoix, texte: texteFinal, duree: dureeVoix, nomme: fortVoix, s: simple(texteFinal),
                       question: texteFinal.trimmingCharacters(in: .whitespaces).hasSuffix("?"), maintenant: maintenant,
                       raccourci: raccVoix)
        return [.ordre(texte: texteFinal, sur: sur, nomme: nomme)]
    }

    /// Voix qui ne ressemble pas à l'empreinte : on ne la jette pas en silence. Si elle appelle Orso par son nom
    /// (bien reconnu), c'est toi (l'empreinte est périmée : micro ou pièce différents) → acceptée, et l'empreinte est
    /// réapprise après 2 refus de ce genre. Sinon : une autre voix (télé…), ignorée mais notée. Le compte des refus
    /// ne repart à zéro que sur une phrase NOMMÉE reconnue : une phrase sans le nom qui ressemble à l'empreinte
    /// (la télé, si l'empreinte a été apprise sur elle) ne doit pas empêcher de la réapprendre.
    /// nil : la phrase continue son chemin.
    func jugerVoix(note: Float?, duree: Double, texte: String, maintenant: TimeInterval) -> [Evenement]? {
        guard let n = note else { return nil }
        if duree >= 1.2, n < Oreille.SEUIL {
            if estArret(texte) { return [.stop] }
            if attention.nomFort(texte) {
                refusNommes += 1
                if refusNommes >= 2 { oublierVoix(); surRepliVoix?() }
                return nil
            }
            if !texte.isEmpty { tiersRecents.append(maintenant) }
            return texte.isEmpty ? [] : [.ignore("(autre voix) " + texte)]
        }
        if attention.nomFort(texte) { refusNommes = 0 }
        return nil
    }

    // MARK: apprentissage de ta voix

    /// L'audio tiers domine : vidéo signalée par le Mac, ou au moins 2 phrases de tiers dans les 30 dernières secondes.
    func tiersDominant(_ t: TimeInterval) -> Bool {
        if audioTiers?() == true { return true }
        tiersRecents.removeAll { t - $0 > Oreille.FENETRE_TIERS }
        return tiersRecents.count >= 2
    }

    /// Une phrase rendue au Pilote peut servir à apprendre ta voix… s'il confirme qu'elle a donné une action ou une
    /// réponse (`voixUtile`). Conditions : au moins 1,2 s, conversation ouverte par toi (nom ou ⌘⌘), Orso muet
    /// pendant la phrase, pas de télé dominante, une phrase qui s'adresse à Orso. `nomme` : la phrase porte le nom
    /// BIEN reconnu ; `raccourci` : c'est la première phrase après ⌘⌘. Avant l'inscription, il faut l'un des deux
    /// (en conversation, toute phrase passe, la télé comprise : elle ne doit pas devenir « ta voix »). Voix déjà
    /// apprise : seule une phrase qui lui ressemble déjà la fait évoluer (jamais vers la télé).
    func noterCandidate(_ x: [Float], _ e: [Float]?, texte: String, duree: Double, nomme: Bool, s: String,
                        question: Bool, maintenant: TimeInterval, raccourci: Bool = false) {
        guard duree >= Oreille.DUREE_APPRENTISSAGE, attention.sessionDeConfiance,
              maintenant - orsoParleT > duree + SourdineMicro.MARGE + SourdineMicro.FIN_PHRASE,
              !tiersDominant(maintenant), !pasMoi(s) else { return }
        if profil == nil && !(nomme || raccourci) { return }
        guard nomme || question || Attention.ADRESSEE.debut(s) || ORDI.debut(s) || ORDRE.debut(s) else { return }
        let v = e ?? empreinte(x)
        guard !v.isEmpty else { return }
        if let p = profil, ressemblance(v, p) < Oreille.SEUIL { return }
        verrou.withLock {
            candidates.append(Candidate(texte: texte, empreinte: v, quand: maintenant))
            if candidates.count > 6 { candidates.removeFirst(candidates.count - 6) }
        }
    }

    /// Le Pilote : cette phrase (texte de l'ordre rendu) a donné une action ou une réponse. Elle sera apprise
    /// dans DELAI_VALIDATION secondes, sauf « c'est pas moi / pas à toi » entre-temps.
    public func voixUtile(_ texte: String) {
        let t = attention.horloge()
        verrou.withLock {
            guard let i = candidates.lastIndex(where: { $0.texte == texte }) else { return }
            var c = candidates.remove(at: i)
            c.quand = t
            aApprendre.append(c)
        }
    }

    /// « C'est pas moi », « pas à toi » : les phrases récentes ne sont jamais apprises.
    public func rejeterVoix() {
        verrou.withLock { candidates.removeAll(); aApprendre.removeAll() }
    }

    /// Apprend les phrases utiles dont le délai de validation est passé ; ferme une inscription expirée.
    func validerApprentissage() -> [Evenement] {
        let t = attention.horloge()
        let prets: [Candidate] = verrou.withLock {
            let p = aApprendre.filter { t - $0.quand >= Oreille.DELAI_VALIDATION }
            aApprendre.removeAll { t - $0.quand >= Oreille.DELAI_VALIDATION }
            candidates.removeAll { t - $0.quand > 300 }
            if let i = inscription, t > i.jusqua { inscription = nil }
            return p
        }
        return prets.flatMap { apprendre($0.empreinte) }
    }

    /// Une phrase sûre de ta voix : avant l'inscription, 4 phrases cohérentes entre elles suffisent ;
    /// ensuite, l'empreinte suit ta voix doucement (moyenne glissante).
    func apprendre(_ e: [Float]) -> [Evenement] {
        guard !e.isEmpty else { return [] }
        if let p = profil, p.count == e.count {
            let w = Oreille.POIDS_MISE_A_JOUR
            profil = normaliser(zip(p, e).map { (1 - w) * $0 + w * $1 })
            sauverVoix()
            return []
        }
        appris.append(e)
        if appris.count > 8 { appris.removeFirst(appris.count - 8) }
        if let g = Oreille.groupeCoherent(appris, mini: Oreille.PHRASES_APPRISES, seuil: Oreille.SEUIL) {
            inscrire(g)
            return [.voixApprise]
        }
        sauverVoix()                 // les phrases déjà retenues survivent à un redémarrage
        return []
    }

    /// Le plus grand groupe d'empreintes qui se ressemblent (une phrase de télé glissée parmi les tiennes est écartée).
    static func groupeCoherent(_ liste: [[Float]], mini: Int, seuil: Float) -> [[Float]]? {
        var mieux: [[Float]] = []
        for graine in liste {
            let g = liste.filter { ressemblance(graine, $0) >= seuil }
            if g.count > mieux.count { mieux = g }
        }
        guard mieux.count >= mini else { return nil }
        let centre = normaliser(somme(mieux))
        let g = mieux.filter { ressemblance(centre, $0) >= seuil }
        return g.count >= mini ? g : nil
    }

    static func somme(_ l: [[Float]]) -> [Float] { l.dropFirst().reduce(l[0]) { zip($0, $1).map(+) } }

    func inscrire(_ empreintes: [[Float]]) {
        profil = normaliser(Oreille.somme(empreintes))
        appris = []
        refusNommes = 0
        verrou.withLock { candidates.removeAll(); aApprendre.removeAll(); inscription = nil }
        sauverVoix()
    }

    /// voix_mac.json, 0600, remplacé d'un coup : l'empreinte, ou les phrases déjà retenues avant l'inscription.
    func sauverVoix() {
        var j: [String: Any] = [:]
        if let p = profil { j["empreinte"] = p.map(Double.init) } else if !appris.isEmpty { j["en_cours"] = appris.map { $0.map(Double.init) } }
        if j.isEmpty { try? FileManager.default.removeItem(at: fichierVoix); return }
        if let d = try? JSONSerialization.data(withJSONObject: j) { try? ecrireFichierPrive(d, fichierVoix) }
    }

    /// « Orso, apprends ma voix » : les 3 prochaines phrases courtes (≥ 0,8 s) servent à t'inscrire tout de suite.
    @discardableResult
    public func demarrerInscription() -> Bool {
        let t = attention.horloge()
        verrou.withLock { inscription = (Oreille.PHRASES_INSCRIPTION, t + Oreille.ATTENTE_INSCRIPTION, [], 1) }
        return true
    }

    public var inscriptionEnCours: Bool { verrou.withLock { inscription != nil } }

    /// nil : pas d'inscription en cours (la phrase suit son chemin normal).
    func phraseInscription(_ x: [Float], _ e: [Float]?, texte: String, duree: Double, maintenant: TimeInterval) -> [Evenement]? {
        guard var i = verrou.withLock({ inscription }) else { return nil }
        if maintenant > i.jusqua {
            verrou.withLock { inscription = nil }
            return nil
        }
        if !texte.isEmpty && estArret(texte) {
            verrou.withLock { inscription = nil }
            return [.stop]
        }
        // « annule », « laisse tomber » : l'inscription s'arrête (rien n'est appris)
        if !texte.isEmpty && Oreille.ANNULE_INSCRIPTION.entier(simple(texte).trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:!?"))) {
            verrou.withLock { inscription = nil }
            return [.inscriptionArretee(echec: false)]
        }
        // phrase trop courte, inaudible, ou Orso parlait (sa consigne lue à voix haute) : pas comptée
        guard duree >= Oreille.DUREE_INSCRIPTION, !texte.isEmpty, lisible(texte),
              maintenant - orsoParleT > duree + SourdineMicro.MARGE + SourdineMicro.FIN_PHRASE else { return [] }
        let v = e ?? empreinte(x)
        guard !v.isEmpty else { return [] }
        i.empreintes.append(v)
        i.reste -= 1
        if i.reste > 0 {
            verrou.withLock { inscription = i }
            return [.inscription(reste: i.reste)]
        }
        // toutes les phrases doivent se ressembler deux à deux (une seule et même voix ; phrases courtes : seuil court.
        // Mesuré sur des voix de synthèse : même voix 0,46-0,75, voix différentes < 0,15)
        let e = i.empreintes
        let coherent = e.indices.allSatisfy { a in e.indices.allSatisfy { b in a >= b || ressemblance(e[a], e[b]) >= Oreille.SEUIL_COURT } }
        if coherent {
            inscrire(i.empreintes)
            return [.voixApprise]
        }
        // 2 essais au plus, dans la même échéance (jamais renouvelée : l'inscription ne peut pas durer sans fin)
        guard i.essai < Oreille.ESSAIS_INSCRIPTION else {
            verrou.withLock { inscription = nil }
            return [.inscriptionArretee(echec: true)]
        }
        verrou.withLock { inscription = (Oreille.PHRASES_INSCRIPTION, i.jusqua, [], i.essai + 1) }
        return [.inscriptionRatee]
    }

    static let ANNULE_INSCRIPTION = Motif(#"(?:(?:orso|non|bon|euh)[ ,]+)*(?:annule|annuler|annule tout|annule l'inscription|laisse tomber|"#
        + #"on arrete|arrete l'inscription|arrete d'apprendre ma voix|tant pis)"#)

    public func oublierVoix() {
        profil = nil
        appris = []
        refusNommes = 0
        verrou.withLock { candidates.removeAll(); aApprendre.removeAll(); inscription = nil }
        try? FileManager.default.removeItem(at: fichierVoix)
    }

    /// Un « oui » parlé ne vaut accord que si la voix est sûre — ou si personne n'a encore de profil
    /// et que c'est le micro du Mac (la personne devant le Mac). Décidé par le moteur.
    public var voixConnue: Bool { profil != nil }
}
