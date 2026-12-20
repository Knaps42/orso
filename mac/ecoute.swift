// Oreille d'Orso côté app : micro avec le traitement vocal d'Apple (annulation d'écho, comme FaceTime).
// Deux façons de transcrire, toujours sur le Mac :
//  • « apple » : la dictée d'Apple hors ligne (Mac Apple silicon avec le français installé) → texte vers /entendu ;
//  • « locale » : sinon (Mac Intel : Apple enverrait la voix sur ses serveurs), le son nettoyé part au moteur
//    (/micro_app), qui transcrit avec la reconnaissance livrée dans l'app. Aucun téléchargement, rien ne sort du Mac.
import AVFoundation
import Foundation
import Speech

final class Ecoute {
    private let moteur = AVAudioEngine()
    private let verrou = NSLock()
    private var demande: SFSpeechAudioBufferRecognitionRequest?     // protégée par `verrou` (fil audio / fil principal)
    private var recents: [AVAudioPCMBuffer] = []                     // ~0,5 s : rejoués dans la phrase suivante
    private var tache: SFSpeechRecognitionTask?
    private var generation = 0                                       // chaque tâche a son numéro : les vieux rappels sont ignorés
    private let reconnaisseur = SFSpeechRecognizer(locale: Locale(identifier: "fr-FR"))
    private var dernierPartiel = ""
    private var minuterieFin: Timer?
    private var envoyePartielLe = Date.distantPast
    private var observateur: NSObjectProtocol?
    private var tuyau: URLSessionWebSocketTask?                      // mode « locale » : le son vers le moteur
    private var enAttente = Data()                                   // fil audio uniquement
    private(set) var enMarche = false
    private(set) var mode = ""
    private(set) var probleme: String?
    private var envois = 0
    private var erreurs = 0
    private var dernierTexte = ""
    private static let dossier = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".pilote-mac")
    /// Réglages d'essai (canal de test) : forcer un mode, couper l'annulation d'écho pour tester avec les haut-parleurs.
    private static func essai(_ nom: String) -> String? {
        (try? String(contentsOf: dossier.appendingPathComponent(nom), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static var autorisee: Bool { SFSpeechRecognizer.authorizationStatus() == .authorized }

    /// La dictée d'Apple ne sert que si elle reste sur le Mac ; sinon on n'a besoin que du micro.
    /// (seulement si on l'a choisie : par défaut Orso n'en a pas besoin, et ne demande donc pas cette autorisation)
    static var dicteeLocaleApple: Bool {
        essai("ecoute_mode") == "apple" && SFSpeechRecognizer(locale: Locale(identifier: "fr-FR"))?.supportsOnDeviceRecognition == true
    }

    static func demanderAutorisation(_ fini: @escaping (Bool) -> Void) {
        SFSpeechRecognizer.requestAuthorization { st in
            DispatchQueue.main.async { fini(st == .authorized) }
        }
    }

    func demarrer() {
        guard !enMarche, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return }
        // Par défaut : la reconnaissance d'Orso (celle qui a marché en 0.13 : Netflix, film lancé à la voix).
        // La dictée d'Apple reste à l'essai tant qu'elle n'a pas été validée avec ta vraie voix.
        var apple = false
        if let force = Ecoute.essai("ecoute_mode") {
            apple = force == "apple" && Ecoute.autorisee && reconnaisseur?.supportsOnDeviceRecognition == true
        }
        mode = apple ? "apple" : "locale"
        let entree = moteur.inputNode
        let echo = Ecoute.essai("essai_sans_echo") == nil && !sansTraitement   // l'essai par haut-parleurs coupe l'annulation d'écho
        do { try entree.setVoiceProcessingEnabled(echo) } catch { NSLog("Orso : traitement vocal indisponible : \(error)") }
        if #available(macOS 14.0, *) {
            entree.voiceProcessingOtherAudioDuckingConfiguration =
                AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .min)
        }
        let natif = entree.outputFormat(forBus: 0)
        // On prend nous-mêmes la 1re voie du micro (le traitement vocal en ajoute d'autres) : l'AVAudioConverter
        // donnait un son nul sur Mac Intel (« macOS me bloque le micro » alors que tout était autorisé).
        guard natif.commonFormat == .pcmFormatFloat32, natif.sampleRate > 0,
              let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: natif.sampleRate, channels: 1, interleaved: false)
        else {
            noter("Format du micro inattendu (\(natif)).")
            return
        }
        let pas = natif.sampleRate / 16000
        let ecart = natif.isInterleaved ? Int(natif.channelCount) : 1     // voies entrelacées : 1 échantillon sur `ecart`
        silenceTotal = 0
        position = 0
        noyau = []
        if !apple { ouvrirTuyau() }
        entree.installTap(onBus: 0, bufferSize: 1024, format: natif) { [weak self] brut, _ in
            guard let s = self, let voies = brut.floatChannelData else { return }
            let n = Int(brut.frameLength)
            if n == 0 { return }
            let src = voies[0]
            var crete: Float = 0
            for i in 0..<n { crete = max(crete, abs(src[i * ecart])) }
            s.mesurer(crete)
            if apple {
                guard let t = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: AVAudioFrameCount(n)) else { return }
                t.frameLength = AVAudioFrameCount(n)
                let dst = t.floatChannelData![0]
                for i in 0..<n { dst[i] = src[i * ecart] }
                s.recevoirApple(t)
            } else {
                // 16 kHz, 16 bits : vrai filtre passe-bas (sinon les aigus se replient et la transcription se trompe),
                // puis rééchantillonnage, position gardée d'un bloc à l'autre
                let filtre = s.filtrer(src, n: n, ecart: ecart, frequence: natif.sampleRate)
                var sortie = [Int16]()
                sortie.reserveCapacity(Int(Double(n) / pas) + 2)
                var x = s.position
                while x < Double(n - 1) {
                    let i = Int(x), f = Float(x - Double(i))
                    let v = filtre[i] * (1 - f) + filtre[i + 1] * f
                    sortie.append(Int16(max(-1, min(1, v)) * 32767))
                    x += pas
                }
                s.position = x - Double(n)
                s.recevoirLocale(sortie)
            }
        }
        moteur.prepare()
        do { try moteur.start() } catch {
            entree.removeTap(onBus: 0)
            fermerTuyau()
            noter("Le micro ne démarre pas (\(error.localizedDescription)).")
            return
        }
        enMarche = true
        noter(sansTraitement ? probleme : nil)
        // casque, AirPods, autre micro : macOS arrête le moteur sans prévenir ; on repart proprement
        observateur = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: moteur,
                                                             queue: .main) { [weak self] _ in
            self?.arreter()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.demarrer() }
        }
        if apple { nouvelleTache() }
    }

    func arreter() {
        guard enMarche else { return }
        enMarche = false
        if let o = observateur { NotificationCenter.default.removeObserver(o) }
        observateur = nil
        generation += 1
        minuterieFin?.invalidate()
        tache?.cancel()
        tache = nil
        verrou.lock(); demande = nil; recents = []; verrou.unlock()
        moteur.inputNode.removeTap(onBus: 0)
        moteur.stop()
        niveauInstant = 0
        fermerTuyau()
        noter(probleme)
    }

    // MARK: mode « locale » : le son part au moteur par paquets de 0,1 s

    private func ouvrirTuyau() {
        guard let j = EtatOrso.jeton(), let url = URL(string: "ws://127.0.0.1:8765/micro_app") else { return }
        var r = URLRequest(url: url)
        r.setValue("Bearer \(j)", forHTTPHeaderField: "Authorization")
        let t = URLSession.shared.webSocketTask(with: r)
        tuyau = t
        t.resume()
        guetter(t)
    }

    /// Le moteur ferme le tuyau (redémarrage, reconnaissance absente) : on s'arrête, la minuterie relance.
    private func guetter(_ t: URLSessionWebSocketTask) {
        t.receive { [weak self] resultat in
            if case .failure = resultat {
                DispatchQueue.main.async {
                    guard let s = self, s.tuyau === t else { return }
                    s.probleme = "Le moteur d'Orso ne reçoit pas le son (il redémarre ?)."
                    s.arreter()
                }
            } else {
                self?.guetter(t)
            }
        }
    }

    private func fermerTuyau() {
        tuyau?.cancel(with: .normalClosure, reason: nil)
        tuyau = nil
    }

    private var position = 0.0                  // fil audio uniquement
    private var silenceTotal = 0                // blocs de son strictement nul d'affilée (fil audio)
    private var niveau: Float = 0               // crête de la dernière seconde, pour le diagnostic
    private var sansTraitement = false          // repli : micro sans traitement vocal s'il ne rend que du silence

    /// Un micro autorisé rend toujours un peu de bruit. Du zéro absolu pendant 3 s = traitement vocal en panne :
    /// on repart sans lui plutôt que de rester sourd.
    private var noyau: [Float] = []           // filtre passe-bas (sinus cardinal fenêtré), calculé une fois
    private var historique: [Float] = []      // fin du bloc précédent, pour un filtrage sans couture

    /// Passe-bas à 7,2 kHz (sous la moitié de 16 kHz) avant de descendre à 16 kHz.
    fileprivate func filtrer(_ src: UnsafeMutablePointer<Float>, n: Int, ecart: Int, frequence: Double) -> [Float] {
        if noyau.isEmpty {
            let taps = 63, fc = 7200 / frequence
            noyau = (0..<taps).map { k in
                let m = Double(k - taps / 2)
                let sinc = m == 0 ? 2 * fc : sin(2 * .pi * fc * m) / (.pi * m)
                let fenetre = 0.54 - 0.46 * cos(2 * .pi * Double(k) / Double(taps - 1))
                return Float(sinc * fenetre)
            }
            let somme = noyau.reduce(0, +)
            noyau = noyau.map { $0 / somme }
            historique = [Float](repeating: 0, count: taps - 1)
        }
        var entree = historique
        entree.reserveCapacity(historique.count + n)
        for i in 0..<n { entree.append(src[i * ecart]) }
        var sortie = [Float](repeating: 0, count: n)
        let k = noyau.count
        entree.withUnsafeBufferPointer { e in
            noyau.withUnsafeBufferPointer { h in
                for i in 0..<n {
                    var acc: Float = 0
                    for j in 0..<k { acc += e[i + j] * h[k - 1 - j] }
                    sortie[i] = acc
                }
            }
        }
        historique = Array(entree.suffix(k - 1))
        return sortie
    }

    /// Voix captée à l'instant (0…1), pour animer la bulle.
    private(set) var niveauInstant: Float = 0
    private func mesurer(_ crete: Float) {
        niveauInstant = crete
        niveau = max(niveau * 0.98, crete)
        silenceTotal = crete == 0 ? silenceTotal + 1 : 0
        if silenceTotal == 140 && !sansTraitement {           // ~3 s de blocs de 1024 à 48 kHz
            DispatchQueue.main.async {
                self.sansTraitement = true
                self.probleme = "Le traitement vocal d'Apple ne rendait que du silence : micro utilisé sans lui."
                self.arreter()
                self.demarrer()
            }
        }
    }

    private func recevoirLocale(_ echantillons: [Int16]) {
        echantillons.withUnsafeBytes { enAttente.append(contentsOf: $0) }
        while enAttente.count >= 3200 {          // 1600 échantillons = 0,1 s
            let bout = Data(enAttente.prefix(3200))
            enAttente = Data(enAttente.dropFirst(3200))
            tuyau?.send(.data(bout)) { _ in }
            envois += 1
            if envois % 100 == 1 { DispatchQueue.main.async { self.noter(self.probleme) } }      // toutes les 10 s
        }
    }

    // MARK: mode « apple » : une tâche de dictée par phrase

    private func recevoirApple(_ tampon: AVAudioPCMBuffer) {
        verrou.lock()
        demande?.append(tampon)
        recents.append(tampon)
        let garder = Int(0.5 * tampon.format.sampleRate / Double(max(tampon.frameLength, 1))) + 1
        if recents.count > garder { recents.removeFirst(recents.count - garder) }
        verrou.unlock()
    }

    private func nouvelleTache() {
        guard enMarche, let r = reconnaisseur else { return }
        generation += 1
        let ma = generation
        tache?.cancel()
        let d = SFSpeechAudioBufferRecognitionRequest()
        d.shouldReportPartialResults = true
        d.taskHint = .dictation
        d.requiresOnDeviceRecognition = true            // jamais chez Apple : la voix reste sur le Mac
        if #available(macOS 13.0, *) { d.addsPunctuation = true }
        d.contextualStrings = ["Orso", "Safari", "Firefox", "YouTube", "Calculette", "Finder", "Spotlight"]
        verrou.lock()
        for t in recents { d.append(t) }
        demande = d
        verrou.unlock()
        dernierPartiel = ""
        tache = r.recognitionTask(with: d) { [weak self] resultat, erreur in
            DispatchQueue.main.async {
                guard let s = self, s.generation == ma else { return }      // rappel d'une tâche déjà remplacée
                if let res = resultat {
                    let texte = res.bestTranscription.formattedString
                    if res.isFinal {
                        s.finir(texte, generation: ma)
                    } else if texte != s.dernierPartiel {
                        s.dernierPartiel = texte
                        s.partiel(texte)
                        s.minuterieFin?.invalidate()
                        let attente = texte.hasSuffix(".") || texte.hasSuffix("?") ? 0.4 : 0.6
                        s.minuterieFin = Timer.scheduledTimer(withTimeInterval: attente, repeats: false) { _ in
                            s.finir(s.dernierPartiel, generation: ma)
                        }
                    }
                } else if let e = erreur {
                    s.minuterieFin?.invalidate()
                    s.erreurs += 1
                    if s.erreurs % 20 == 1 { s.noter("Dictée d'Apple : \(e.localizedDescription)") }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        if s.generation == ma { s.nouvelleTache() }
                    }
                }
            }
        }
    }

    private func finir(_ texte: String, generation ma: Int) {
        guard ma == generation else { return }
        minuterieFin?.invalidate()
        let t = texte.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { envoyer(t, partiel: false); dernierTexte = t; noter(nil) }
        verrou.lock(); demande?.endAudio(); verrou.unlock()
        nouvelleTache()
    }

    private func partiel(_ texte: String) {
        guard Date().timeIntervalSince(envoyePartielLe) > 0.25 else { return }
        envoyePartielLe = Date()
        envoyer(texte, partiel: true)
    }

    private func envoyer(_ texte: String, partiel: Bool) {
        guard let j = EtatOrso.jeton(), let url = URL(string: "http://127.0.0.1:8765/entendu") else { return }
        var r = URLRequest(url: url, timeoutInterval: 10)
        r.httpMethod = "POST"
        r.setValue("Bearer \(j)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try? JSONSerialization.data(withJSONObject: ["texte": texte, "partiel": partiel])
        URLSession.shared.dataTask(with: r).resume()
        envois += 1
    }

    // MARK: état, lisible par le moteur (diagnostic) et par la fenêtre de réglage

    private func noter(_ souci: String?) {
        probleme = souci
        let f = Ecoute.dossier.appendingPathComponent("ecoute.json")
        var d: [String: Any] = ["mode": mode, "en_marche": enMarche, "envois": envois, "erreurs": erreurs,
                                "niveau": Double(niveau), "sans_traitement_vocal": sansTraitement,
                                "dernier_texte": dernierTexte, "echo_retire": Ecoute.essai("essai_sans_echo") == nil,
                                "dictee_apple_locale": reconnaisseur?.supportsOnDeviceRecognition == true,
                                "heure": ISO8601DateFormatter().string(from: Date())]
        if let p = souci { d["probleme"] = p }
        if let data = try? JSONSerialization.data(withJSONObject: d) { try? data.write(to: f, options: .atomic) }
    }
}
