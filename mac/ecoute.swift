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
        let echo = Ecoute.essai("essai_sans_echo") == nil      // l'essai par haut-parleurs a besoin de couper l'annulation d'écho
        do { try entree.setVoiceProcessingEnabled(echo) } catch { NSLog("Orso : traitement vocal indisponible : \(error)") }
        if #available(macOS 14.0, *) {
            entree.voiceProcessingOtherAudioDuckingConfiguration =
                AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .min)
        }
        let natif = entree.outputFormat(forBus: 0)
        // dictée d'Apple : mono à la fréquence du micro ; moteur local : 16 kHz mono 16 bits
        let cible = apple
            ? AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: natif.sampleRate, channels: 1, interleaved: false)
            : AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: false)
        guard let sortie = cible, let convertisseur = AVAudioConverter(from: natif, to: sortie) else {
            noter("Format du micro inattendu.")
            return
        }
        if !apple { ouvrirTuyau() }
        entree.installTap(onBus: 0, bufferSize: 1024, format: natif) { [weak self] brut, _ in
            guard let s = self else { return }
            let capacite = AVAudioFrameCount(Double(brut.frameLength) * sortie.sampleRate / natif.sampleRate) + 32
            guard let tampon = AVAudioPCMBuffer(pcmFormat: sortie, frameCapacity: capacite) else { return }
            var donne = false
            var err: NSError?
            convertisseur.convert(to: tampon, error: &err) { _, statut in
                if donne { statut.pointee = .noDataNow; return nil }
                donne = true
                statut.pointee = .haveData
                return brut
            }
            if err != nil || tampon.frameLength == 0 { return }
            if apple { s.recevoirApple(tampon) } else { s.recevoirLocale(tampon) }
        }
        moteur.prepare()
        do { try moteur.start() } catch {
            entree.removeTap(onBus: 0)
            fermerTuyau()
            noter("Le micro ne démarre pas (\(error.localizedDescription)).")
            return
        }
        enMarche = true
        noter(nil)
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

    private func recevoirLocale(_ tampon: AVAudioPCMBuffer) {
        guard let p = tampon.int16ChannelData else { return }
        enAttente.append(Data(bytes: p[0], count: Int(tampon.frameLength) * 2))
        while enAttente.count >= 3200 {          // 1600 échantillons = 0,1 s
            let bout = Data(enAttente.prefix(3200))
            enAttente = Data(enAttente.dropFirst(3200))
            tuyau?.send(.data(bout)) { _ in }
            envois += 1
            if envois % 600 == 1 { DispatchQueue.main.async { self.noter(self.probleme) } }      // toutes les minutes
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
                                "dernier_texte": dernierTexte, "echo_retire": Ecoute.essai("essai_sans_echo") == nil,
                                "dictee_apple_locale": reconnaisseur?.supportsOnDeviceRecognition == true,
                                "heure": ISO8601DateFormatter().string(from: Date())]
        if let p = souci { d["probleme"] = p }
        if let data = try? JSONSerialization.data(withJSONObject: d) { try? data.write(to: f, options: .atomic) }
    }
}
