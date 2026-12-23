import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Ce que le poste permet (port de app/capacites.py, complété) : puce, macOS, mémoire, Apple Intelligence,
/// Ollama, agents en ligne de commande. La disponibilité réelle d'Apple Intelligence vient de
/// FoundationModels lui-même, jamais d'une déduction matérielle.
public struct CapacitesPoste: Sendable, Equatable {
    public var systeme: String                  // « macOS », « Linux »
    public var versionSysteme: String           // « 26.1.0 »
    public var architecture: String             // « arm64 », « x86_64 »
    public var puceApple: Bool                  // vraie puce Apple, même sous Rosetta
    public var rosetta: Bool
    public var macIntel: Bool
    public var memoireGo: Int
    public var appleIntelligence: Bool
    public var raisonAppleIntelligence: String
    public var ollama: Bool                     // serveur Ollama joignable sur 127.0.0.1:11434
    public var ollamaInstalle: Bool
    /// Agents en ligne de commande installés : nom → chemin.
    public var agents: [String: String]
    public var notes: [String]

    /// Taille de modèle local raisonnable pour cette mémoire (indication pour le choix d'un modèle Ollama).
    public var modeleLocalConseille: String {
        switch memoireGo {
        case ..<9: return "un modèle de 3 à 4 milliards de paramètres (ex. qwen2.5:3b)"
        case ..<17: return "un modèle de 7 à 8 milliards de paramètres (ex. qwen2.5:7b)"
        case ..<33: return "un modèle de 14 milliards de paramètres au plus"
        default: return "un modèle de 32 milliards de paramètres au plus"
        }
    }
}

public enum DetectionCapacites {
    public static let AGENTS = ["claude", "codex", "gemini", "agy", "vibe", "grok", "qwen", "copilot", "ollama"]

    public static func detecter(transport: TransportHTTP = TransportURLSession(delai: 2),
                                environnement: [String: String] = ProcessInfo.processInfo.environment,
                                existe: @escaping (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) async -> CapacitesPoste {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        let version = "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
        #if os(macOS)
        let systeme = "macOS"
        #elseif os(Linux)
        let systeme = "Linux"
        #else
        let systeme = "autre"
        #endif
        let arch = architectureMachine()
        let rosetta = sysctlEntier("sysctl.proc_translated") == 1
        let puce = systeme == "macOS" && (arch == "arm64" || sysctlEntier("hw.optional.arm64") == 1)
        let intel = systeme == "macOS" && !puce
        let ia = CerveauApple.disponibilite()
        var agents: [String: String] = [:]
        for a in AGENTS { if let c = trouverExecutable(a, environnement: environnement, existe: existe) { agents[a] = c } }
        var ollama = false
        if let f = try? await transport.envoyer(RequeteAPI(url: URL(string: "http://127.0.0.1:11434/api/version")!, methode: "GET")) {
            ollama = f.statut == 200
            _ = try? await f.corps()
        }
        var notes: [String] = []
        if intel {
            notes.append("Mac Intel : Apple Intelligence et le modèle d'Apple ne sont pas disponibles.")
            notes.append("Pour rester en local : Ollama, si la mémoire le permet.")
        }
        if rosetta { notes.append("Orso tourne sous Rosetta : la puce est bien une puce Apple.") }
        if puce && !ia.ok { notes.append(ia.raison) }
        if !ollama { notes.append(agents["ollama"] != nil ? "Ollama est installé mais ne tourne pas (lance l'appli Ollama)." : "Ollama n'est pas installé (ollama.com) : aucune IA locale hors Apple.") }
        let memoire = Int(ProcessInfo.processInfo.physicalMemory / 1_073_741_824)
        return CapacitesPoste(systeme: systeme, versionSysteme: version, architecture: arch, puceApple: puce, rosetta: rosetta,
                              macIntel: intel, memoireGo: memoire, appleIntelligence: ia.ok, raisonAppleIntelligence: ia.raison,
                              ollama: ollama, ollamaInstalle: agents["ollama"] != nil || ollama,
                              agents: agents.filter { $0.key != "ollama" }, notes: notes)
    }

    static func architectureMachine() -> String {
        var u = utsname()
        uname(&u)
        var m = u.machine
        let taille = MemoryLayout.size(ofValue: m)
        return withUnsafePointer(to: &m) { p in
            p.withMemoryRebound(to: CChar.self, capacity: taille) { String(cString: $0) }
        }
    }

    static func sysctlEntier(_ nom: String) -> Int32? {
        #if canImport(Darwin)
        var v: Int32 = 0
        var t = MemoryLayout<Int32>.size
        return sysctlbyname(nom, &v, &t, nil, 0) == 0 ? v : nil
        #else
        return nil
        #endif
    }
}
