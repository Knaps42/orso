#if canImport(AVFoundation) && os(macOS)
import AVFoundation
import Foundation

/// Haut-parleurs du Mac : morceaux mis en file sur un AVAudioPlayerNode (lecture sans trou entre les
/// phrases), coupure immédiate. Le moteur audio s'arrête après 10 s de silence.
public final class SortieSonMac: SortieSon, @unchecked Sendable {
    private let moteur = AVAudioEngine()
    private let lecteur = AVAudioPlayerNode()
    private var format: AVAudioFormat?
    private let v = NSLock()
    private var enFile = 0
    private var generation = 0
    private let q = DispatchQueue(label: "orso.sortie.son")

    public init() { moteur.attach(lecteur) }

    /// Moteur prêt pour cette fréquence (dans `q`).
    private func preparer(_ frequence: Int) -> AVAudioFormat? {
        if let f = format, Int(f.sampleRate) == frequence, moteur.isRunning { return f }
        guard let f = AVAudioFormat(standardFormatWithSampleRate: Double(frequence), channels: 1) else { return nil }
        if format == nil || Int(format!.sampleRate) != frequence {
            if moteur.isRunning { moteur.stop() }
            moteur.disconnectNodeOutput(lecteur)
            moteur.connect(lecteur, to: moteur.mainMixerNode, format: f)
            format = f
        }
        moteur.prepare()
        do { try moteur.start() } catch {
            NSLog("Orso : sortie son indisponible (\(error.localizedDescription))")
            return nil
        }
        return f
    }

    public func jouer(_ e: [Float], frequence: Int) {
        guard !e.isEmpty else { return }
        let g = v.withLock { generation }
        q.async { [self] in
            guard v.withLock({ generation == g }), let f = preparer(frequence),
                  let b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(e.count)),
                  let voie = b.floatChannelData?[0] else { return }
            b.frameLength = AVAudioFrameCount(e.count)
            e.withUnsafeBufferPointer { voie.update(from: $0.baseAddress!, count: e.count) }
            v.withLock { enFile += 1 }
            lecteur.scheduleBuffer(b, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                guard let self else { return }
                let vide: Bool = self.v.withLock {
                    if self.generation == g { self.enFile = max(0, self.enFile - 1) }
                    return self.enFile == 0
                }
                if vide { self.mettreEnVeille(apres: g) }
            }
            if !lecteur.isPlaying { lecteur.play() }
        }
    }

    private func mettreEnVeille(apres g: Int) {
        q.asyncAfter(deadline: .now() + 10) { [self] in
            guard v.withLock({ enFile == 0 }), moteur.isRunning else { return }
            lecteur.stop()
            moteur.stop()
        }
    }

    public func arreter() {
        v.withLock { generation += 1; enFile = 0 }
        lecteur.stop()                // tout de suite, sans attendre la file : coupe le son et vide ce qui était prévu
    }

    public var joue: Bool { v.withLock { enFile > 0 } }
}

extension VoixMac: Parole {}

/// La voix d'Orso : Piper UPMC (celle choisie par l'utilisateur) dès que le modèle et espeak-ng sont
/// là ; sinon la voix du Mac (AVSpeech), sans erreur. `~/.pilote-mac/voix_moteur.txt` = « mac » force
/// la voix du Mac. Tout reste sur le Mac.
public final class VoixOrso: Parole, @unchecked Sendable {
    public let mac: VoixMac
    private let dossier: URL
    private let modeles: () -> URL?
    private let espeak: URL?
    private let v = NSLock()
    private var piper: VoixPiper?
    private var dernierEssai = Date.distantPast
    private let sortie = SortieSonMac()
    private let chargement = DispatchQueue(label: "orso.voix.chargement")
    /// Appelé avec le dossier du modèle quand ses fichiers sont là mais ne s'ouvrent pas (modèle abîmé) :
    /// l'appelant l'efface et le retélécharge ; d'ici là, la voix du Mac répond.
    public var reparer: (@Sendable (URL) -> Void)?

    /// `modeles` : dossier du modèle Piper s'il est installé. `espeak` : dossier contenant `espeak-ng`
    /// et `espeak-ng-data` (Contents/Resources/espeak dans l'app).
    public init(dossier: URL, modeles: @escaping () -> URL?, espeak: URL? = VoixOrso.espeakLivre()) {
        self.dossier = dossier
        self.modeles = modeles
        self.espeak = espeak
        mac = VoixMac(dossier: dossier)
    }

    public static func espeakLivre() -> URL? {
        if let e = ProcessInfo.processInfo.environment["ORSO_ESPEAK"] { return URL(fileURLWithPath: e) }
        return Bundle.main.resourceURL?.appendingPathComponent("espeak", isDirectory: true)
    }

    private var macForcee: Bool {
        (try? String(contentsOf: dossier.appendingPathComponent("voix_moteur.txt"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "mac"
    }

    /// Charge Piper en arrière-plan (le modèle met ~1 s à s'ouvrir) : la première réponse n'attend pas.
    public func prechauffer() {
        chargement.async { [self] in _ = chargerPiper(force: true) }
    }

    private func chargerPiper(force: Bool = false) -> VoixPiper? {
        if let p = v.withLock({ piper }) { return p }
        guard force || v.withLock({ Date().timeIntervalSince(dernierEssai) > 30 }) else { return nil }
        v.withLock { dernierEssai = Date() }
        guard let m = modeles(), let e = espeak else { return nil }
        let reparer = self.reparer
        guard let p = VoixPiper.charger(modele: m, espeak: e, sortie: sortie, secours: mac,
                                        modeleAbime: { reparer?(m) }) else { return nil }
        v.withLock { piper = p }
        NSLog("Orso : voix Piper UPMC prête")
        return p
    }

    /// La voix qui parle maintenant (Piper si possible).
    private func active() -> Parole {
        if macForcee { return mac }
        // pas de chargement dans le fil de l'appelant : en attendant, la voix du Mac répond
        if let p = v.withLock({ piper }) { return p }
        chargement.async { [self] in _ = chargerPiper() }
        return mac
    }

    public var nom: String { v.withLock { piper } != nil && !macForcee ? "Piper UPMC" : (mac.nom ?? "voix du Mac") }

    public func direPhrases(_ phrases: [String]) {
        let a = active()
        if a !== mac { mac.taire() } else { v.withLock { piper }?.taire() }
        if a === mac {
            mac.direPhrases(phrases.map { texteAPrononcer($0) }.filter { lisible($0) })
        } else {
            a.direPhrases(phrases)
        }
    }

    public func dire(_ texte: String) { direPhrases([texte]) }

    public func taire() {
        v.withLock { piper }?.taire()
        mac.taire()
    }

    /// L'utilisateur parle : Orso se tait, sauf si le micro n'a entendu qu'Orso lui-même.
    public func interrompre(par entendu: String) {
        guard parle else { return }
        if let p = v.withLock({ piper }), p.estEcho(entendu) { return }
        taire()
    }

    public var parle: Bool { (v.withLock { piper }?.parle ?? false) || mac.parle }
}
#endif
