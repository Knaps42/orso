import Foundation
#if canImport(Glibc)
import Glibc
#endif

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
        (Motif(#"(?:^|[;&|(])\s*(?:install|patch)\s"#), "déplace, copie ou écrase des fichiers"),
        // télécharger (curl -o, wget), compresser ou extraire écrit des fichiers, n'importe où : comme copier
        (Motif(#"\bcurl\b[^;&|]*\s(?:-[a-zA-Z]*[oO]\b|--output\b|--remote-name)|\bwget\b|\b(?:unzip|unrar|7z|7za|zip|tar|gzip|gunzip|bzip2|bunzip2|xz|unxz|ditto)\b|\bgit\s+clone\b"#), RAISON_TELECHARGE),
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
        // « chmod +x » : rendre un script exécutable, c'est préparer son lancement (règle du code lancé, Pilote.terminal)
        (Motif(#"(?:^|[;&|(`\s])chmod\s+(?:[ugoa]*\+x|0?7[045][045])\s"#), RAISON_EXECUTABLE),
        (Motif(#"(?:^|[;&|(`\s])(?:chmod(?!\s+(?:[ugoa]*\+x|0?7[045][045])\s)|chown|chgrp|chflags|crontab|shutdown|reboot|halt|killall|pkill|kill|osascript|open\s+-a\s+Terminal)(?:\s|$)"#), "change des droits, des processus ou le système"),
        (Motif(#"\bgit\s+(?:push|send-email|remote\s+(?:add|set-url))\b"#), "publie sur un serveur (git push)"),
        (Motif(#"\bgh\s+(?:pr\s+(?:create|merge|close|comment|edit|review|ready)|issue\s+(?:create|close|comment|edit|delete)|release\s+(?:create|delete|upload|edit)|repo\s+(?:create|delete|edit|fork|rename|archive)|gist\s+create|workflow\s+(?:run|enable|disable)|run\s+(?:rerun|cancel|delete)|secret|variable|api\b[^;&|]*(?:-X\s*|--method\s+)(?:POST|PUT|PATCH|DELETE))"#), "publie ou modifie sur GitHub"),
        (Motif(#"\b(?:npm|yarn|pnpm|cargo|twine|poetry|gem|docker)\s+(?:publish|push)\b|\bpod\s+trunk\s+push\b"#), "publie un paquet"),
        (Motif(#"\bcurl\b[^;&|]*(?:\s-X\s*(?:POST|PUT|PATCH|DELETE)|--request\s+(?:POST|PUT|PATCH|DELETE)|\s-d\b|\s--data|\s-F\b|\s--form|\s-T\b|\s--upload-file|\s--json)"#), "envoie des données sur Internet (requête d'écriture)"),
        (Motif(#"\bwget\b[^;&|]*--(?:post|method)|\bhttp\s+(?:POST|PUT|PATCH|DELETE)\b"#), "envoie des données sur Internet (requête d'écriture)"),
        (Motif(#"(?:^|[;&|(`\s])(?:scp|sftp|ftp|ssh|nc|netcat|telnet)(?:\s|$)"#), "se connecte à une autre machine"),
        (Motif(#"(?:^|[;&|(`\s])(?:eval|exec|source|xargs)(?:\s|$)|\b(?:ba|z|da|k)?sh\s+-c\b|\b(?:python[0-9.]*|perl|ruby|node|osascript|swift)\s+-[ce]\b"#), "exécute du code construit à la volée"),
        // le programme lui-même vient d'une variable, d'une sous-commande ou d'accolades (« $(echo rm) -rf », « {rm,-rf,x} »)
        (Motif(#"(?:^|[;&|(]|\b(?:then|do|else)\s)\s*(?:[A-Za-z_][A-Za-z0-9_]*=\S*\s+)*(?:["']?[$`]|\{\S)"#), "exécute du code construit à la volée"),
        // awk qui lance une commande, find qui lance autre chose qu'une lecture
        (Motif(#"\b[gnm]?awk\b[^\n]*(?:system\s*\(|getline|\|\s*\\?["'])"#), "exécute du code construit à la volée"),
        (Motif(#"\bfind\b[^;&|]*\s-(?:exec|execdir|ok|okdir)\s+(?!(?:cat|ls|grep|egrep|fgrep|head|tail|wc|file|stat|echo|basename|dirname|md5|shasum|du|printf)\s)"#), "exécute du code construit à la volée"),
        // Git qui lance un programme : hooks, fsmonitor, pager, alias, filtres (« git config core.fsmonitor … », « git -c … »)
        (Motif(#"(?i)\bgit\b[^;&|]*(?:\s-c\s|\bconfig\b)[^;&|]*(?:core\.(?:fsmonitor|hookspath|pager|editor|sshcommand|askpass|gitproxy)|\balias\.|\bfilter\.|textconv|credential\.|include\.path|includeif|sequence\.editor|uploadpack|receivepack)|\.git/hooks\b"#), "fait lancer un programme par Git"),
    ]

    static let RAISON_EXECUTABLE = "rend un fichier exécutable"
    static let RAISON_TELECHARGE = "télécharge, compresse ou extrait des fichiers"
    /// Raisons qui supposent Internet : une commande qui en a une ne tourne pas dans le bac à sable (sans réseau).
    static let RAISONS_RESEAU: Set<String> = ["installe ou désinstalle un logiciel", "installe ou désinstalle un paquet Python", "installe un paquet global (npm -g)",
                                              "installe des paquets", "installe un logiciel", "exécute un script téléchargé", "publie sur un serveur (git push)",
                                              "publie ou modifie sur GitHub", "publie un paquet", "envoie des données sur Internet (requête d'écriture)",
                                              "se connecte à une autre machine", RAISON_TELECHARGE]

    /// Lecture de secrets : refusée, quel que soit le cerveau (un secret n'entre jamais dans un contexte d'IA).
    static let SECRETS = Motif(#"\bsecurity\s+(?:find-(?:generic|internet)-password|dump-keychain|export|find-certificate\s+[^;&|]*-p)|"#
        + #"\.ssh/|\bid_(?:rsa|ed25519|ecdsa|dsa)\b|(?:^|[\s/'"=])\.env(?:\.\w+)?\b|\.aws/credentials|\.netrc\b|\.npmrc\b|\.pypirc\b|"#
        + #"Keychains/|\.gnupg/|\.config/gh/hosts|\bgh\s+auth\s+token\b|(?:^|[;&|]\s*)(?:env|printenv|export\s+-p|set)\s*(?:$|[;&|])|\bprintenv\b"#)

    /// Quitter une appli proprement (comme cmd+Q : elle demande elle-même s'il faut enregistrer) : un ordre
    /// courant qui ne demande pas d'accord (« arrête de me demander quand je te donne un ordre », 23/12).
    /// Seulement la forme simple, une seule appli, jamais Orso ni les applis du système (System Events…).
    static let QUITTER_APPLI = Motif(#"^\s*osascript\s+-e\s+(['"])\s*(?:tell\s+(?:application|app)\s+\\?"([^"\\;&|`$]{1,60})\\?"\s+to\s+quit|quit\s+(?:application|app)\s+\\?"([^"\\;&|`$]{1,60})\\?")\s*\1\s*;?\s*$"#)
    static let JAMAIS_QUITTER = Motif(#"(?i)^\s*(?:orso|system events|systemuiserver|loginwindow|dock|finder|windowserver)\s*$"#)

    public static func quitteUneAppli(_ commande: String) -> Bool {
        let g = QUITTER_APPLI.groupes(commande)
        guard g.count > 3, let nom = g[2] ?? g[3] else { return false }
        return !JAMAIS_QUITTER.trouve(nom)
    }

    /// Risques « légers » (écrire, copier, modifier sur place) : levés quand la commande ne touche que le dossier
    /// des projets de code (~/Orso-projets), où Orso écrit et lance du code à la demande.
    static let LEGERS: Set<String> = ["écrit dans un fichier (peut l'écraser)", "déplace, copie ou écrase des fichiers", "modifie des fichiers sur place",
                                      RAISON_TELECHARGE]

    /// La commande telle que le shell la lit après les guillemets et les barres obliques inverses : « 'rm' -rf », « \rm »,
    /// « r""m » et « {rm,-rf,x} » deviennent « rm -rf … » (les motifs ne se contournent pas en masquant un mot).
    static func sansMasques(_ c: String) -> String {
        var r = ""
        for ch in c {
            switch ch {
            case "\\", "'", "\"": continue
            case "{", "}", ",": r.append(" ")
            default: r.append(ch)
            }
        }
        return r
    }

    /// Toutes les raisons de demander l'accord.
    public static func risques(_ commande: String) -> [String] {
        if quitteUneAppli(commande) { return [] }
        let c = commande.replacingOccurrences(of: "\n", with: " ; ")
        let n = sansMasques(c)
        var r: [String] = []
        for (m, raison) in RISQUES where (m.trouve(c) || m.trouve(n)) && !r.contains(raison) { r.append(raison) }
        return r
    }

    /// Raison de demander l'accord, ou nil si la commande se contente de lire. `projets` : dossier des projets de
    /// code quand la commande y est lancée (les écritures qui restent dedans ne demandent rien).
    public static func risque(_ commande: String, projets: String? = nil) -> String? {
        let r = risques(commande)
        if let p = projets, !r.isEmpty, r.allSatisfy({ LEGERS.contains($0) }), resteDans(commande, p) { return nil }
        return r.first
    }

    /// Mots qui cachent un chemin (« \rm », accolades, sous-commandes) ou visent les rouages de Git (hooks, config).
    static let MASQUE = Motif(#"(?:^|[\s;&|(<>=])\\|[{}`]|\$\(|(?:^|[/\s'"=])\.git(?:/|\s|$|['"])"#)

    /// La commande ne vise aucun chemin hors de `dossier` : ni « .. », ni « ~ », ni variable, ni sous-commande, ni mot
    /// masqué (« \… », accolades), ni rouage de Git (.git/), et tout chemin absolu, même collé à une option
    /// (« -o/etc/x »), est dans `dossier` (ou /dev/null).
    static func resteDans(_ commande: String, _ dossier: String) -> Bool {
        if commande.contains("..") || commande.contains("~") || commande.contains("$") || commande.contains("`") { return false }
        if MASQUE.trouve(commande) { return false }
        if Motif(#"(?:^|[;&|(\s])(?:cd|pushd|popd|chdir)(?:\s|;|&|\||$)"#).trouve(commande) { return false }     // « cd » seul : le dossier personnel
        for jeton in commande.split(whereSeparator: { " \t\n;&|<>()=,'\"".contains($0) }) {
            var j = String(jeton)
            // « -o/etc/x » : le chemin collé à une option compte aussi
            if j.hasPrefix("-"), let i = j.firstIndex(of: "/") { j = String(j[i...]) }
            guard j.hasPrefix("/") else { continue }
            if j == "/dev/null" || j == dossier || j.hasPrefix(dossier + "/") { continue }
            return false
        }
        return true
    }

    public static func litUnSecret(_ commande: String) -> Bool { SECRETS.trouve(commande) || SECRETS.trouve(sansMasques(commande)) }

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

// MARK: - code lancé par une commande (relecture du 23/12)
//
// Un texte piégé lu à l'écran pouvait faire écrire un script dans ~/Orso-projets puis le lancer (python3 x.py, zsh x.sh,
// ./x, chmod +x…) sans accord. Règle (Pilote.terminal) : lancer du code n'est sans accord que si l'utilisateur a demandé
// lui-même du code dans cette tâche ET que la commande tourne dans le bac à sable (écriture seulement dans ~/Orso-projets
// et le dossier temporaire, aucun réseau, aucun Apple Event, secrets illisibles). Sinon : accord, en nommant le fichier.

extension Terminal {
    /// Ce qu'une commande lance comme code : un script ou un programme du disque, un interpréteur (fichier, tube,
    /// « heredoc »), un lanceur de projet (make, npm run, swift build…), un fichier rendu exécutable.
    public struct Lancement: Sendable, Equatable {
        /// Ce qui est lancé, pour la question d'accord : « bonjour.py », « ./outil », « du code python3 ».
        public var quoi: [String]
        /// Ce que le bac à sable ne peut pas contenir (AppleScript, Raccourcis, un .command ouvert par le Mac) : accord toujours.
        public var horsBac: String?
    }

    /// Interpréteurs : tout ce qu'ils lisent (fichier, tube, heredoc, -c) est du code.
    static let INTERPRETES = Motif(#"^(?:python[0-9.]*|pythonw[0-9.]*|pypy[0-9.]*|ipython[0-9]*|(?:ba|z|da|k|c|tc|a|mk)?sh|fish|nodejs|node|deno|bun|bunx|npx|pnpx|uvx|"#
        + #"ts-node|tsx|esno|ruby|irb|perl[0-9.]*|php[0-9.]*|lua(?:jit|[0-9.]+)?|rscript|julia|tclsh[0-9.]*|wish[0-9.]*|expect|elixir|iex|erl|escript|"#
        + #"runghc|runhaskell|ghci|groovy|kotlin|scala|clojure|clj|racket|guile|sbcl|ocaml|swipl|java|jshell|swift|source|\.)$"#)
    /// Lanceurs de projet : ils exécutent le code du projet (Makefile, package.json, Package.swift, build.rs, tests).
    static let LANCEURS: Set<String> = ["make", "gmake", "ninja", "xcodebuild", "gradle", "gradlew", "mvn", "ant", "rake", "pytest", "py.test", "tox", "nox",
                                        "jest", "mocha", "vitest", "nodemon", "vite", "webpack", "next", "playwright"]
    /// Sous-commandes qui exécutent le code du projet.
    static let SOUS_COMMANDES: [String: Set<String>] = [
        "npm": ["run", "run-script", "start", "test", "t", "tst", "exec", "x", "create", "init", "restart", "stop", "rebuild", "explore", "pack"],
        "pnpm": ["run", "start", "test", "t", "exec", "dlx", "create", "init", "restart", "stop", "rebuild"],
        "go": ["run", "test", "generate", "tool"],
        "cargo": ["run", "r", "test", "t", "bench", "build", "b", "check", "c", "clippy", "doc"],
        "uv": ["run"], "poetry": ["run"], "pipenv": ["run"], "hatch": ["run"], "pdm": ["run"], "pipx": ["run"],
        "bundle": ["exec"], "mix": ["run", "test"], "dotnet": ["run", "test"], "conda": ["run"],
    ]
    /// Ce que yarn fait sans lancer le code du projet.
    static let YARN_LECTURE: Set<String> = ["--version", "-v", "list", "info", "why", "--help", "outdated", "config", "versions"]
    /// Préfixes qui lancent la commande qui suit (le vrai programme est plus loin).
    static let ENVELOPPES: Set<String> = ["env", "nohup", "time", "nice", "timeout", "gtimeout", "caffeinate", "command", "builtin", "noglob", "nocorrect",
                                          "xcrun", "arch", "stdbuf", "unbuffer", "exec", "then", "do", "else", "if", "elif", "while", "until", "!", "sudo",
                                          "doas", "chronic", "taskpolicy", "eval"]
    /// Options d'une enveloppe suivies d'une valeur (« xcrun --sdk macosx swift », « nice -n 10 »).
    static let OPTIONS_A_VALEUR: Set<String> = ["--sdk", "-sdk", "--toolchain", "-n", "-u", "-c", "-s", "-k", "-t", "-g", "-C"]
    /// Variables qui font lancer du code par un programme ordinaire.
    static let VARIABLES_CODE = Motif(#"^(?:PATH|DYLD_\w+|LD_\w+|BASH_ENV|ENV|ZDOTDIR|PYTHONPATH|PYTHONSTARTUP|PYTHONHOME|PYTHONUSERBASE|NODE_OPTIONS|"#
        + #"NODE_PATH|PERL5OPT|PERL5LIB|PERLLIB|RUBYOPT|RUBYLIB|GIT_\w+|PROMPT_COMMAND|IFS|PS4|FPATH|LUA_INIT\w*|LUA_PATH|CLASSPATH|JAVA_TOOL_OPTIONS|"#
        + #"_JAVA_OPTIONS)="#)
    static let AFFECTATION = Motif(#"^[A-Za-z_][A-Za-z0-9_]*="#)
    /// Extensions qu'un « open » fait exécuter par le Mac (Terminal, Script Editor, installeur…), hors de tout bac à sable.
    static let EXTENSIONS_EXECUTABLES: Set<String> = ["command", "sh", "zsh", "bash", "csh", "ksh", "tool", "app", "scpt", "scptd", "applescript", "workflow",
                                                      "wflow", "action", "pkg", "mpkg", "terminal", "jar", "jnlp", "py", "pyw", "rb", "pl", "prefpane", "saver",
                                                      "qlgenerator", "mdimporter", "plugin", "bundle", "kext", "osax", "shortcut", "fileloc", "inetloc",
                                                      "webloc", "url", "mobileconfig"]
    /// Dossiers des programmes du système et des outils installés : un chemin là n'est pas « un fichier du projet ».
    static let DOSSIERS_SYSTEME = ["/bin/", "/usr/bin/", "/usr/sbin/", "/sbin/", "/usr/libexec/", "/System/", "/opt/homebrew/bin/", "/opt/homebrew/opt/",
                                   "/opt/homebrew/Cellar/", "/usr/local/bin/", "/opt/local/bin/", "/Library/Developer/CommandLineTools/",
                                   "/Applications/Xcode.app/"]
    static let VERSION_SEULE: Set<String> = ["--version", "-V", "-v", "version", "--help", "-h", "-version"]

    /// Les commandes simples d'une ligne de shell, mot par mot (guillemets retirés). Séparateurs : ; & | ( ) { } retour
    /// à la ligne, et les sous-commandes $( … ) et ` … ` (leur contenu est une commande de plus). Une redirection coupe
    /// le mot : ce qui suit est un fichier.
    static func commandesSimples(_ c: String) -> [[String]] {
        var cmds: [[String]] = [], mots: [String] = [], mot = "", dansMot = false
        var simple = false, double = false, delimiteur = false        // « <<EOF » : EOF n'est pas un argument
        // sous-commandes et parenthèses ouvertes : leur fin, et s'il faut revenir entre guillemets doubles après
        var ouvertes: [(fin: Character, double: Bool)] = []
        let car = Array(c)
        var i = 0
        func finirMot() {
            if dansMot { if delimiteur { delimiteur = false } else { mots.append(mot) } }
            mot = ""; dansMot = false
        }
        func finirCommande() { finirMot(); if !mots.isEmpty { cmds.append(mots) }; mots = [] }
        while i < car.count {
            let ch = car[i]
            let suivant: Character? = i + 1 < car.count ? car[i + 1] : nil
            if simple {
                if ch == "'" { simple = false } else { mot.append(ch) }
                i += 1; continue
            }
            if ch == "\\" {
                if let s = suivant, s != "\n" { mot.append(s); dansMot = true }
                i += 2; continue
            }
            if ch == "$", suivant == "{" {                       // ${VAR} : un seul mot
                var j = i
                while j < car.count, car[j] != "}" { mot.append(car[j]); j += 1 }
                if j < car.count { mot.append("}") }
                dansMot = true
                i = j + 1; continue
            }
            if double {
                if ch == "\"" { double = false }
                else if ch == "`" || (ch == "$" && suivant == "(") {
                    // « "$(python3 x.py)" » : le contenu est une commande, hors des guillemets jusqu'à sa fin
                    finirCommande()
                    ouvertes.append((ch == "`" ? "`" : ")", true))
                    double = false
                    if ch == "$" { i += 1 }
                }
                else { mot.append(ch) }
                i += 1; continue
            }
            switch ch {
            case "'": simple = true; dansMot = true
            case "\"": double = true; dansMot = true
            case "<" where suivant == "<": finirMot(); delimiteur = true; i += 1
            case " ", "\t", "<", ">": finirMot()
            case ";", "&", "|", "\n", "{", "}": finirCommande()
            case "(": finirCommande(); ouvertes.append((")", false))
            case "$" where suivant == "(": finirCommande(); ouvertes.append((")", false)); i += 1
            case ")", "`":
                finirCommande()
                if let o = ouvertes.last, o.fin == ch { ouvertes.removeLast(); double = o.double }
                else if ch == "`" { ouvertes.append(("`", false)) }
            default: mot.append(ch); dansMot = true
            }
            i += 1
        }
        finirCommande()
        return cmds
    }

    /// Le code que cette commande lance, ou nil si elle ne lance aucun code (lire, lister, chercher, quitter une appli…).
    public static func lancement(_ commande: String) -> Lancement? {
        if quitteUneAppli(commande) { return nil }
        var quoi: [String] = [], horsBac: String?
        func ajouter(_ q: String) { if !quoi.contains(q) { quoi.append(q) } }
        for brut in commandesSimples(commande) {
            var mots = brut[...]
            // affectations (VAR=valeur) et enveloppes (env, nohup, time, xcrun…) : le programme est plus loin
            var avance = true
            while avance, let m = mots.first {
                avance = false
                if AFFECTATION.debut(m) {
                    if VARIABLES_CODE.debut(m) { ajouter("la variable " + m.prefix { $0 != "=" }) }
                    mots = mots.dropFirst(); avance = true
                } else if ENVELOPPES.contains(m) {
                    mots = mots.dropFirst(); avance = true
                    while let o = mots.first, o.hasPrefix("-") || Motif(#"^\d+(?:\.\d+)?[smhd]?$"#).entier(o) {
                        mots = mots.dropFirst()
                        if OPTIONS_A_VALEUR.contains(o), mots.first.map({ !$0.hasPrefix("-") }) == true { mots = mots.dropFirst() }
                    }
                }
            }
            guard let prog = mots.first, !prog.isEmpty else { continue }
            let args = Array(mots.dropFirst())
            let base = (prog as NSString).lastPathComponent.lowercased()
            let premierFichier = args.first { !$0.hasPrefix("-") }
            // un programme désigné par son chemin, hors des dossiers du système : un fichier du disque (./outil, ~/x.sh)
            if prog.contains("/"), !DOSSIERS_SYSTEME.contains(where: { prog.hasPrefix($0) }) { ajouter(prog); continue }
            if prog.hasPrefix("$") || prog.contains("{") { ajouter(prog); continue }          // programme construit à la volée
            if ["export", "typeset", "declare", "local", "readonly", "setenv"].contains(base) {
                for a in args where VARIABLES_CODE.debut(a) { ajouter("la variable " + a.prefix { $0 != "=" }) }
                continue
            }
            if ["alias", "function", "trap", "zmodload", "autoload", "enable"].contains(base) { ajouter("une commande définie à la volée (\(base))"); continue }
            if args.count == 1, VERSION_SEULE.contains(args[0]) { continue }               // python3 --version
            switch base {
            case "osascript":
                horsBac = "AppleScript pilote les autres applis"
                ajouter(premierFichier.map { "le script \($0)" } ?? "du code AppleScript")
            case "shortcuts" where args.first == "run":
                horsBac = "un raccourci agit hors du bac à sable"
                ajouter("le raccourci " + (args.dropFirst().first ?? ""))
            case "automator":
                horsBac = "Automator pilote les autres applis"
                ajouter(premierFichier ?? "un flux Automator")
            case "open":
                for a in args where !a.hasPrefix("-") && !a.contains("://") {
                    let ext = (a as NSString).pathExtension.lowercased()
                    if EXTENSIONS_EXECUTABLES.contains(ext) || (ext.isEmpty && a.hasPrefix("./")) {
                        horsBac = "le Mac l'ouvre lui-même, hors du bac à sable"
                        ajouter(a)
                    }
                }
            case "chmod":
                if let mode = args.first, Motif(#"^(?:[ugoa]*\+x|0?7[045][045])$"#).entier(mode) {
                    for f in args.dropFirst() where !f.hasPrefix("-") { ajouter("rendre exécutable \(f)") }
                }
            case "yarn":
                if let a = args.first, !YARN_LECTURE.contains(a) { ajouter("yarn " + a) }
            case "swift":
                ajouter(premierFichier.map { $0.hasSuffix(".swift") ? $0 : "swift " + $0 } ?? "du code swift")
            default:
                if INTERPRETES.entier(base) { ajouter(premierFichier ?? "du code \(base)") }
                else if LANCEURS.contains(base) { ajouter(([base] + args.prefix(1)).joined(separator: " ")) }
                else if let sous = SOUS_COMMANDES[base], let a = args.first, sous.contains(a) { ajouter("\(base) \(a)") }
            }
        }
        return quoi.isEmpty ? nil : Lancement(quoi: quoi, horsBac: horsBac)
    }
}

/// Chemin réel (liens résolus, « /private » gardé comme le noyau le voit), ou le chemin donné s'il n'existe pas.
func cheminReel(_ p: String) -> String {
    guard let r = realpath(p, nil) else { return p }
    defer { free(r) }
    return String(cString: r)
}

/// Chemin réel d'un fichier qui n'existe peut-être pas encore : le plus long début existant est résolu (liens compris),
/// le reste est recollé tel quel.
func cheminReelProlonge(_ p: String) -> String {
    var existant = URL(fileURLWithPath: p).standardizedFileURL
    var reste: [String] = []
    while existant.path != "/", !FileManager.default.fileExists(atPath: existant.path) {
        reste.insert(existant.lastPathComponent, at: 0)
        existant = existant.deletingLastPathComponent()
    }
    let base = cheminReel(existant.path)
    return reste.isEmpty ? base : (base == "/" ? "" : base) + "/" + reste.joined(separator: "/")
}

/// Bac à sable des programmes lancés par Orso : `sandbox-exec` de macOS (déprécié, mais présent et fonctionnel jusqu'à
/// macOS 15 au moins). Écriture seulement dans les dossiers donnés (~/Orso-projets, le dossier temporaire), aucun réseau,
/// aucun Apple Event (pas de Mail ni de Messages pilotés), ni presse-papiers, ni réglages, ni trousseau ; les dossiers
/// de secrets sont illisibles. Absent ou cassé : nil, et l'accord est demandé.
public struct BacASable: Sendable {
    public let nom: String
    /// La commande à donner au shell : `commande` enveloppée, ou nil si le bac ne peut pas la contenir.
    let envelopper: @Sendable (_ commande: String, _ ecriture: [String], _ lectureInterdite: [String]) -> String?

    public init(nom: String, envelopper: @escaping @Sendable (_ commande: String, _ ecriture: [String], _ lectureInterdite: [String]) -> String?) {
        self.nom = nom; self.envelopper = envelopper
    }

    public static let SANDBOX_EXEC = "/usr/bin/sandbox-exec"

    /// sandbox-exec, avec le profil d'Orso, puis zsh.
    public static let sandboxExec = BacASable(nom: "sandbox-exec") { commande, ecriture, interdits in
        guard let p = profil(ecriture: ecriture, lectureInterdite: interdits) else { return nil }
        return SANDBOX_EXEC + " -p " + entreApostrophes(p) + " /bin/zsh -c " + entreApostrophes(commande)
    }

    /// Celui du Mac s'il est là et applique vraiment le profil (vérifié une fois), sinon nil.
    public static func duMac() -> BacASable? { fonctionne ? sandboxExec : nil }

    /// Essai unique : le profil complet se charge (« true » réussit) et une écriture hors des dossiers permis échoue.
    static let fonctionne: Bool = {
        guard FileManager.default.isExecutableFile(atPath: SANDBOX_EXEC) else { return false }
        let temoin = cheminReel(NSTemporaryDirectory()) + "/orso-bac-" + UUID().uuidString
        guard let p = profil(ecriture: ["/private/var/empty/orso-rien"], lectureInterdite: ["/private/var/empty/orso-rien"]) else { return false }
        func lancer(_ args: [String]) -> Int32? {
            let pr = Process()
            pr.executableURL = URL(fileURLWithPath: SANDBOX_EXEC)
            pr.arguments = ["-p", p] + args
            pr.standardOutput = FileHandle.nullDevice
            pr.standardError = FileHandle.nullDevice
            pr.standardInput = FileHandle.nullDevice
            do { try pr.run() } catch { return nil }
            let fin = Date().addingTimeInterval(5)
            while pr.isRunning && Date() < fin { Thread.sleep(forTimeInterval: 0.01) }
            if pr.isRunning { pr.terminate(); return nil }
            return pr.terminationStatus
        }
        guard lancer(["/usr/bin/true"]) == 0 else { return false }
        _ = lancer(["/usr/bin/touch", temoin])
        if FileManager.default.fileExists(atPath: temoin) {          // l'écriture est passée : le bac ne protège rien
            try? FileManager.default.removeItem(atPath: temoin)
            return false
        }
        return true
    }()

    /// Programmes qui agissent hors du bac à sable (Apple Events, LaunchServices, réglages, trousseau, presse-papiers).
    static let PROGRAMMES_INTERDITS = ["/usr/bin/osascript", "/usr/bin/open", "/usr/bin/shortcuts", "/usr/bin/automator", "/usr/bin/sudo", "/usr/bin/su",
                                       "/usr/bin/login", "/usr/bin/security", "/bin/launchctl", "/usr/bin/defaults", "/usr/bin/crontab", "/usr/bin/at",
                                       "/usr/sbin/networksetup", "/usr/bin/tccutil", "/usr/bin/pbcopy", "/usr/bin/pbpaste", "/usr/sbin/screencapture",
                                       "/usr/bin/say", "/usr/bin/afplay"]
    /// Services du Mac joignables autrement (ouvrir une appli, Apple Events, trousseau, presse-papiers).
    static let SERVICES_INTERDITS = ["com.apple.coreservices.launchservicesd", "com.apple.coreservices.appleevents", "com.apple.SecurityServer",
                                     "com.apple.securityd.xpc", "com.apple.pasteboard.1", "com.apple.windowserver.active"]

    /// Profil SBPL : tout est permis sauf le réseau, les Apple Events, les réglages, quelques programmes et services, les
    /// écritures hors de `ecriture` et la lecture de `lectureInterdite`. nil si un chemin ne peut pas y figurer tel quel.
    static func profil(ecriture: [String], lectureInterdite: [String]) -> String? {
        let tous = ecriture + lectureInterdite
        guard !ecriture.isEmpty, tous.allSatisfy({ $0.hasPrefix("/") && !$0.contains("\"") && !$0.contains("\\") && !$0.contains(where: \.isNewline) })
        else { return nil }
        func liste(_ v: [String], _ f: String) -> String { v.map { "(\(f) \"\($0)\")" }.joined(separator: " ") }
        return """
        (version 1)
        (allow default)
        (deny network*)
        (deny appleevent-send)
        (deny user-preference-write)
        (deny mach-lookup \(liste(SERVICES_INTERDITS, "global-name")))
        (deny process-exec \(liste(PROGRAMMES_INTERDITS, "literal")))
        (deny file-write*)
        (allow file-write* \(liste(ecriture, "subpath")) (literal "/dev/null") (literal "/dev/zero") (literal "/dev/dtracehelper") (literal "/dev/stdout") (literal "/dev/stderr") (regex #"^/dev/tty") (regex #"^/dev/fd/"))
        """ + (lectureInterdite.isEmpty ? "" : "\n(deny file-read* \(liste(lectureInterdite, "subpath")))")
    }
}

/// Un mot pour le shell, entre apostrophes (« ' » devient « '\'' »).
func entreApostrophes(_ t: String) -> String { "'" + t.replacingOccurrences(of: "'", with: "'\\''") + "'" }

/// Exécution réelle par /bin/zsh (Mac) ou /bin/sh. Entrée fermée ; sortie et erreurs mêlées ; arrêt au délai.
/// Lancement depuis un fil au masque de signaux vide (comme Cerveaux/Processus.swift) : lancé depuis un fil
/// de Swift Concurrency, l'enfant hériterait de SIGINT/SIGTERM bloqués et ne s'arrêterait plus.
/// Fin attendue par `waitpid` sur Linux (Process n'y signale pas toujours la fin).
public final class ExecuteurProcessus: ExecuteurCommandes, @unchecked Sendable {
    let base: [String: String]
    /// `environnement` : celui de l'app (remplaçable en test, par exemple un PATH minimal comme depuis le Finder).
    public init(environnement: [String: String] = ProcessInfo.processInfo.environment) { base = environnement }

    /// Environnement d'une commande : sans les clés d'Orso (ce ne sont pas celles des commandes), avec le PATH
    /// complet (node, npm, python de Homebrew… trouvés même quand l'app a été lancée depuis le Finder).
    var environnement: [String: String] { environnementPropre(base, retirer: []) }

    public func executer(_ commande: String, dossier: URL, delai: TimeInterval) async throws -> ResultatCommande {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: FileManager.default.isExecutableFile(atPath: "/bin/zsh") ? "/bin/zsh" : "/bin/sh")
        p.arguments = ["-c", commande]
        p.currentDirectoryURL = dossier
        p.environment = environnement
        let tube = Pipe()
        p.standardOutput = tube
        p.standardError = tube
        p.standardInput = FileHandle.nullDevice
        let lu = SortieLue()
        let fin = FinProcessus()
        try ProcessusSysteme.lancerSansMasque(p)
        let lecteur = tube.fileHandleForReading
        Thread.detachNewThread {
            while true {
                let d = lecteur.availableData
                if d.isEmpty { break }
                lu.ajouter(d)
            }
            lu.finir()
        }
        let pid = p.processIdentifier
        Thread.detachNewThread {
            #if os(Linux)
            var st: Int32 = 0
            let r = waitpid(pid, &st, 0)
            if r == pid { fin.poser((st & 0x7f) == 0 ? (st >> 8) & 0xff : 128 + (st & 0x7f)) }
            else { while p.isRunning { usleep(20_000) }; fin.poser(p.terminationStatus) }
            #else
            p.waitUntilExit()
            fin.poser(p.terminationStatus)
            #endif
        }
        let limite = Date().addingTimeInterval(min(max(delai, 1), Terminal.DELAI_MAX))
        var depasse = false, arretDemande: Date?
        while fin.code == nil {
            if arretDemande == nil && (Date() > limite || Task.isCancelled) {
                depasse = Date() > limite
                arreter(p)
                arretDemande = Date()
            }
            if let a = arretDemande, Date().timeIntervalSince(a) > 2 { kill(pid, SIGKILL); break }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        // un petit-enfant resté en vie garderait le tube ouvert : on n'attend la fin de la lecture qu'un instant
        let finLecture = Date().addingTimeInterval(depasse ? 0.1 : 1)
        while !lu.fini && Date() < finLecture { try? await Task.sleep(nanoseconds: 10_000_000) }
        return ResultatCommande(code: fin.code ?? (depasse ? 143 : -1), sortie: lu.texte, depasse: depasse)
    }
}

final class FinProcessus: @unchecked Sendable {
    private let v = NSLock()
    private var _code: Int32?
    func poser(_ c: Int32) { v.withLock { if _code == nil { _code = c } } }
    var code: Int32? { v.withLock { _code } }
}

/// Arrête la commande et ses enfants directs (pkill -P), puis le shell.
func arreter(_ p: Process) {
    let k = Process()
    k.executableURL = URL(fileURLWithPath: FileManager.default.isExecutableFile(atPath: "/usr/bin/pkill") ? "/usr/bin/pkill" : "/bin/pkill")
    k.arguments = ["-TERM", "-P", String(p.processIdentifier)]
    if (try? ProcessusSysteme.lancerSansMasque(k)) != nil {
        #if os(Linux)
        var st: Int32 = 0
        _ = waitpid(k.processIdentifier, &st, 0)
        #else
        k.waitUntilExit()
        #endif
    }
    p.terminate()
}

final class SortieLue: @unchecked Sendable {
    private var d = Data()
    private var _fini = false
    private let v = NSLock()
    func finir() { v.withLock { _fini = true } }
    var fini: Bool { v.withLock { _fini } }
    func ajouter(_ x: Data) { v.lock(); if d.count < 4_000_000 { d.append(x) }; v.unlock() }
    var texte: String { v.lock(); defer { v.unlock() }; return String(decoding: d, as: UTF8.self) }
}
