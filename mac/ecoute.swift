// Oreille d'Orso côté app : micro avec le traitement vocal d'Apple (annulation d'écho, comme FaceTime) et
// dictée française d'Apple sur le Mac. Le texte part au moteur (POST /entendu), qui décide si c'est pour lui.
import AVFoundation
import Foundation
import Speech

final class Ecoute {
    private let moteur = AVAudioEngine()
    private var demande: SFSpeechAudioBufferRecognitionRequest?
    private var tache: SFSpeechRecognitionTask?
    private let reconnaisseur = SFSpeechRecognizer(locale: Locale(identifier: "fr-FR"))
    private var dernierPartiel = ""
    private var minuterieFin: Timer?
    private var envoyePartielLe = Date.distantPast
    private(set) var enMarche = false
    var etat: ((String) -> Void)?          // pour la fenêtre de bienvenue

    static var autorisee: Bool { SFSpeechRecognizer.authorizationStatus() == .authorized }

    static func demanderAutorisation(_ fini: @escaping (Bool) -> Void) {
        SFSpeechRecognizer.requestAuthorization { st in
            DispatchQueue.main.async { fini(st == .authorized) }
        }
    }

    func demarrer() {
        guard !enMarche, Ecoute.autorisee, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
              let r = reconnaisseur, r.isAvailable else { return }
        let entree = moteur.inputNode
        // annulation d'écho : retire du micro ce que le Mac joue lui-même ; si le Mac refuse, on écoute quand même
        do { try entree.setVoiceProcessingEnabled(true) } catch { NSLog("Orso : traitement vocal indisponible : \(error)") }
        if #available(macOS 14.0, *) {
            // ne pas baisser le son des autres applis pendant l'écoute (la musique et les vidéos restent normales)
            entree.voiceProcessingOtherAudioDuckingConfiguration =
                AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .min)
        }
        let format = entree.outputFormat(forBus: 0)
        entree.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] tampon, _ in
            self?.demande?.append(tampon)
        }
        moteur.prepare()
        do { try moteur.start() } catch {
            NSLog("Orso : micro indisponible : \(error)")
            entree.removeTap(onBus: 0)
            return
        }
        enMarche = true
        nouvelleTache()
    }

    func arreter() {
        guard enMarche else { return }
        enMarche = false
        tache?.cancel()
        tache = nil
        demande = nil
        moteur.inputNode.removeTap(onBus: 0)
        moteur.stop()
    }

    // Une tâche de dictée par phrase : à la fin d'une phrase (silence), le texte part et une nouvelle tâche reprend.
    private func nouvelleTache() {
        guard enMarche, let r = reconnaisseur else { return }
        tache?.cancel()
        let d = SFSpeechAudioBufferRecognitionRequest()
        d.shouldReportPartialResults = true
        d.taskHint = .dictation
        if r.supportsOnDeviceRecognition { d.requiresOnDeviceRecognition = true }   // ta voix ne quitte pas le Mac
        if #available(macOS 13.0, *) { d.addsPunctuation = true }
        d.contextualStrings = ["Orso", "Safari", "Firefox", "YouTube", "Calculette", "Finder"]
        demande = d
        dernierPartiel = ""
        tache = r.recognitionTask(with: d) { [weak self] resultat, erreur in
            guard let s = self else { return }
            DispatchQueue.main.async {
                if let res = resultat {
                    let texte = res.bestTranscription.formattedString
                    if res.isFinal {
                        s.finir(texte)
                    } else if texte != s.dernierPartiel {
                        s.dernierPartiel = texte
                        s.partiel(texte)
                        // fin de phrase : 0,8 s sans nouveau mot (la dictée d'Apple attend parfois plus longtemps)
                        s.minuterieFin?.invalidate()
                        s.minuterieFin = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: false) { _ in
                            s.finir(s.dernierPartiel)
                        }
                    }
                } else if erreur != nil {
                    s.minuterieFin?.invalidate()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { s.nouvelleTache() }
                }
            }
        }
    }

    private func finir(_ texte: String) {
        minuterieFin?.invalidate()
        let t = texte.trimmingCharacters(in: .whitespacesAndNewlines)
        dernierPartiel = ""
        if !t.isEmpty { envoyer(t, partiel: false) }
        demande?.endAudio()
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
