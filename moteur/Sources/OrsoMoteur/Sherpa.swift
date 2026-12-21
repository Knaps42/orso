import Foundation
import CSherpa

/// Petites enveloppes Swift autour de l'API C de sherpa-onnx (la même bibliothèque que le moteur Python).
/// Tout se passe sur le Mac : aucun son ne sort.

/// Chaînes C gardées en vie le temps de créer un objet sherpa (il recopie la configuration).
final class ChainesC {
    private var gardees: [UnsafeMutablePointer<CChar>] = []
    func c(_ s: String) -> UnsafePointer<CChar> {
        let p = strdup(s)!
        gardees.append(p)
        return UnsafePointer(p)
    }
    deinit { gardees.forEach { free($0) } }
}

public enum ErreurVoix: Error, CustomStringConvertible {
    case modele(String)
    public var description: String {
        switch self { case .modele(let m): return "Modèle vocal introuvable ou illisible : \(m)" }
    }
}

/// Détecteur de parole Silero.
public final class DetecteurParole {
    let p: OpaquePointer
    public struct Segment { public let debut: Int; public let echantillons: [Float] }

    public init(modele: String, silenceFin: Float, dureeMax: Float, seuil: Float = 0.4) throws {
        guard FileManager.default.fileExists(atPath: modele) else { throw ErreurVoix.modele(modele) }
        let ch = ChainesC()
        var c = SherpaOnnxVadModelConfig()
        c.silero_vad.model = ch.c(modele)
        c.silero_vad.threshold = seuil
        c.silero_vad.min_silence_duration = silenceFin
        c.silero_vad.min_speech_duration = 0.1
        c.silero_vad.window_size = 512
        c.silero_vad.max_speech_duration = dureeMax
        c.sample_rate = 16000
        c.num_threads = 1
        c.provider = ch.c("cpu")
        guard let v = SherpaOnnxCreateVoiceActivityDetector(&c, 60) else { throw ErreurVoix.modele(modele) }
        p = v
    }
    deinit { SherpaOnnxDestroyVoiceActivityDetector(p) }

    public func accepter(_ x: [Float]) { x.withUnsafeBufferPointer { SherpaOnnxVoiceActivityDetectorAcceptWaveform(p, $0.baseAddress, Int32($0.count)) } }
    public var parleEnCe: Bool { SherpaOnnxVoiceActivityDetectorDetected(p) != 0 }
    public func vider() { SherpaOnnxVoiceActivityDetectorFlush(p) }
    public func reinitialiser() { SherpaOnnxVoiceActivityDetectorReset(p) }

    /// Segments de parole terminés depuis le dernier appel.
    public func segments() -> [Segment] {
        var r: [Segment] = []
        while SherpaOnnxVoiceActivityDetectorEmpty(p) == 0 {
            if let s = SherpaOnnxVoiceActivityDetectorFront(p) {
                let n = Int(s.pointee.n)
                r.append(Segment(debut: Int(s.pointee.start), echantillons: Array(UnsafeBufferPointer(start: s.pointee.samples, count: n))))
                SherpaOnnxDestroySpeechSegment(s)
            }
            SherpaOnnxVoiceActivityDetectorPop(p)
        }
        return r
    }
}

/// Reconnaissance Parakeet TDT v3 (NeMo transducer), hors ligne, phrase par phrase.
public final class Transcripteur {
    let p: OpaquePointer

    public init(dossier: String, fils: Int = 4) throws {
        let d = dossier.hasSuffix("/") ? dossier : dossier + "/"
        for f in ["encoder.int8.onnx", "decoder.int8.onnx", "joiner.int8.onnx", "tokens.txt"]
        where !FileManager.default.fileExists(atPath: d + f) { throw ErreurVoix.modele(d + f) }
        let ch = ChainesC()
        var c = SherpaOnnxOfflineRecognizerConfig()
        c.feat_config.sample_rate = 16000
        c.feat_config.feature_dim = 80
        c.model_config.transducer.encoder = ch.c(d + "encoder.int8.onnx")
        c.model_config.transducer.decoder = ch.c(d + "decoder.int8.onnx")
        c.model_config.transducer.joiner = ch.c(d + "joiner.int8.onnx")
        c.model_config.tokens = ch.c(d + "tokens.txt")
        c.model_config.num_threads = Int32(fils)
        c.model_config.provider = ch.c("cpu")
        c.model_config.model_type = ch.c("nemo_transducer")
        c.decoding_method = ch.c("greedy_search")
        guard let r = SherpaOnnxCreateOfflineRecognizer(&c) else { throw ErreurVoix.modele(d) }
        p = r
    }
    deinit { SherpaOnnxDestroyOfflineRecognizer(p) }

    /// Texte d'un morceau de son 16 kHz. Un peu de silence autour évite de perdre la première et la dernière syllabe.
    public func transcrire(_ x: [Float]) -> String {
        guard let s = SherpaOnnxCreateOfflineStream(p) else { return "" }
        defer { SherpaOnnxDestroyOfflineStream(s) }
        let blanc = [Float](repeating: 0, count: 3200)
        let tout = blanc + x + blanc
        tout.withUnsafeBufferPointer { SherpaOnnxAcceptWaveformOffline(s, 16000, $0.baseAddress, Int32($0.count)) }
        SherpaOnnxDecodeOfflineStream(p, s)
        guard let r = SherpaOnnxGetOfflineStreamResult(s) else { return "" }
        defer { SherpaOnnxDestroyOfflineRecognizerResult(r) }
        return r.pointee.text.map { String(cString: $0) }?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}

/// Empreinte vocale CAM++ : un vecteur normalisé ; la ressemblance de deux voix est leur produit scalaire.
public final class EmpreinteVocale {
    let p: OpaquePointer

    public init(modele: String) throws {
        guard FileManager.default.fileExists(atPath: modele) else { throw ErreurVoix.modele(modele) }
        let ch = ChainesC()
        var c = SherpaOnnxSpeakerEmbeddingExtractorConfig()
        c.model = ch.c(modele)
        c.num_threads = 2
        c.provider = ch.c("cpu")
        guard let e = SherpaOnnxCreateSpeakerEmbeddingExtractor(&c) else { throw ErreurVoix.modele(modele) }
        p = e
    }
    deinit { SherpaOnnxDestroySpeakerEmbeddingExtractor(p) }

    public func calculer(_ x: [Float]) -> [Float] {
        guard let s = SherpaOnnxSpeakerEmbeddingExtractorCreateStream(p) else { return [] }
        defer { SherpaOnnxDestroyOnlineStream(s) }
        x.withUnsafeBufferPointer { SherpaOnnxOnlineStreamAcceptWaveform(s, 16000, $0.baseAddress, Int32($0.count)) }
        SherpaOnnxOnlineStreamInputFinished(s)
        guard SherpaOnnxSpeakerEmbeddingExtractorIsReady(p, s) != 0,
              let v = SherpaOnnxSpeakerEmbeddingExtractorComputeEmbedding(p, s) else { return [] }
        defer { SherpaOnnxSpeakerEmbeddingExtractorDestroyEmbedding(v) }
        let n = Int(SherpaOnnxSpeakerEmbeddingExtractorDim(p))
        return normaliser(Array(UnsafeBufferPointer(start: v, count: n)))
    }
}

public func normaliser(_ v: [Float]) -> [Float] {
    let n = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
    return n > 0 ? v.map { $0 / n } : v
}

public func ressemblance(_ a: [Float], _ b: [Float]) -> Float {
    guard a.count == b.count, !a.isEmpty else { return 0 }
    return zip(a, b).reduce(0) { $0 + $1.0 * $1.1 }
}
