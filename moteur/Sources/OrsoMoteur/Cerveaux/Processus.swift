import Foundation
#if canImport(Glibc)
import Glibc
#endif

// Lancement des agents officiels en ligne de commande (Claude Code, Codex, Gemini CLI, Antigravity).
// Abstrait derrière `Lanceur` pour tester la construction des commandes et la lecture des flux sans
// lancer les vrais programmes.

/// Un processus lancé : sortie standard ligne à ligne, entrée standard en écriture.
public protocol ProcessusVivant: AnyObject, Sendable {
    var lignes: AsyncStream<String> { get }
    func ecrire(_ ligne: String) throws
    func fermerEntree()
    /// SIGINT (comme Ctrl-C).
    func interrompre()
    /// SIGTERM.
    func terminer()
    var enVie: Bool { get }
    /// Fin de la sortie d'erreur (2000 derniers caractères), pour les messages d'erreur (à caviarder).
    var erreurs: String { get }
    func attendre() async -> Int32
}

public struct CommandeLancee: Sendable, Equatable {
    public var executable: String
    public var arguments: [String]
    public var environnement: [String: String]
    public var dossier: String?
}

public protocol Lanceur: Sendable {
    func lancer(_ c: CommandeLancee) throws -> ProcessusVivant
}

extension Lanceur {
    /// Commande courte (état de connexion…) : sortie complète, code de retour, délai maximal.
    public func executer(_ c: CommandeLancee, entree: String? = nil, delai: TimeInterval = 15) async -> (code: Int32, sortie: String) {
        guard let p = try? lancer(c) else { return (-1, "") }
        if let e = entree { try? p.ecrire(e) }
        p.fermerEntree()
        let garde = Task { try? await Task.sleep(nanoseconds: UInt64(delai * 1e9)); p.terminer() }
        var s = ""
        for await l in p.lignes { s += l + "\n" }
        let code = await p.attendre()
        garde.cancel()
        return (code, s)
    }
}

/// Le vrai lanceur (Foundation.Process). Marche sur macOS et Linux.
public struct LanceurSysteme: Lanceur {
    public init() {}
    public func lancer(_ c: CommandeLancee) throws -> ProcessusVivant {
        try ProcessusSysteme(c)
    }
}

final class ProcessusSysteme: ProcessusVivant, @unchecked Sendable {
    let p = Process()
    let entree = Pipe(), sortie = Pipe(), sortieErreur = Pipe()
    let lignes: AsyncStream<String>
    private let verrou = NSLock()
    private var _erreurs = ""
    private var fin: Int32?
    private var attentes: [CheckedContinuation<Int32, Never>] = []

    init(_ c: CommandeLancee) throws {
        p.executableURL = URL(fileURLWithPath: c.executable)
        p.arguments = c.arguments
        p.environment = c.environnement
        if let d = c.dossier { p.currentDirectoryURL = URL(fileURLWithPath: d) }
        p.standardInput = entree
        p.standardOutput = sortie
        p.standardError = sortieErreur
        var cont: AsyncStream<String>.Continuation!
        lignes = AsyncStream(bufferingPolicy: .unbounded) { cont = $0 }
        let flux = cont!
        p.terminationHandler = { [weak self] proc in self?.termine(proc.terminationStatus) }
        try Self.lancerSansMasque(p)
        let lecteur = sortie.fileHandleForReading
        Thread.detachNewThread {
            var tampon = Data()
            while true {
                let d = lecteur.availableData
                if d.isEmpty { break }
                tampon.append(d)
                while let i = tampon.firstIndex(of: 0x0A) {
                    let ligne = tampon[tampon.startIndex..<i]
                    tampon.removeSubrange(tampon.startIndex...i)
                    flux.yield(String(decoding: ligne, as: UTF8.self))
                }
            }
            if !tampon.isEmpty { flux.yield(String(decoding: tampon, as: UTF8.self)) }
            flux.finish()
        }
        #if os(Linux)
        // Sur Linux (XCTest notamment), le terminationHandler de Process n'est pas toujours appelé :
        // on attend la fin du processus nous-mêmes.
        let pid = p.processIdentifier
        let proc = p
        Thread.detachNewThread { [weak self] in
            var st: Int32 = 0
            let r = waitpid(pid, &st, 0)
            let code: Int32
            if r == pid { code = (st & 0x7f) == 0 ? (st >> 8) & 0xff : 128 + (st & 0x7f) }
            else { while proc.isRunning { usleep(20_000) }; code = proc.terminationStatus }
            self?.termine(code)
        }
        #endif
        let lecteurErreurs = sortieErreur.fileHandleForReading
        Thread.detachNewThread { [weak self] in
            while true {
                let d = lecteurErreurs.availableData
                if d.isEmpty { break }
                self?.ajouterErreur(String(decoding: d, as: UTF8.self))
            }
        }
    }

    /// Le processus enfant hérite du masque de signaux du fil qui le lance ; les fils de Swift Concurrency
    /// bloquent la plupart des signaux (constaté sur Linux : SIGINT et SIGTERM bloqués chez l'enfant, qui ne
    /// s'arrête plus). On lance donc depuis un fil dédié au masque vide.
    static func lancerSansMasque(_ p: Process) throws {
        final class Resultat: @unchecked Sendable { var erreur: Error? }
        let res = Resultat()
        let fait = DispatchSemaphore(value: 0)
        let fil = Thread {
            var vide = sigset_t()
            sigemptyset(&vide)
            pthread_sigmask(SIG_SETMASK, &vide, nil)
            do { try p.run() } catch { res.erreur = error }
            fait.signal()
        }
        fil.start()
        fait.wait()
        if let e = res.erreur { throw e }
    }

    private func ajouterErreur(_ s: String) {
        verrou.lock(); _erreurs = String((_erreurs + s).suffix(2000)); verrou.unlock()
    }
    private func termine(_ code: Int32) {
        verrou.lock()
        if fin != nil { verrou.unlock(); return }
        fin = code; let a = attentes; attentes = []; verrou.unlock()
        a.forEach { $0.resume(returning: code) }
    }

    var erreurs: String { verrou.lock(); defer { verrou.unlock() }; return _erreurs }
    var enVie: Bool { verrou.lock(); defer { verrou.unlock() }; return fin == nil }

    func ecrire(_ ligne: String) throws {
        guard enVie else { throw ErreurCerveau(.indisponible, "le processus s'est arrêté") }
        try entree.fileHandleForWriting.write(contentsOf: Data((ligne + "\n").utf8))
    }
    func fermerEntree() { try? entree.fileHandleForWriting.close() }
    func interrompre() { if enVie { p.interrupt() } }
    func terminer() { if enVie { p.terminate() } }

    func attendre() async -> Int32 {
        await withCheckedContinuation { c in
            verrou.lock()
            if let f = fin { verrou.unlock(); c.resume(returning: f) } else { attentes.append(c); verrou.unlock() }
        }
    }
}

/// Environnement propre pour un agent officiel : sans aucune clé ni jeton hérité (les agents utilisent
/// le compte de l'utilisateur, géré par eux-mêmes), avec le PATH utile et la langue.
func environnementPropre(_ base: [String: String] = ProcessInfo.processInfo.environment,
                         retirer prefixes: [String]) -> [String: String] {
    let toujours = ["ANTHROPIC_", "CLAUDE_CODE_", "CLAUDECODE", "OPENAI_", "CODEX_API_KEY", "GEMINI_API_KEY", "GOOGLE_API_KEY",
                    "GOOGLE_APPLICATION_CREDENTIALS", "XAI_", "MISTRAL_", "GROQ_", "DEEPSEEK_", "OPENROUTER_", "AWS_", "AZURE_",
                    "GITHUB_TOKEN", "GH_TOKEN", "HF_TOKEN", "ORSO_"]
    var env: [String: String] = [:]
    for (k, v) in base where !(toujours + prefixes).contains(where: { k.hasPrefix($0) }) { env[k] = v }
    let maison = env["HOME"] ?? NSHomeDirectory()
    let utiles = dossiersOutils(maison: maison) + ["/bin", "/usr/sbin", "/sbin"]
    var chemin = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        .filter { d in !DOSSIERS_ETRANGERS.contains { (d + "/").hasPrefix($0) } }
    for u in utiles where !chemin.contains(u) { chemin.append(u) }
    env["PATH"] = chemin.joined(separator: ":")
    return env
}
