// Oreille d'Orso côté app : micro avec le traitement vocal d'Apple (annulation d'écho, comme FaceTime) et
// dictée française d'Apple, uniquement sur le Mac. Le texte part au moteur (POST /entendu), qui décide si c'est
// pour lui. Si la dictée hors ligne n'est pas disponible, Orso n'écoute pas plutôt que d'envoyer ta voix ailleurs.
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
    private(set) var enMarche = false
    private(set) var probleme: String?      // affiché dans la fenêtre de réglage

    static var autorisee: Bool { SFSpeechRecognizer.authorizationStatus() == .authorized }

    static func demanderAutorisation(_ fini: @escaping (Bool) -> Void) {
        SFSpeechRecognizer.requestAuthorization { st in
            DispatchQueue.main.async { fini(st == .authorized) }
        }
    }

    func demarrer() {
        guard !enMarche, Ecoute.autorisee, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
              let r = reconnaisseur else { return }
        guard r.supportsOnDeviceRecognition else {
            probleme = "La dictée française hors ligne n'est pas installée : Réglages Système → Clavier → Dictée → Français."
            return
        }
        probleme = nil
        let entree = moteur.inputNode
        do { try entree.setVoiceProcessingEnabled(true) } catch { NSLog("Orso : traitement vocal indisponible : \(error)") }
        if #available(macOS 14.0, *) {
            entree.voiceProcessingOtherAudioDuckingConfiguration =
                AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .min)
        }
        // format demandé explicitement : une seule voie, à la fréquence du micro (le traitement vocal en ajoute)
        let natif = entree.outputFormat(forBus: 0)
        guard let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: natif.sampleRate, channels: 1,
                                       interleaved: false),
              let convertisseur = AVAudioConverter(from: natif, to: mono) else {
            probleme = "Format du micro inattendu."
            return
        }
        entree.installTap(onBus: 0, bufferSize: 1024, format: natif) { [weak self] brut, _ in
            guard let s = self,
                  let tampon = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: brut.frameLength) else { return }
            var donne = false
            var err: NSError?
            convertisseur.convert(to: tampon, error: &err) { _, statut in
                if donne { statut.pointee = .noDataNow; return nil }
                donne = true
                statut.pointee = .haveData
                return brut
            }
            if err != nil || tampon.frameLength == 0 { return }
            s.verrou.lock()
            s.demande?.append(tampon)
            s.recents.append(tampon)
            let garder = Int(0.5 * tampon.format.sampleRate / Double(max(tampon.frameLength, 1))) + 1
            if s.recents.count > garder { s.recents.removeFirst(s.recents.count - garder) }
            s.verrou.unlock()
        }
        moteur.prepare()
        do { try moteur.start() } catch {
            NSLog("Orso : micro indisponible : \(error)")
            entree.removeTap(onBus: 0)
            probleme = "Le micro ne démarre pas (\(error.localizedDescription))."
            return
        }
        enMarche = true
        // casque, AirPods, autre micro : macOS arrête le moteur sans prévenir ; on repart proprement
        observateur = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: moteur,
                                                             queue: .main) { [weak self] _ in
            self?.arreter()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.demarrer() }
        }
        nouvelleTache()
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
    }

    // Une tâche de dictée par phrase. À la fin d'une phrase, le texte part une seule fois et une nouvelle tâche
    // reprend aussitôt, avec la dernière demi-seconde de son pour ne pas perdre le début de la phrase suivante.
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
                        // fin de phrase : 0,6 s sans nouveau mot (0,4 s si la phrase se termine déjà par un point)
                        let attente = texte.hasSuffix(".") || texte.hasSuffix("?") ? 0.4 : 0.6
                        s.minuterieFin = Timer.scheduledTimer(withTimeInterval: attente, repeats: false) { _ in
                            s.finir(s.dernierPartiel, generation: ma)
                        }
                    }
                } else if erreur != nil {
                    s.minuterieFin?.invalidate()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        if s.generation == ma { s.nouvelleTache() }
                    }
                }
            }
        }
    }

    private func finir(_ texte: String, generation ma: Int) {
        guard ma == generation else { return }          // déjà envoyé (fin par minuterie ET résultat final)
        minuterieFin?.invalidate()
        let t = texte.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { envoyer(t, partiel: false) }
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
    }
}
