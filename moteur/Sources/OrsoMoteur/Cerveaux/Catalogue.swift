import Foundation

// Catalogue des IA proposées par Orso, MÊME ABSENTES du Mac : le menu « Cerveau » et la voix (« utilise
// ChatGPT ») les montrent toutes, avec leur état. Règle : le FORFAIT de l'utilisateur d'abord (agent officiel
// en ligne de commande, connecté à son compte), jamais une clé d'API proposée ni présentée comme nécessaire
// (une clé ajoutée par l'utilisateur lui-même reste utilisable : cerveaux.json + trousseau).
// Sources officielles vérifiées le 23/12/2026 (voir docs/ETAT_PROJET_ET_PASSATION_LLM.md).

/// État d'une IA du catalogue, pour le menu.
public enum EtatIA: Equatable, Sendable {
    case prete
    case aInstaller
    case aConnecter
    /// Pas d'agent officiel utilisable avec le forfait : Orso ouvre le site officiel, l'utilisateur s'en sert lui-même.
    case viaSite
    case incompatible(String)

    public var libelle: String {
        switch self {
        case .prete: return "prête"
        case .aInstaller: return "à installer"
        case .aConnecter: return "à connecter"
        case .viaSite: return "via le site"
        case .incompatible: return "pas pour ce Mac"
        }
    }
    /// Choisir l'IA lance quelque chose (installation, connexion, site).
    public var actionnable: Bool { if case .incompatible = self { return false }; return true }
}

public enum InstallationIA: Equatable, Sendable {
    /// Paquet npm officiel, installé sans sudo en global sous ~/.pilote-mac/outils (`npm install -g --prefix` : le
    /// programme arrive dans outils/bin, là où Orso le cherche ; sans -g il resterait dans node_modules/.bin) ; version minimale de Node.
    case npm(paquet: String, nodeMin: Int)
    /// Installeur officiel (curl | bash) qui s'installe dans le dossier de l'utilisateur ; variables passées au script.
    case script(url: String, variables: [String: String])
    /// Application officielle en .zip, décompressée dans ~/Applications.
    case appZip(url: String, app: String)
    /// L'utilisateur installe lui-même depuis la page officielle (pas d'installeur sans fenêtre).
    case page(url: String)
    case aucune
}

public enum ConnexionIA: Equatable, Sendable {
    /// La commande ouvre elle-même la page de connexion officielle dans le navigateur.
    case navigateur([String])
    /// Assistant de connexion interactif : ouvert par Orso dans Terminal ; `conseil` y est affiché.
    case terminal([String], conseil: String)
    /// Modèle local à télécharger (Ollama).
    case modeleLocal
    case aucune
}

public enum ConditionIA: Equatable, Sendable { case toujours, puceApple }

/// Une IA du catalogue.
public struct IAProposee: Equatable, Sendable {
    public var cle: String                  // « chatgpt » (identifiant de menu : « ia:chatgpt »)
    public var nom: String                  // « ChatGPT (Codex) »
    public var famille: FamilleCerveau
    /// Nom de l'agent pour AssemblageCerveaux.entreeAgent (nil : pas un agent en ligne de commande).
    public var agent: String?
    public var executable: String?
    /// Identifiant du cerveau dans le routeur, ou préfixe terminé par « : » (« ollama: »).
    public var cerveau: String?
    public var installation: InstallationIA
    public var connexion: ConnexionIA
    public var condition: ConditionIA
    public var site: String?
    public var destinataire: String
    /// Documentation officielle vérifiée.
    public var source: String
    public var note: String

    public var identifiantMenu: String { "ia:" + cle }

    /// Ce cerveau du routeur est-il cette IA ?
    public func correspond(_ id: String) -> Bool {
        guard let c = cerveau else { return famille == .apple && FamilleCerveau.de(id) == .apple }
        return c.hasSuffix(":") ? id.hasPrefix(c) : id == c
    }
}

public enum CatalogueIA {
    public static let toutes: [IAProposee] = [
        IAProposee(cle: "claude", nom: "Claude (Claude Code)", famille: .claude, agent: "claude", executable: "claude", cerveau: "claude-code",
                   installation: .script(url: "https://claude.ai/install.sh", variables: [:]),
                   connexion: .navigateur(["auth", "login"]), condition: .toujours, site: nil, destinataire: "envoyé à Anthropic",
                   source: "https://code.claude.com/docs", note: "forfait Claude (Pro, Max…)"),
        IAProposee(cle: "chatgpt", nom: "ChatGPT (Codex)", famille: .chatgpt, agent: "codex", executable: "codex", cerveau: "codex",
                   installation: .npm(paquet: "@openai/codex", nodeMin: 16),
                   connexion: .navigateur(["login"]), condition: .toujours, site: nil, destinataire: "envoyé à OpenAI",
                   source: "https://help.openai.com/en/articles/11369540",
                   note: "compte ChatGPT : Codex est inclus dans tous les forfaits, Free et Go compris"),
        IAProposee(cle: "gemini", nom: "Gemini (Antigravity CLI)", famille: .gemini, agent: "agy", executable: "agy", cerveau: "antigravity",
                   installation: .script(url: "https://antigravity.google/cli/install.sh", variables: [:]),
                   connexion: .terminal(["login"], conseil: "Choisis « Continue with Google » et connecte-toi dans le navigateur."),
                   condition: .toujours, site: nil, destinataire: "envoyé à Google",
                   source: "https://antigravity.google/docs/cli/install",
                   note: "compte Google (forfaits Free, Pro, Ultra) ; Gemini CLI ne sert plus les comptes gratuits depuis le 18/06/2026"),
        IAProposee(cle: "mistral", nom: "Mistral (Vibe)", famille: .mistral, agent: "vibe", executable: "vibe", cerveau: "vibe",
                   installation: .script(url: "https://mistral.ai/vibe/install.sh", variables: [:]),
                   connexion: .terminal(["--setup"], conseil: "Choisis la connexion par le navigateur avec ton compte Mistral (Le Chat)."),
                   condition: .toujours, site: nil, destinataire: "envoyé à Mistral",
                   source: "https://docs.mistral.ai/vibe/code/cli/install-setup", note: "compte Mistral"),
        IAProposee(cle: "grok", nom: "Grok (Grok CLI)", famille: .grok, agent: "grok", executable: "grok", cerveau: "grok-cli",
                   installation: .script(url: "https://x.ai/cli/install.sh", variables: [:]),
                   connexion: .terminal(["login"], conseil: "Connecte-toi avec ton compte Grok dans le navigateur."),
                   condition: .toujours, site: nil, destinataire: "envoyé à xAI",
                   source: "https://docs.grok.com/build/cli/headless-scripting",
                   note: "forfait SuperGrok ou X Premium+ ; répond seulement (n'agit pas sur le Mac)"),
        IAProposee(cle: "qwen", nom: "Qwen (Qwen Code)", famille: .qwen, agent: "qwen", executable: "qwen", cerveau: "qwen",
                   installation: .npm(paquet: "@qwen-code/qwen-code", nodeMin: 22),
                   connexion: .terminal([], conseil: "Tape /auth, choisis « Qwen Account with Subscription » (Qwen OAuth, forfait Plus ou Pro), puis /quit quand c'est fait."),
                   condition: .toujours, site: nil, destinataire: "envoyé à Qwen (Alibaba)",
                   source: "https://qwenlm.github.io/qwen-code-docs/en/users/configuration/auth/",
                   // l'offre gratuite « Qwen OAuth » a été arrêtée le 15/04/2026 ; la connexion par compte demande un forfait
                   note: "forfait requis (Plus/Pro) : l'offre gratuite Qwen OAuth est arrêtée depuis le 15/04/2026"),
        IAProposee(cle: "copilot", nom: "GitHub Copilot (Copilot CLI)", famille: .copilot, agent: "copilot", executable: "copilot", cerveau: "copilot",
                   installation: .script(url: "https://gh.io/copilot-install", variables: ["PREFIX": "{outils}"]),
                   connexion: .terminal(["login"], conseil: "Suis les indications pour te connecter avec ton compte GitHub."),
                   condition: .toujours, site: nil, destinataire: "envoyé à GitHub (Microsoft)",
                   source: "https://docs.github.com/en/copilot/how-tos/copilot-cli/set-up-copilot-cli/install-copilot-cli",
                   note: "compte GitHub avec un forfait Copilot"),
        IAProposee(cle: "perplexity", nom: "Perplexity", famille: .perplexity, agent: nil, executable: nil, cerveau: "perplexity:",
                   installation: .aucune, connexion: .aucune, condition: .toujours, site: "https://www.perplexity.ai",
                   destinataire: "envoyé à Perplexity", source: "https://docs.perplexity.ai",
                   note: "pas d'outil officiel en ligne de commande pour le forfait"),
        IAProposee(cle: "deepseek", nom: "DeepSeek", famille: .deepseek, agent: nil, executable: nil, cerveau: "deepseek:",
                   installation: .aucune, connexion: .aucune, condition: .toujours, site: "https://chat.deepseek.com",
                   destinataire: "envoyé à DeepSeek", source: "https://api-docs.deepseek.com",
                   note: "pas d'outil officiel en ligne de commande pour le compte"),
        IAProposee(cle: "ollama", nom: "Modèle local (Ollama)", famille: .local, agent: nil, executable: "ollama", cerveau: "ollama:",
                   installation: .appZip(url: "https://ollama.com/download/Ollama-darwin.zip", app: "Ollama.app"),
                   connexion: .modeleLocal, condition: .toujours, site: nil, destinataire: "reste sur le Mac",
                   source: "https://ollama.com/download/mac", note: "gratuit, rien ne quitte le Mac ; lent sur un Mac Intel"),
        IAProposee(cle: "lmstudio", nom: "Modèle local (LM Studio)", famille: .local, agent: nil, executable: "lms", cerveau: "lmstudio:",
                   installation: .page(url: "https://lmstudio.ai/download"), connexion: .aucune, condition: .puceApple, site: nil,
                   destinataire: "reste sur le Mac", source: "https://lmstudio.ai/docs/app/system-requirements",
                   note: "Mac à puce Apple seulement"),
        IAProposee(cle: "apple", nom: "Apple Intelligence", famille: .apple, agent: nil, executable: nil, cerveau: nil,
                   installation: .aucune, connexion: .aucune, condition: .toujours, site: nil, destinataire: "reste sur l'appareil",
                   source: "https://developer.apple.com/documentation/foundationmodels",
                   note: "Mac à puce Apple sous macOS 26, ou l'iPhone avec le raccourci « OrsoIA »"),
    ]

    public static func par(cle: String) -> IAProposee? { toutes.first { $0.cle == cle } }
    /// L'IA de la famille demandée à la voix (« utilise Gemini » → Antigravity).
    public static func par(famille f: FamilleCerveau) -> IAProposee? { toutes.first { $0.famille == f } }
    public static func pour(cerveau id: String) -> IAProposee? { toutes.first { $0.correspond(id) } }

    /// Le poste, vu par le catalogue.
    public struct Poste: Sendable, Equatable {
        public var puceApple: Bool
        public var maison: String
        public init(puceApple: Bool, maison: String) { self.puceApple = puceApple; self.maison = maison }
    }

    /// État d'une IA : lignes du routeur (cerveaux actifs) + exécutable trouvé.
    public static func etat(_ ia: IAProposee, lignes: [LigneCerveau], poste: Poste, trouve: (String) -> String?,
                            existe: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> EtatIA {
        if ia.condition == .puceApple && !poste.puceApple { return .incompatible(ia.note) }
        let miennes = lignes.filter { ia.correspond($0.id) }
        // installée et connectée, mais refusée par le mode de confidentialité : prête (le choix explique la limite)
        if miennes.contains(where: { $0.disponible || $0.raison.hasPrefix("Confidentialité") }) { return .prete }
        if ia.site != nil { return .viaSite }
        if ia.famille == .apple { return .incompatible(ia.note) }
        if ia.cle == "ollama" {
            let app = ["\(poste.maison)/Applications/Ollama.app", "/Applications/Ollama.app"].contains(where: existe)
            return app || trouve("ollama") != nil ? .aConnecter : .aInstaller
        }
        guard let exe = ia.executable else { return .incompatible(ia.note) }
        if trouve(exe) == nil {
            if case .aucune = ia.installation { return .incompatible(ia.note) }
            return .aInstaller
        }
        return .aConnecter
    }

    /// Libellé court de l'état pour cette IA (« modèle à télécharger » pour Ollama).
    public static func libelle(_ e: EtatIA, pour ia: IAProposee) -> String {
        if e == .aConnecter, ia.cle == "ollama" { return "modèle à télécharger" }
        if e == .aConnecter, case .page = ia.installation { return "à lancer" }
        return e.libelle
    }
}

// MARK: - plan d'installation (pur, testé)

public enum EtapeIA: Equatable, Sendable {
    case verifierNode(min: Int)
    /// Programme à lancer : `executable` est un nom (cherché dans les dossiers d'outils) ou un chemin absolu.
    case lancer(executable: String, arguments: [String], variables: [String: String], message: String)
    case telechargerApp(url: String, app: String)
    case ouvrirApp(String)
    case ouvrirPage(String)
    case verifierInstalle(String)
    case connexionNavigateur(executable: String, arguments: [String])
    case connexionTerminal(executable: String, arguments: [String], conseil: String)
    case modeleLocal(String)
    case brancher
}

public enum PlanIA {
    /// Dossier des outils installés par Orso (npm install -g --prefix, PREFIX des installeurs) ; programmes dans `bin`.
    public static func outils(maison: String) -> String { "\(maison)/.pilote-mac/outils" }

    /// Modèle Ollama conseillé selon la mémoire (petit : un Mac Intel n'a pas de GPU utile).
    public static func modeleConseille(memoireGo: Int) -> String { memoireGo >= 16 ? "qwen2.5:7b" : "qwen2.5:3b" }

    public static func etapes(_ ia: IAProposee, etat: EtatIA, maison: String, memoireGo: Int = 8) -> [EtapeIA] {
        var e: [EtapeIA] = []
        switch etat {
        case .prete, .incompatible: return []
        case .viaSite: return ia.site.map { [.ouvrirPage($0)] } ?? []
        case .aInstaller:
            switch ia.installation {
            case .npm(let paquet, let min):
                e += [.verifierNode(min: min),
                      .lancer(executable: "npm", arguments: ["install", "-g", "--prefix", outils(maison: maison), "--no-fund", "--no-audit", paquet],
                              variables: [:], message: "Installation de \(ia.nom)…")]
            case .script(let url, let variables):
                var v: [String: String] = [:]
                for (k, val) in variables { v[k] = val.replacingOccurrences(of: "{outils}", with: outils(maison: maison)) }
                e.append(.lancer(executable: "/bin/bash", arguments: ["-c", "curl -fsSL '\(url)' | bash"], variables: v,
                                 message: "Installation de \(ia.nom) (installeur officiel)…"))
            case .appZip(let url, let app):
                e += [.telechargerApp(url: url, app: app)]
            case .page(let url):
                return [.ouvrirPage(url)]
            case .aucune:
                return []
            }
            if let exe = ia.executable, ia.cle != "ollama" { e.append(.verifierInstalle(exe)) }
        case .aConnecter:
            if case .page = ia.installation { return [.ouvrirApp("LM Studio.app")] }
        }
        switch ia.connexion {
        case .navigateur(let a): e.append(.connexionNavigateur(executable: ia.executable ?? "", arguments: a))
        case .terminal(let a, let conseil): e.append(.connexionTerminal(executable: ia.executable ?? "", arguments: a, conseil: conseil))
        case .modeleLocal:
            if case .appZip(_, let app) = ia.installation { e.append(.ouvrirApp(app)) }
            e.append(.modeleLocal(modeleConseille(memoireGo: memoireGo)))
        case .aucune: break
        }
        e.append(.brancher)
        return e
    }

    /// Script `.command` ouvert dans Terminal pour une connexion interactive : l'ancien marqueur `.orso-connecte`
    /// retiré d'abord (une connexion ratée ne doit pas passer pour réussie), la commande officielle, puis le
    /// marqueur si elle s'est terminée sans erreur. Valeurs entre apostrophes échappées.
    public static func scriptConnexion(nom: String, executable: String, arguments: [String], variables: [String: String],
                                       conseil: String, marqueur: String, chemin: String) -> String {
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        var l = ["#!/bin/bash", "# Écrit par Orso : connexion officielle de \(nom), faite par toi-même.",
                 "export PATH=\(q(chemin)):\"$PATH\""]
        for (k, v) in variables.sorted(by: { $0.key < $1.key }) { l.append("export \(k)=\(q(v))") }
        l += ["rm -f \(q(marqueur))", "clear", "echo \(q("Orso : connexion à \(nom). " + conseil))", "echo",
              ([q(executable)] + arguments.map(q)).joined(separator: " ") + " && touch \(q(marqueur)) && echo && echo \(q("C'est fait : tu peux fermer cette fenêtre, Orso a pris le relais."))"]
        return l.joined(separator: "\n") + "\n"
    }
}
