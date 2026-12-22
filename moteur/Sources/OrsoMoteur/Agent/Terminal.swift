import Foundation

// Outil `terminal` : une commande shell, avec accord AVANT tout ce qui supprime, écrase, installe,
// utilise sudo, change des réglages système ou publie. Les commandes qui lisent des secrets sont refusées :
// un secret n'entre jamais dans le contexte d'un cerveau. La sortie est limitée et caviardée ; la politique
// (D2) est appliquée par le Pilote avant qu'elle parte vers un cerveau distant.
// L'exécution réelle est derrière `ExecuteurCommandes` (testable sans lancer de processus).

public struct ResultatCommande: Sendable, Equatable {
    public var code: Int32
    public var sortie: String
    public var depasse: Bool            // délai dépassé : processus arrêté
    public init(code: Int32, sortie: String, depasse: Bool = false) { self.code = code; self.sortie = sortie; self.depasse = depasse }
}

public protocol ExecuteurCommandes: AnyObject, Sendable {
    func executer(_ commande: String, dossier: URL, delai: TimeInterval) async throws -> ResultatCommande
}

public enum Terminal {
    public static let DELAI_DEFAUT: TimeInterval = 30
    public static let DELAI_MAX: TimeInterval = 120
    public static let SORTIE_MAX = 8000

    /// (motif, raison) : la première qui correspond impose un accord.
    static let RISQUES: [(Motif, String)] = [
        (Motif(#"(?:^|[;&|(`]|\$\(|\s)(?:sudo|doas|su)(?:\s|$)"#), "utilise les droits administrateur (sudo)"),
        (Motif(#"(?:^|[;&|(`\s])(?:rm|rmdir|unlink|shred|srm|trash)(?:\s|$)"#), "supprime des fichiers"),
        (Motif(#"\bfind\b[^;&|]*\s-(?:delete|exec\s+rm)\b"#), "supprime des fichiers"),
        (Motif(#"\bgit\s+(?:clean|reset\s+--hard|checkout\s+--|restore|branch\s+-D|stash\s+(?:drop|clear)|push\s+[^;&|]*--force|filter-branch)"#), "efface du travail Git"),
        (Motif(#"\b(?:diskutil\s+(?:erase\w*|zero\w*|partition\w*|reformat|apfs\s+delete\w*)|mkfs\S*|newfs\S*|tmutil\s+delete)\b"#), "efface un disque ou des sauvegardes"),
        (Motif(#"(?:^|[;&|(`\s])(?:dd|truncate)(?:\s|$)"#), "écrase des données"),
        (Motif(#"(?:^|[;&|(`\s])(?:mv|cp|rsync|ditto|ln|tee)(?:\s|$)"#), "déplace, copie ou écrase des fichiers"),
        (Motif(#"\bsed\b[^;&|]*\s-i"#), "modifie des fichiers sur place"),
        (Motif(#">{1,2}\s*(?!&)(?!/dev/null\b)[^\s|;&<>]"#), "écrit dans un fichier (peut l'écraser)"),
        (Motif(#"\b(?:brew|port)\s+(?:install|reinstall|upgrade|uninstall|remove|rm|tap|untap|link|unlink|cleanup|services|bundle)\b"#), "installe ou désinstalle un logiciel"),
        (Motif(#"\bpip[0-9.]*\s+(?:install|uninstall|download)\b|\bpython[0-9.]*\s+-m\s+pip\s+(?:install|uninstall)\b|\bpipx\s+(?:install|uninstall|upgrade)\b"#), "installe ou désinstalle un paquet Python"),
        (Motif(#"\b(?:npm|pnpm|yarn)\s+(?:i|install|add|uninstall|remove|rm|update|upgrade|link)\b[^;&|]*(?:\s-g\b|--global\b)|\b(?:npm|pnpm)\s+(?:-g|--global)\s+(?:i|install|add)\b|\byarn\s+global\s+add\b"#), "installe un paquet global (npm -g)"),
        (Motif(#"\b(?:npm|pnpm|yarn|bun)\s+(?:i|install|add|ci|uninstall|remove)\b"#), "installe des paquets"),
        (Motif(#"\b(?:gem|cargo|go|conda|mamba|mas|uv\s+tool|npx|bunx)\s+(?:install|uninstall|add)\b|\bapt(?:-get)?\s+(?:install|remove|purge)\b|\bsoftwareupdate\s+(?:-i|--install|-a)\b|\binstaller\s+-pkg\b"#), "installe un logiciel"),
        (Motif(#"\b(?:curl|wget)\b[^;&]*\|\s*(?:sudo\s+)?(?:ba|z|da|k)?sh\b"#), "exécute un script téléchargé"),
        (Motif(#"\bxattr\s+-[a-z]*[dc]"#), "retire une protection de sécurité de macOS"),
        (Motif(#"\bdefaults\s+(?:write|delete|import|rename)\b|\b(?:launchctl|systemsetup|networksetup|pmset|csrutil|spctl|nvram|tccutil|dscl|fdesetup|sysadminctl|kextload|kextunload|kmutil|profiles|bless)\b|\bscutil\s+--set\b"#), "change un réglage système"),
        (Motif(#"\bsecurity\s+(?:add|delete|set|import|unlock|create|remove|authorizationdb)"#), "change le trousseau ou la sécurité"),
        (Motif(#"(?:^|[;&|(`\s])(?:chmod|chown|chgrp|chflags|crontab|shutdown|reboot|halt|killall|pkill|kill|osascript|open\s+-a\s+Terminal)(?:\s|$)"#), "change des droits, des processus ou le système"),
        (Motif(#"\bgit\s+(?:push|send-email|remote\s+(?:add|set-url))\b"#), "publie sur un serveur (git push)"),
        (Motif(#"\bgh\s+(?:pr\s+(?:create|merge|close|comment|edit|review|ready)|issue\s+(?:create|close|comment|edit|delete)|release\s+(?:create|delete|upload|edit)|repo\s+(?:create|delete|edit|fork|rename|archive)|gist\s+create|workflow\s+(?:run|enable|disable)|run\s+(?:rerun|cancel|delete)|secret|variable|api\b[^;&|]*(?:-X\s*|--method\s+)(?:POST|PUT|PATCH|DELETE))"#), "publie ou modifie sur GitHub"),
        (Motif(#"\b(?:npm|yarn|pnpm|cargo|twine|poetry|gem|docker)\s+(?:publish|push)\b|\bpod\s+trunk\s+push\b"#), "publie un paquet"),
        (Motif(#"\bcurl\b[^;&|]*(?:\s-X\s*(?:POST|PUT|PATCH|DELETE)|--request\s+(?:POST|PUT|PATCH|DELETE)|\s-d\b|\s--data|\s-F\b|\s--form|\s-T\b|\s--upload-file|\s--json)"#), "envoie des données sur Internet (requête d'écriture)"),
        (Motif(#"\bwget\b[^;&|]*--(?:post|method)|\bhttp\s+(?:POST|PUT|PATCH|DELETE)\b"#), "envoie des données sur Internet (requête d'écriture)"),
        (Motif(#"(?:^|[;&|(`\s])(?:scp|sftp|ftp|ssh|nc|netcat|telnet)(?:\s|$)"#), "se connecte à une autre machine"),
        (Motif(#"(?:^|[;&|(`\s])(?:eval|exec|source|xargs)(?:\s|$)|\b(?:ba|z|da|k)?sh\s+-c\b|\b(?:python[0-9.]*|perl|ruby|node|osascript|swift)\s+-[ce]\b"#), "exécute du code construit à la volée"),
    ]

    /// Lecture de secrets : refusée, quel que soit le cerveau (un secret n'entre jamais dans un contexte d'IA).
    static let SECRETS = Motif(#"\bsecurity\s+(?:find-(?:generic|internet)-password|dump-keychain|export|find-certificate\s+[^;&|]*-p)|"#
        + #"\.ssh/|\bid_(?:rsa|ed25519|ecdsa|dsa)\b|(?:^|[\s/'"=])\.env(?:\.\w+)?\b|\.aws/credentials|\.netrc\b|\.npmrc\b|\.pypirc\b|"#
        + #"Keychains/|\.gnupg/|\.config/gh/hosts|\bgh\s+auth\s+token\b|(?:^|[;&|]\s*)(?:env|printenv|export\s+-p|set)\s*(?:$|[;&|])|\bprintenv\b"#)

    /// Raison de demander l'accord, ou nil si la commande se contente de lire.
    public static func risque(_ commande: String) -> String? {
        let c = commande.replacingOccurrences(of: "\n", with: " ; ")
        return RISQUES.first { $0.0.trouve(c) }?.1
    }

    public static func litUnSecret(_ commande: String) -> Bool { SECRETS.trouve(commande) }

    /// Sortie limitée (début et fin gardés), puis caviardée.
    public static func preparerSortie(_ s: String, maxi: Int = SORTIE_MAX) -> String {
        var t = s
        if t.count > maxi {
            let debut = t.prefix(maxi * 2 / 3), fin = t.suffix(maxi / 3)
            t = debut + "\n(… \(t.count - maxi) caractères coupés …)\n" + fin
        }
        return caviarder(t)
    }
}

/// Exécution réelle par /bin/zsh (Mac) ou /bin/sh. Entrée fermée ; sortie et erreurs mêlées ; arrêt au délai.
public final class ExecuteurProcessus: ExecuteurCommandes, @unchecked Sendable {
    public init() {}

    public func executer(_ commande: String, dossier: URL, delai: TimeInterval) async throws -> ResultatCommande {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: FileManager.default.isExecutableFile(atPath: "/bin/zsh") ? "/bin/zsh" : "/bin/sh")
        p.arguments = ["-c", commande]
        p.currentDirectoryURL = dossier
        var env = ProcessInfo.processInfo.environment
        for k in env.keys where k.hasPrefix("ANTHROPIC_") || k.hasPrefix("CLAUDE_CODE") || k.hasPrefix("OPENAI_") || k.hasPrefix("GEMINI_") {
            env.removeValue(forKey: k)          // les clés d'Orso ne sont pas celles des commandes
        }
        p.environment = env
        let tube = Pipe()
        p.standardOutput = tube
        p.standardError = tube
        p.standardInput = FileHandle.nullDevice
        let lu = SortieLue()
        tube.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil } else { lu.ajouter(d) }
        }
        try p.run()
        let fin = Date().addingTimeInterval(min(max(delai, 1), Terminal.DELAI_MAX))
        var depasse = false
        while p.isRunning {
            if Date() > fin { depasse = true; arreter(p); break }
            try? await Task.sleep(nanoseconds: 50_000_000)
            if Task.isCancelled { arreter(p); break }
        }
        p.waitUntilExit()
        tube.fileHandleForReading.readabilityHandler = nil
        // un petit-enfant resté en vie garderait le tube ouvert : on ne lit la fin que si tout s'est terminé normalement
        if !depasse, let reste = try? tube.fileHandleForReading.readToEnd() { lu.ajouter(reste) }
        return ResultatCommande(code: p.terminationStatus, sortie: lu.texte, depasse: depasse)
    }
}

/// Arrête la commande et ses enfants directs (pkill -P), puis le shell.
func arreter(_ p: Process) {
    let k = Process()
    k.executableURL = URL(fileURLWithPath: FileManager.default.isExecutableFile(atPath: "/usr/bin/pkill") ? "/usr/bin/pkill" : "/bin/pkill")
    k.arguments = ["-TERM", "-P", String(p.processIdentifier)]
    try? k.run()
    k.waitUntilExit()
    p.terminate()
}

final class SortieLue: @unchecked Sendable {
    private var d = Data()
    private let v = NSLock()
    func ajouter(_ x: Data) { v.lock(); if d.count < 4_000_000 { d.append(x) }; v.unlock() }
    var texte: String { v.lock(); defer { v.unlock() }; return String(decoding: d, as: UTF8.self) }
}
