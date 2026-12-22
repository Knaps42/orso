#if os(macOS)
import AVFoundation
import Foundation

/// Le micro du Mac, en direct dans le processus (port de mac/ecoute.swift, mode « locale », sans WebSocket).
/// Traitement vocal d'Apple (annulation d'écho, comme FaceTime), premier canal pris à la main (le
/// convertisseur d'AVAudio rendait un son nul sur Mac Intel), passe-bas à 7,2 kHz puis 16 kHz Float,
/// remis à `surSon` (l'intégration le branche sur `Oreille.entendre`). Si le traitement vocal ne rend
/// que du zéro absolu pendant 3 s, le micro repart sans lui. État écrit dans ~/.pilote-mac/ecoute.json
/// (jamais de son ni de texte dedans). Rien ne quitte le Mac.
/// `demarrer` et `arreter` se font dans le fil principal (ils y passent d'eux-mêmes).
public final class MicroMac: @unchecked Sendable {
    private let moteur = AVAudioEngine()
    private let dossier: URL
    private var observateur: NSObjectProtocol?
    private var reech: Reechantillonneur?
    private var silence = DetecteurSilence(frequence: 48000)
    private var niveau: Float = 0
    private var blocs = 0
    /// Son à 16 kHz, mono, Float de -1 à 1 (appelé dans le fil audio : ne pas y bloquer).
    public var surSon: (@Sendable ([Float]) -> Void)?
    /// Voix captée à l'instant (0…1), pour animer la bulle.
    public private(set) var niveauInstant: Float = 0
    public private(set) var enMarche = false
    public private(set) var probleme: String?
    /// Repli : micro sans traitement vocal s'il ne rend que du silence.
    public private(set) var sansTraitement = false

    public init(dossier: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".pilote-mac")) {
        self.dossier = dossier
    }

    /// Réglage d'essai (canal de test) : couper l'annulation d'écho pour tester avec les haut-parleurs.
    private func essai(_ nom: String) -> String? {
        (try? String(contentsOf: dossier.appendingPathComponent(nom), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func demarrer() {
        guard Thread.isMainThread else { DispatchQueue.main.async { self.demarrer() }; return }
        guard !enMarche else { return }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { ok in
                DispatchQueue.main.async { ok ? self.demarrer() : self.noter("macOS refuse le micro à Orso (Réglages Système > Confidentialité > Micro).") }
            }
            return
        default:
            noter("macOS refuse le micro à Orso (Réglages Système > Confidentialité > Micro).")
            return
        }
        let entree = moteur.inputNode
        let echo = essai("essai_sans_echo") == nil && !sansTraitement
        do { try entree.setVoiceProcessingEnabled(echo) } catch { NSLog("Orso : traitement vocal indisponible : \(error)") }
        if #available(macOS 14.0, *) {
            entree.voiceProcessingOtherAudioDuckingConfiguration =
                AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .min)
        }
        let natif = entree.outputFormat(forBus: 0)
        guard natif.commonFormat == .pcmFormatFloat32, natif.sampleRate > 0 else {
            noter("Format du micro inattendu (\(natif)).")
            return
        }
        let ecart = natif.isInterleaved ? Int(natif.channelCount) : 1     // voies entrelacées : 1 échantillon sur `ecart`
        let r = Reechantillonneur(frequence: natif.sampleRate)
        reech = r
        silence = DetecteurSilence(frequence: natif.sampleRate)
        entree.installTap(onBus: 0, bufferSize: 1024, format: natif) { [weak self] brut, _ in
            guard let s = self, let voies = brut.floatChannelData else { return }
            let n = Int(brut.frameLength)
            if n == 0 { return }
            let src = voies[0]
            var crete: Float = 0
            for i in 0..<n { crete = max(crete, abs(src[i * ecart])) }
            s.mesurer(crete, n: n)
            let son = r.traiter(UnsafePointer(src), n: n, ecart: ecart)
            if !son.isEmpty { s.surSon?(son) }
        }
        moteur.prepare()
        do { try moteur.start() } catch {
            entree.removeTap(onBus: 0)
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
    }

    /// Coupe vraiment le micro (tap retiré, moteur audio arrêté) : plus aucun son n'est capté.
    public func arreter() {
        guard Thread.isMainThread else { DispatchQueue.main.async { self.arreter() }; return }     // jamais sync : l'app peut attendre l'arrêt du moteur sur le fil principal
        guard enMarche else { return }
        enMarche = false
        if let o = observateur { NotificationCenter.default.removeObserver(o) }
        observateur = nil
        moteur.inputNode.removeTap(onBus: 0)
        moteur.stop()
        niveauInstant = 0
        noter(probleme)
    }

    private func mesurer(_ crete: Float, n: Int) {
        niveauInstant = crete
        niveau = max(niveau * 0.98, crete)
        blocs += 1
        if blocs % 470 == 1 { DispatchQueue.main.async { self.noter(self.probleme) } }      // ~10 s à 48 kHz
        if silence.bloc(crete: crete, n: n) && !sansTraitement {
            DispatchQueue.main.async {
                self.sansTraitement = true
                self.probleme = "Le traitement vocal d'Apple ne rendait que du silence : micro utilisé sans lui."
                self.arreter()
                self.demarrer()
            }
        }
    }

    private func noter(_ souci: String?) {
        probleme = souci
        try? FileManager.default.createDirectory(at: dossier, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var d: [String: Any] = ["mode": "moteur", "en_marche": enMarche, "blocs": blocs, "niveau": Double(niveau),
                                "sans_traitement_vocal": sansTraitement, "echo_retire": essai("essai_sans_echo") == nil,
                                "heure": ISO8601DateFormatter().string(from: Date())]
        if let p = souci { d["probleme"] = p }
        if let data = try? JSONSerialization.data(withJSONObject: d) {
            try? data.write(to: dossier.appendingPathComponent("ecoute.json"), options: .atomic)
        }
    }
}
#endif
