import Foundation
import CSherpa

/// Synthèse VITS (Piper) par l'API C de sherpa-onnx 2.0.4, à partir de phonèmes déjà calculés.
/// Tout se passe sur le Mac. Un seul appel à la fois (l'objet sherpa n'est pas fait pour plusieurs fils).
public final class SynthesePiper: @unchecked Sendable {
    let p: OpaquePointer
    public let frequence: Int
    public let locuteur: Int32
    private let verrou = NSLock()

    /// `dossier` : modèle Piper sherpa (…/vits-piper-fr_FR-upmc-medium : .onnx, .onnx.json, tokens.txt).
    public init(dossier: URL, locuteur: Int32 = 0, fils: Int = 2) throws {
        let fm = FileManager.default
        let onnx = (try? fm.contentsOfDirectory(atPath: dossier.path))?.first { $0.hasSuffix(".onnx") }
        guard let onnx, fm.fileExists(atPath: dossier.appendingPathComponent("tokens.txt").path) else {
            throw ErreurVoix.modele(dossier.lastPathComponent)
        }
        // réglages d'inférence du modèle (.onnx.json), sinon ceux de Piper
        var bruit: Float = 0.667, bruitDuree: Float = 0.8, longueur: Float = 1
        if let d = try? Data(contentsOf: dossier.appendingPathComponent(onnx + ".json")),
           let j = try? ValeurJSON.analyser(d), let inf = j["inference"] {
            bruit = Float(inf["noise_scale"]?.reel ?? 0.667)
            bruitDuree = Float(inf["noise_w"]?.reel ?? 0.8)
            longueur = Float(inf["length_scale"]?.reel ?? 1)
        }
        let ch = ChainesC()
        var c = SherpaOnnxOfflineTtsConfig()
        c.model.vits.model = ch.c(dossier.appendingPathComponent(onnx).path)
        c.model.vits.tokens = ch.c(dossier.appendingPathComponent("tokens.txt").path)
        c.model.vits.noise_scale = bruit
        c.model.vits.noise_scale_w = bruitDuree
        c.model.vits.length_scale = longueur
        c.model.num_threads = Int32(fils)
        c.model.provider = ch.c("cpu")
        c.max_num_sentences = 1
        c.silence_scale = 0.2
        guard let t = SherpaOnnxCreateOfflineTts(&c) else { throw ErreurVoix.modele(onnx) }
        p = t
        frequence = Int(SherpaOnnxOfflineTtsSampleRate(t))
        self.locuteur = min(max(0, locuteur), max(0, SherpaOnnxOfflineTtsNumSpeakers(t) - 1))
    }
    deinit { SherpaOnnxDestroyOfflineTts(p) }

    final class Annulation { let annule: () -> Bool; init(_ a: @escaping () -> Bool) { annule = a } }

    /// Son d'une phrase (codes Unicode des phonèmes), échantillons de -1 à 1. Vide si annulé ou en erreur.
    public func synthetiser(_ phonemes: [Int32], vitesse: Float = 1, annule: @escaping () -> Bool = { false }) -> [Float] {
        guard !phonemes.isEmpty, !annule() else { return [] }
        verrou.lock(); defer { verrou.unlock() }
        let boite = Annulation(annule)
        var lens: [Int32] = [Int32(phonemes.count)]
        return phonemes.withUnsafeBufferPointer { cp in
            lens.withUnsafeMutableBufferPointer { lp in
                var g = SherpaOnnxGenerationConfig()
                g.sid = locuteur
                g.speed = vitesse
                g.silence_scale = 0.2
                g.phoneme_codepoints = cp.baseAddress
                g.phoneme_codepoints_lens = UnsafePointer(lp.baseAddress)
                g.phoneme_codepoints_num_sentences = 1
                let arg = Unmanaged.passUnretained(boite).toOpaque()
                let rappel: SherpaOnnxGeneratedAudioProgressCallbackWithArg = { _, _, _, a in
                    guard let a else { return 1 }
                    return Unmanaged<Annulation>.fromOpaque(a).takeUnretainedValue().annule() ? 0 : 1
                }
                guard let son = SherpaOnnxOfflineTtsGenerateWithConfig(p, "", &g, rappel, arg) else { return [] }
                defer { SherpaOnnxDestroyOfflineTtsGeneratedAudio(son) }
                if annule() || son.pointee.n <= 0 { return [] }
                return Array(UnsafeBufferPointer(start: son.pointee.samples, count: Int(son.pointee.n)))
            }
        }
    }
}

/// Rééchantillonnage (sinus cardinal fenêtré), par exemple 22 050 → 16 000 Hz pour la reconnaissance.
public func reechantillonner(_ x: [Float], de f1: Int, vers f2: Int) -> [Float] {
    guard f1 != f2, !x.isEmpty else { return x }
    let r = Double(f2) / Double(f1)
    let n = Int(Double(x.count) * r)
    let coupure = min(1, r) * 0.95, demi = 16
    var y = [Float](repeating: 0, count: n)
    for i in 0..<n {
        let t = Double(i) / r
        let c = Int(t)
        var s = 0.0
        for k in (c - demi + 1)...(c + demi) where k >= 0 && k < x.count {
            let d = t - Double(k)
            let sinc = d == 0 ? 1 : sin(Double.pi * d * coupure) / (Double.pi * d * coupure)
            let fenetre = 0.5 + 0.5 * cos(Double.pi * d / Double(demi))
            s += Double(x[k]) * coupure * sinc * fenetre
        }
        y[i] = Float(s)
    }
    return y
}
