#if os(macOS)
import AVFoundation
import Foundation

/// La voix d'Orso sur le Mac (port de VoyantMac.dire / choisir / taire de pilote_mac.py, qui passait
/// par `say`). Synthèse locale d'Apple (AVSpeechSynthesizer) : rien ne quitte le Mac.
/// Voix françaises installées, les plus naturelles d'abord (Premium, puis Améliorée, puis Thomas,
/// Audrey, Amélie) ; « change de voix » passe à la suivante ou à celle nommée. Le choix est gardé
/// dans `dossier/voix.txt` (identifiant de la voix).
public final class VoixMac: NSObject, @unchecked Sendable {
    private let synthese = AVSpeechSynthesizer()
    private let dossier: URL
    private let verrou = NSLock()
    public private(set) var voix: [VoixDispo] = []
    private var actuelle: Int?

    public init(dossier: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".pilote-mac")) {
        self.dossier = dossier
        super.init()
        recharger()
    }

    /// Relit les voix installées (l'utilisateur peut en télécharger dans Réglages > Accessibilité > Contenu énoncé).
    public func recharger() {
        let fr = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == "fr-FR" }.map { v -> VoixDispo in
            let q: Int
            if #available(macOS 13.0, *), v.quality == .premium { q = 3 }
            else if v.quality == .enhanced { q = 2 }
            else { q = 1 }
            return VoixDispo(nom: v.name, identifiant: v.identifier, qualite: q)
        }
        let triees = trierVoix(fr)
        let choisie = (try? String(contentsOf: dossier.appendingPathComponent("voix.txt"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        verrou.lock()
        voix = triees
        actuelle = triees.firstIndex { $0.identifiant == choisie || $0.nom == choisie } ?? (triees.isEmpty ? nil : 0)
        verrou.unlock()
    }

    /// Nom de la voix actuelle.
    public var nom: String? {
        verrou.lock(); defer { verrou.unlock() }
        return actuelle.map { voix[$0].nom }
    }

    /// Change la voix : « Audrey », « Thomas », « féminine », « masculine », ou la suivante. Renvoie son nom.
    @discardableResult
    public func choisir(_ mot: String = "") -> String? {
        verrou.lock()
        guard let i = choisirVoix(mot, parmi: voix, actuelle: actuelle) else { verrou.unlock(); return nil }
        actuelle = i
        let v = voix[i]
        verrou.unlock()
        try? FileManager.default.createDirectory(at: dossier, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? v.identifiant.write(to: dossier.appendingPathComponent("voix.txt"), atomically: true, encoding: .utf8)
        return v.nom
    }

    /// Dit un texte (coupe ce qui était en cours). Les signes de mise en forme ne sont pas lus.
    public func dire(_ texte: String) {
        let propre = String(Motif(#"[*_`#>\[\]]"#).remplacer(texte, par: "").prefix(600))
        guard !propre.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let id: String? = { verrou.lock(); defer { verrou.unlock() }; return actuelle.map { voix[$0].identifiant } }()
        DispatchQueue.main.async { [synthese] in
            if synthese.isSpeaking { synthese.stopSpeaking(at: .immediate) }
            let u = AVSpeechUtterance(string: propre)
            u.voice = id.flatMap { AVSpeechSynthesisVoice(identifier: $0) } ?? AVSpeechSynthesisVoice(language: "fr-FR")
            synthese.speak(u)
        }
    }

    /// Dit des phrases à la suite, une par énoncé (intonation naturelle, sans hacher) ; coupe ce qui était en cours.
    public func direPhrases(_ phrases: [String]) {
        let liste = phrases.map { String($0.prefix(600)) }.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !liste.isEmpty else { return }
        let id: String? = { verrou.lock(); defer { verrou.unlock() }; return actuelle.map { voix[$0].identifiant } }()
        DispatchQueue.main.async { [synthese] in
            if synthese.isSpeaking { synthese.stopSpeaking(at: .immediate) }
            for p in liste {
                let u = AVSpeechUtterance(string: p)
                u.voice = id.flatMap { AVSpeechSynthesisVoice(identifier: $0) } ?? AVSpeechSynthesisVoice(language: "fr-FR")
                u.postUtteranceDelay = 0.12
                synthese.speak(u)
            }
        }
    }

    public func taire() {
        DispatchQueue.main.async { [synthese] in
            if synthese.isSpeaking { synthese.stopSpeaking(at: .immediate) }
        }
    }

    public var parle: Bool { synthese.isSpeaking }
}
#endif
