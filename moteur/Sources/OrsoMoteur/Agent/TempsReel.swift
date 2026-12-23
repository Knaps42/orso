import Foundation

// Temps réel et anticipation (23/12/2026). Mesuré sur le vrai Mac : un coup d'échecs prenait 8 à 10 s (voir → réflexion →
// agir, puis des aller-retours de l'IA pour attendre le coup adverse). L'utilisateur veut une réflexion rapide et de
// l'anticipation, aux échecs comme partout (« l'anticipation doit être pour tout »).
//
// - `attendre_changement` : Orso surveille lui-même une zone, SANS l'IA (empreinte 160×100 en niveaux de gris environ
//   10 fois par seconde, `Mains.empreinte`), et rend l'image dès que la zone a changé puis ne bouge plus depuis 250 ms.
//   Référence : l'empreinte de la DERNIÈRE image vue par le cerveau (`Capture.empreinte`), pour ne jamais rater un
//   changement survenu pendant qu'il réfléchissait (il revient alors tout de suite). `quoi: fenetre` : la fenêtre lue en
//   texte (page qui charge). Interrompu par « stop » ou une précision de l'utilisateur.
// - Réponses préparées (`prevu`, sur attendre_changement, agir, agir_sur, ouvrir, terminal) : le cerveau écrit ses suites
//   AVANT d'attendre, Orso les lui redonne avec le résultat pour qu'il enchaîne sans tout réanalyser. Choix documenté :
//   Orso n'exécute jamais seul une suite préparée. Une vérification par pixels ne dit pas quel coup a été joué (la
//   surbrillance du coup précédent qui s'efface change aussi des cases) : jouer à l'aveugle serait rapide mais faux ;
//   le cerveau choisit sur l'image, en un seul `agir`.
// - Mode rapide : un second cerveau (Claude Code `--model haiku --effort low --fallback-model sonnet`, ClaudeCode.swift),
//   même destinataire que la conversation, choisi par l'intention (jeu, partie, échecs, joue, réflexes ; pas « vite » ni
//   « rapide » seuls : relecture du 23/12) ou par l'outil `mode_rapide` ; démarré à la demande (au besoin dès le début de la
//   phrase) et gardé chaud pour la conversation. Quand le principal reprend (dans la tâche ou à la suivante), il reçoit un
//   résumé de ce que le rapide a fait (outils, derniers coups, sa conclusion).
// - Après 3 `attendre_changement` de suite sans changement (ni action entre deux), l'outil est refusé : le cerveau conclut.
// - Mesures : irritant `latence_coup` (changement vu → action suivante, objectif < 2 s) et résumé de fin de tâche dans le
//   journal ; réactivité (fin de sa phrase → 1re action, 1er mot ; irritant `latence` au-delà de 2 s) et son résumé.
// - Préchauffage : le cerveau démarre dès un début de phrase nommé (« Orso, … ») ; anticipation silencieuse de la demande
//   suivante en fin de tâche, bornée : lecture seule de la fenêtre de l'appli de la tâche qui vient de finir (`regarder`,
//   `boutons`), abandonnée si l'appli au premier plan change ou s'il parle, au plus une fois toutes les 5 min, jamais sur
//   une appli de messagerie, de mail, de banque ou de mots de passe.

/// Suffixe de l'identifiant d'un cerveau rapide (« claude-code-rapide ») : il appartient à la conversation du principal.
public let SUFFIXE_RAPIDE = "-rapide"

/// Suivi d'une zone pour `attendre_changement` : d'abord un changement par rapport à la référence, puis la stabilité
/// (au moins deux lectures de suite sans mouvement, et `stableApres` secondes).
struct SuiviChangement {
    enum Etape: Equatable { case attend, change, stabilise, fini }
    let reference: [UInt8]
    /// Points changés au-delà desquels la zone « a changé » (ou « bouge encore »).
    let seuil: Int
    let stableApres: Double
    private(set) var detecte: Double?
    /// Part de la zone changée au moment de la détection (0…1).
    private(set) var part: Double = 0
    private(set) var derniere: [UInt8]
    private var stableDepuis = 0.0
    private var lecturesStables = 0

    init(reference: [UInt8], seuilPourcent: Double, stableApres: Double) {
        self.reference = reference
        seuil = max(1, Int((Double(max(reference.count, 1)) * seuilPourcent / 100).rounded()))
        self.stableApres = stableApres
        derniere = reference
    }

    /// Une empreinte lue à l'instant `t` (secondes depuis le début de l'attente).
    mutating func lire(_ e: [UInt8], a t: Double) -> Etape {
        guard detecte != nil else {
            let n = pointsChanges(reference, e)
            guard n > seuil else { return .attend }
            detecte = t
            part = Double(min(n, max(e.count, 1))) / Double(max(e.count, 1))
            derniere = e; stableDepuis = t; lecturesStables = 0
            return .change
        }
        if pointsChanges(derniere, e) > seuil {
            derniere = e; stableDepuis = t; lecturesStables = 0
            return .stabilise
        }
        derniere = e
        lecturesStables += 1
        return lecturesStables >= 2 && t - stableDepuis >= stableApres ? .fini : .stabilise
    }
}

/// Passage de main entre le cerveau de la conversation et son jumeau rapide (outil `mode_rapide`).
enum Bascule: Sendable {
    case versRapide(Cerveau)
    case versPrincipal
}

extension Pilote {
    static let PAS_ATTENTE = 0.1                 // une empreinte toutes les 100 ms
    static let STABLE_APRES = 0.25               // changé, puis immobile depuis 250 ms
    static let STABILISATION_MAX = 3.0           // une animation sans fin est rendue quand même
    static let DELAI_ATTENTE = 30.0, DELAI_ATTENTE_MAX = 120.0
    static let SEUIL_ATTENTE = 0.5               // % de la zone : un curseur qui clignote ne compte pas
    static let OBJECTIF_COUP = 2.0               // changement vu → coup suivant
    static let OBJECTIF_REACTION = 2.0           // fin de sa phrase → 1re action ou 1er mot
    static let MAX_COUPS_LENTS_NOTES = 5         // irritants `latence_coup` par tâche (le résumé dit le reste)
    /// Outils dont le résultat redonne au cerveau ses suites préparées (`prevu`).
    static let OUTILS_PREVU: Set<String> = ["attendre_changement", "agir", "agir_sur", "ouvrir", "terminal"]
    /// Anticipation silencieuse : lecture seule de la fenêtre active (celle de la tâche finie), quelques outils, une minute au plus.
    static let OUTILS_PREPARATION: Set<String> = ["regarder", "boutons"]
    static let MAX_OUTILS_PREPARATION = 6
    static let DUREE_ANTICIPATION = 60.0
    static let INTERVALLE_ANTICIPATION: TimeInterval = 300       // au plus une préparation toutes les 5 min
    /// Applis où rien ne se prépare jamais en silence : messagerie, mail, banque et paiement, mots de passe, santé, impôts.
    static let SANS_ANTICIPATION = Motif(#"\b(?:messages|imessage|whatsapp|telegram|signal|messenger|discord|slack|teams|skype|wechat|viber|"#
        + #"mail|mails|gmail|outlook|spark|airmail|thunderbird|protonmail|proton|courrier|mimestream|banque|bank|banking|boursorama|revolut|n26|"#
        + #"credit agricole|caisse d'epargne|societe generale|bnp|lcl|banque postale|fortuneo|hello bank|hsbc|monzo|qonto|lydia|paypal|wise|"#
        + #"binance|coinbase|kraken|ledger|trade republic|degiro|bourse|impots|ameli|doctolib|1password|bitwarden|dashlane|lastpass|keychain|"#
        + #"trousseau|mots de passe|passwords|wallet)\b"#)
    /// `attendre_changement` de suite sans aucun changement : au-delà, l'outil est refusé (le cerveau conclut).
    static let MAX_ATTENTES_VIDES = 3

    /// Note donnée au cerveau rapide avec la demande.
    static let NOTE_RAPIDE = "[Mode rapide] Tu es le cerveau rapide d'Orso pour cette tâche temps réel : agis tout de suite, "
        + "un coup = un seul `agir`, puis `attendre_changement` sur la même zone avec tes suites dans `prevu` ; aucune explication, "
        + "3 mots pour finir. Pour une analyse ou une explication, appelle `mode_rapide` (actif false)."

    static let DEMANDE_ANTICIPATION = "[Anticipation, en silence] La tâche est finie et l'utilisateur ne parle pas. Prépare en silence "
        + "ce qu'il te demandera probablement ensuite, pour répondre aussitôt s'il le demande (exemples : Netflix ouvert → repère 3 films "
        + "adaptés à ses goûts connus ; page web ouverte → lis-la ; code lancé → relis la sortie et repère l'erreur probable). "
        + "LECTURE SEULE et seulement la fenêtre de la tâche qui vient de finir : `regarder` et `boutons` ; aucune action, aucun envoi, "
        + "aucune question, 4 outils au plus. Termine par 3 lignes au plus : ce que tu as préparé. Rien de ceci n'est montré à l'utilisateur."

    // MARK: intention temps réel

    /// Mots d'une tâche temps réel (texte simplifié : minuscules, sans accents).
    /// « vite » et « rapide » seuls ne suffisent pas (« réponds vite », « ouvre Safari rapidement ») : un jeu, une partie, des réflexes.
    static let TEMPS_REEL = Motif(#"\b(?:jeux?|echecs?|dames|morpion|tetris|sudoku|reflexes?|temps reel|parties?|jou(?:e|es|er|ons|ez))\b"#)
    /// Les mêmes mots dans un autre sens : « joue la musique », « une partie du texte », « un jeu de données ».
    static let PAS_TEMPS_REEL = Motif(#"\b(?:jou(?:e|es|er|ons|ez)|mets|remets|lance|relance)\b(?:[ -]moi)?(?: (?:de la|la|le|les|une|un|des|ma|mon|mes|du|l'|cette|ce))? ?(?:musique|chansons?|playlists?|videos?|films?|series?|podcasts?|albums?|morceaux?|morceau|radio|sons?|titres?|episodes?)\b"#
        + #"|\bparties? (?:du|de la|des|de l'|de mon|de ma|de mes|de ton|de ta|de tes|de son|de sa|de ses|de ce|de cette|de ces|de notre|de votre)\b"#
        + #"|\bjeux? de (?:donnees|mots|lumieres?|cles|caracteres)\b"#)

    /// Une explication ou une question sur ce qui a été joué (« pourquoi tu as joué ce coup ? ») : pour le principal.
    static let EXPLICATION = Motif(#"\b(?:pourquoi|explique\w*|analyse\w*|qu'est-ce qui|comment (?:ca|as-tu|tu as|t'as))\b|\b(?:tu as|t'as|as-tu|tu avais) (?:joue|gagne|perdu|fait)\b"#)

    /// « Fais une partie d'échecs », « joue une partie », « teste mes réflexes » : le cerveau rapide mène la tâche.
    static func intentionRapide(_ texte: String) -> Bool {
        let s = simplifier(texte)
        guard TEMPS_REEL.trouve(s), !EXPLICATION.trouve(s), !DemandeAvis.estAvis(s) else { return false }
        return TEMPS_REEL.trouve(PAS_TEMPS_REEL.remplacer(s, par: " "))
    }

    static let SUITE_RAPIDE = Motif(#"(?:(?:et|allez|bon|ok|orso)[ ,]+)?(?:encore|rejoue|rejouons|on rejoue|revanche|une autre(?: partie)?|recommence|on recommence|on continue|continue|vas-y|vas y|go|plus vite|a toi|a ton tour|suivant|suivante|joue|nouvelle partie)\b.{0,30}"#)

    /// Après une tâche temps réel, une phrase courte qui la continue (« encore », « rejoue », « plus vite », « à toi ») ;
    /// une question (« pourquoi ce coup ? ») ou une autre demande (« ouvre mes mails ») revient au cerveau principal.
    static func suiteRapide(_ texte: String) -> Bool {
        let s = simplifier(texte)
        return !texte.contains("?") && s.split(separator: " ").count <= 6 && !DemandeAvis.estAvis(s) && SUITE_RAPIDE.entier(s)
    }

    func estRapide(_ c: Cerveau) -> Bool { c.identifiant.hasSuffix(SUFFIXE_RAPIDE) }

    /// L'identifiant de la conversation (le jumeau rapide appartient à celle de son principal).
    func idConversation(_ c: Cerveau) -> String {
        estRapide(c) ? String(c.identifiant.dropLast(SUFFIXE_RAPIDE.count)) : c.identifiant
    }

    /// Le cerveau qui mène le tour en cours (précisions, arrêt).
    var cerveauDuTour: Cerveau? { rapideActif ? (sessionRapide ?? session) : session }

    func premierTour(_ c: Cerveau) -> Bool { estRapide(c) ? !premierTourRapideFait : !premierTourFait }

    func marquerTourFait(_ c: Cerveau) {
        if estRapide(c) { premierTourRapideFait = true; rapideLe = horloge() } else { premierTourFait = true }
    }

    // MARK: cerveau rapide

    /// Le cerveau rapide de la conversation (gardé chaud), ou nil : pas de jumeau, politique, échec dans cette conversation.
    func prendreRapide(_ principal: Cerveau? = nil) async -> Cerveau? {
        guard !rapideIndisponible, let p = principal ?? session else { return nil }
        if let r = sessionRapide {
            if idConversation(r) == idConversation(p), iaPermise(r) { return r }
            await fermerRapide()
        }
        guard let r = await cerveaux.cerveauRapide(pour: p), iaPermise(r), r.fournisseurDistant == p.fournisseurDistant else { return nil }
        if let deja = sessionRapide { return deja }          // préparé entre-temps par un préchauffage
        sessionRapide = r
        premierTourRapideFait = false
        rapideLe = horloge()
        return r
    }

    func fermerRapide(indisponible: Bool = false) async {
        if indisponible { rapideIndisponible = true }
        rapidePrechauffe = false
        premierTourRapideFait = false
        guard let r = sessionRapide else { return }
        sessionRapide = nil
        await r.fermer()
    }

    /// Le cerveau rapide n'a pas pu démarrer (rien fait encore) : le principal reprend la même demande.
    static func repliRapidePermis(_ e: ErreurCerveau) -> Bool {
        ![.interrompu, .confidentialite, .budget].contains(e.sorte)
    }

    /// Outil `mode_rapide`.
    func outilModeRapide(_ actif: Bool) async -> [Bloc] {
        if actif {
            tempsReel = true
            if rapideActif { return [.texte("Déjà en mode rapide : continue, vite.")] }
            if let r = await prendreRapide() {
                bascule = .versRapide(r)
                if let p = r as? CerveauPrechauffable { Task { await p.prechauffer() } }   // il démarre pendant que le principal finit
                return [.texte("Le cerveau rapide prend la suite dès la fin de ton tour : termine MAINTENANT, sans autre outil, par « Je m'en occupe. »")]
            }
            return [.texte("Pas de cerveau rapide ici : continue toi-même, vite (un `agir` par coup, puis `attendre_changement`).")]
        }
        tempsReel = false
        if rapideActif {
            bascule = .versPrincipal
            return [.texte("Le cerveau principal reprend dès la fin de ton tour : termine maintenant en une phrase courte (où tu en es).")]
        }
        return [.texte("Mode rapide coupé.")]
    }

    /// Message pour le cerveau qui reprend la tâche en cours : la zone suivie (mêmes coordonnées) si elle existe.
    func messageRelais(_ consigne: String, _ note: String, _ c: Cerveau) async throws -> [Bloc] {
        let ctx = contexteConversation(consigne, premier: premierTour(c))
        if let z = zoneSuivie, c.prend_images, decision(c, [.d1, .d2, .d3]).ok, let img = try? await mains.capturerStable(zone: z) {
            retenirZone(img, z)
            return [.texte((ctx.isEmpty ? "" : "[Contexte]\n\(ctx)\n\n") + "[Demande]\n\(consigne)\n\n\(note)\n\n"
                           + "[Zone suivie] Les coordonnées de `agir` sont celles de cette image ; `attendre_changement` la surveille."),
                    .image(jpeg: img.jpeg)]
        }
        return try await premierMessage(ctx, consigne + "\n\n" + note, c)
    }

    /// Ce que le cerveau rapide vient de faire, en une ligne (redonné au principal quand il reprend la main).
    func noterGesteRapide(_ nom: String, _ a: [String: Any], _ r: [Bloc]) {
        outilsRapide += 1
        var d = nom
        switch nom {
        case "agir":
            let actions = ((a["actions"] as? [Any]) ?? []).compactMap { $0 as? [String: Any] }
            d += " : " + actions.prefix(4).map { x -> String in
                let c = (x["coordinate"] as? [Any])?.compactMap(nombreDe).map { String(Int($0)) }.joined(separator: ",")
                return (texteDe(x["nom"]) ?? "?") + (c.map { " (\($0))" } ?? "") + (texteDe(x["text"]).map { " « \($0.prefix(20)) »" } ?? "")
            }.joined(separator: ", ") + (actions.count > 4 ? "…" : "")
        case "agir_sur":
            let etapes = ((a["etapes"] as? [Any]) ?? []).compactMap { $0 as? [String: Any] }
            d += " : " + etapes.prefix(4).map { e in (texteDe(e["action"]) ?? "?") + (nombreDe(e["ref"]).map { " [\(Int($0))]" } ?? "") }.joined(separator: ", ")
        case "ouvrir": d += " « \((texteDe(a["cible"]) ?? "").prefix(60)) »"
        case "terminal": d += " « \((texteDe(a["commande"]) ?? "").prefix(60)) »"
        case "attendre_changement", "voir", "regarder":
            if case .texte(let t)? = r.first { d += " → " + String(t.prefix(70)) }
        default: break
        }
        journalRapide.append(d)
        if journalRapide.count > 30 { journalRapide.removeFirst(journalRapide.count - 30) }
    }

    /// Résumé de ce que le cerveau rapide a fait : nombre d'outils par sorte, ses dernières actions, sa conclusion.
    func resumeDuRapide(conclusion: String?) -> String {
        var compte: [String: Int] = [:]
        for l in journalRapide { compte[String(l.prefix { $0 != " " }), default: 0] += 1 }
        let sortes = compte.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map { "\($0.key) ×\($0.value)" }.joined(separator: ", ")
        var t = "Le cerveau rapide a appelé \(outilsRapide) outil(s)" + (sortes.isEmpty ? "" : " (\(sortes))")
        if !journalRapide.isEmpty { t += " ; ses dernières actions : " + journalRapide.suffix(5).joined(separator: " ; ") }
        if let c = conclusion?.trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty { t += " ; il a conclu : « \(c.prefix(200)) »" }
        return String(t.prefix(900)) + "."
    }

    // MARK: préchauffage

    /// Dès un début de phrase nommé (« Orso, … ») : le cerveau de la conversation démarre (processus, consignes, outils)
    /// pendant qu'il finit sa phrase ; une intention temps réel démarre aussi le cerveau rapide. Rien de sa phrase n'est envoyé.
    func prechaufferSelon(_ texte: String) {
        if horloge().timeIntervalSince(prechauffeLe) > 60 {
            prechauffeLe = horloge()
            Task { [weak self] in await self?.prechaufferPrincipal(texte) }
        }
        if !rapidePrechauffe, !rapideIndisponible, sessionRapide == nil, Pilote.intentionRapide(texte) {
            rapidePrechauffe = true
            Task { [weak self] in await self?.prechaufferRapide(texte) }
        }
    }

    func prechaufferPrincipal(_ texte: String) async {
        guard let c = await cerveauDisponible(texte), iaPermise(c), let p = c as? CerveauPrechauffable else { return }
        if session.map({ $0 !== c }) ?? true {       // pas encore la conversation : refermé s'il ne sert pas (entretenir)
            prechauffe = c
            prechauffeLe = horloge()
        }
        await p.prechauffer()
    }

    func prechaufferRapide(_ texte: String) async {
        guard let c = await cerveauDisponible(texte), iaPermise(c), let r = await prendreRapide(c),
              let p = r as? CerveauPrechauffable else { rapidePrechauffe = false; return }
        rapideLe = horloge()
        await p.prechauffer()
    }

    // MARK: attendre_changement

    /// Secondes écoulées depuis `d`, à l'échelle des pauses (réduites en test).
    func ecoule(_ d: Date) -> Double { Date().timeIntervalSince(d) / max(rythme, 1e-6) }

    func attendreChangement(_ a: [String: Any]) async throws -> [Bloc] {
        // 3 attentes de suite sans rien voir changer (partie finie, page bloquée) : on n'attend plus, on conclut
        if attentesVides >= Pilote.MAX_ATTENTES_VIDES {
            irritants.noter("attente_vide", "\(attentesVides) attendre_changement de suite sans changement : refusé, le cerveau conclut")
            return [.texte("Non exécuté : \(attentesVides) attentes de suite sans aucun changement. N'attends plus : conclus la tâche "
                           + "maintenant et dis en une phrase où tu en es (partie finie, page bloquée, rien ne bouge).")]
        }
        let delai = min(max(nombreDe(a["delai_max_s"]) ?? Pilote.DELAI_ATTENTE, 0.2), Pilote.DELAI_ATTENTE_MAX)
        let seuil = min(max(nombreDe(a["seuil"]) ?? Pilote.SEUIL_ATTENTE, 0.01), 50)
        if texteDe(a["quoi"]) == "fenetre" { return try await attendreFenetre(delai: delai) }
        if let refus = await refusImage() { return [.texte(refus)] }
        var rect = zoneSuivie
        if let brut = a["zone"] {
            let r = (brut as? [Any])?.compactMap(nombreDe) ?? []
            guard r.count == 4 else { throw ErreurOutil("zone : x0, y0, x1, y1 (pixels de la dernière capture entière)") }
            guard let base = captureEntiere else { throw ErreurOutil("appelle d'abord `voir` sans zone : la zone se lit sur l'écran entier") }
            rect = try zoneSur(base, r)
        }
        // référence : ce que le cerveau a vu en dernier (un changement pendant sa réflexion n'est jamais raté)
        let reference: [UInt8]
        if let v = empreinteVue, v.zone == rect { reference = v.empreinte } else { reference = try await mains.empreinte(zone: rect) }
        var suivi = SuiviChangement(reference: reference, seuilPourcent: seuil, stableApres: Pilote.STABLE_APRES)
        let debut = Date()
        var interrompue = false
        attente: while true {
            try verifier()
            if !precisions.isEmpty { interrompue = true; break }         // il vient de préciser : le cerveau doit le lire
            let t0 = Date()
            let e = try await mains.empreinte(zone: rect)
            let t = ecoule(debut)
            switch suivi.lire(e, a: t) {
            case .attend:
                if t >= delai { break attente }
            case .change:
                changementVuLe = horloge()
            case .stabilise:
                if let d = suivi.detecte, t - d >= Pilote.STABILISATION_MAX { break attente }
            case .fini:
                break attente
            }
            let reste = Pilote.PAS_ATTENTE - ecoule(t0)
            if reste > 0 { try await pause(reste) }
        }
        let img = try await mains.capturerStable(zone: rect)
        if let r = rect { retenirZone(img, r) } else { retenirCaptureEntiere(img) }
        if img.empreinte == nil { empreinteVue = (rect, suivi.derniere) }
        attentesVides = suivi.detecte == nil && !interrompue ? attentesVides + 1 : 0
        let (quoi, tel) = rect == nil ? ("l'écran", "tel qu'il est") : ("la zone", "telle qu'elle est")
        var t: String
        if suivi.detecte != nil {
            t = "Changé (" + String(format: "%.1f", suivi.part * 100) + " % de \(quoi)) : voici \(quoi), mêmes coordonnées pour `agir`."
        } else if interrompue {
            t = "Attente interrompue : l'utilisateur vient de préciser quelque chose. Voici \(quoi) \(tel)."
        } else {
            t = "Rien n'a changé en \(Int(delai.rounded())) s : voici \(quoi) \(tel)."
        }
        if interrompue && suivi.detecte != nil { t += " (Attente coupée par une précision de l'utilisateur.)" }
        return [.texte(t), .image(jpeg: img.jpeg)]
    }

    /// `quoi: fenetre` : la fenêtre active lue en texte, rendue dès qu'elle a changé et ne bouge plus (page qui charge).
    func attendreFenetre(delai: Double) async throws -> [Bloc] {
        let avant: Photo
        if let v = vueDerniere { avant = v } else { avant = try await lireVue() }
        func cle(_ p: Photo) -> String { p.cle + "\u{1}" + p.lignes().map(\.1).joined(separator: "\n") }
        let reference = cle(avant)
        let debut = Date()
        var derniere = avant, change = false, interrompue = false
        var stableDepuis = 0.0, stables = 0
        while true {
            try verifier()
            if !precisions.isEmpty { interrompue = true; break }
            let t0 = Date()
            let v = try await mains.lireFenetre()
            if v.privee { throw ErreurOutil("fenêtre privée au premier plan : seul l'utilisateur peut y agir") }
            let p = Photo(v)
            let t = ecoule(debut)
            if !change {
                if cle(p) != reference {
                    change = true
                    changementVuLe = horloge()
                    derniere = p; stableDepuis = t; stables = 0
                } else if t >= delai { derniere = p; break }
            } else if cle(p) != cle(derniere) {
                derniere = p; stableDepuis = t; stables = 0
            } else {
                derniere = p
                stables += 1
                if stables >= 2 && t - stableDepuis >= Pilote.STABLE_APRES { break }
            }
            if change, t - stableDepuis >= Pilote.STABILISATION_MAX { break }
            let reste = Pilote.PAS_ATTENTE * 1.5 - ecoule(t0)            // lire l'arbre d'accessibilité coûte plus qu'une empreinte
            if reste > 0 { try await pause(reste) }
        }
        montrer(derniere)
        attentesVides = !change && !interrompue ? attentesVides + 1 : 0
        if change { return [.texte("La fenêtre a changé :\n" + Photo.difference(avant, derniere))] }
        let debutTexte = interrompue ? "Attente interrompue : l'utilisateur vient de préciser quelque chose." : "Rien n'a changé en \(Int(delai.rounded())) s."
        return [.texte(debutTexte + " Fenêtre active :\n" + derniere.texte())]
    }

    /// Ce que le cerveau a vu de cette zone (référence de `attendre_changement`, mêmes coordonnées pour `agir`).
    func retenirZone(_ img: Capture, _ r: Rectangle) {
        derniereCapture = img
        zoneSuivie = r
        empreinteVue = img.empreinte.map { (zone: Optional(r), empreinte: $0) }
    }

    // MARK: mesures

    /// Une action arrive après un changement vu par `attendre_changement` : le temps de réaction du cerveau.
    func noterCoup(_ d: Double) {
        latencesCoups.append(d)
        guard d > Pilote.OBJECTIF_COUP, coupsLentsNotes < Pilote.MAX_COUPS_LENTS_NOTES else { return }
        coupsLentsNotes += 1
        irritants.noter("latence_coup", String(format: "%.1f s entre le changement vu et l'action suivante (objectif < 2 s)", d)
                        + (rapideActif ? ", cerveau rapide" : "") + (testEnCours ? " (essai)" : ""))
    }

    /// Fin de tâche : résumé des coups dans le journal (et irritant si la moyenne dépasse l'objectif).
    func resumerCoups() {
        guard !latencesCoups.isEmpty else { return }
        let n = latencesCoups.count, moyenne = latencesCoups.reduce(0, +) / Double(n), maxi = latencesCoups.max() ?? 0
        let ligne = String(format: "latence_coup : %d coup(s), moyenne %.1f s, max %.1f s (objectif < 2 s)", n, moyenne, maxi)
            + (rapideUtilise ? ", cerveau rapide" : "") + (testEnCours ? " (essai)" : "")
        journal.ecrire(ligne)
        if moyenne > Pilote.OBJECTIF_COUP { irritants.noter("latence_coup", "résumé de la tâche : " + ligne) }
    }

    /// Ce qu'Orso montre après sa phrase : 1re action et 1er mot (mot = réponse, information, « C'est noté. »).
    func mesurerReaction(_ qui: Qui) {
        guard qui != .toi, let t = attenteReaction else { return }
        let d = max(0, horloge().timeIntervalSince(t))
        let premiere = reactionAction == nil && reactionMot == nil
        if qui == .action { if reactionAction == nil { reactionAction = d } } else if reactionMot == nil { reactionMot = d }
        if premiere, d > Pilote.OBJECTIF_REACTION {
            irritants.noter("latence", String(format: "%.1f s avant la première réaction (", d) + (qui == .action ? "1re action" : "1er mot")
                            + ", objectif < 2 s)" + (testEnCours ? " (essai)" : ""))
        }
        if reactionAction != nil && reactionMot != nil { attenteReaction = nil }
    }

    /// Fin de tâche : la réactivité de cette demande, et la moyenne de la conversation, dans le journal.
    func resumerReaction() {
        guard reactionAction != nil || reactionMot != nil else { return }
        reactions.append((reactionAction, reactionMot))
        if reactions.count > 50 { reactions.removeFirst(reactions.count - 50) }
        func f(_ x: Double?) -> String { x.map { String(format: "%.1f s", $0) } ?? "—" }
        let actions = reactions.compactMap(\.action), mots = reactions.compactMap(\.mot)
        func moy(_ v: [Double]) -> String { v.isEmpty ? "—" : String(format: "%.1f s (max %.1f s)", v.reduce(0, +) / Double(v.count), v.max() ?? 0) }
        journal.ecrire("réactivité : 1re action \(f(reactionAction)), 1er mot \(f(reactionMot)) ; sur \(reactions.count) demande(s) : "
                       + "1re action \(moy(actions)), 1er mot \(moy(mots)) (objectif < 2 s)" + (testEnCours ? " (essai)" : ""))
        reactionAction = nil; reactionMot = nil
    }

    // MARK: anticipation de la demande suivante

    /// Réglage : préparer en silence la demande suivante (activé par l'app ; ~/.pilote-mac/sans_anticipation le coupe).
    public func reglerAnticipation(_ oui: Bool) { anticipationPermise = oui }

    var anticipationCoupee: Bool { FileManager.default.fileExists(atPath: dossier.appendingPathComponent("sans_anticipation").path) }

    /// Fin d'une tâche réussie : une seule préparation silencieuse, si la politique permet déjà ce cerveau sans rien
    /// demander (jamais de question, jamais d'action visible, jamais d'envoi), au plus une fois toutes les 5 min, et
    /// seulement sur l'appli de la tâche qui vient de finir quand ce n'est ni une messagerie, ni un mail, ni une banque.
    func peutAnticiper(reussi: Bool, ignoree: Bool, reponse: String) async -> Bool {
        guard anticipationPermise, !anticipationCoupee, reussi, !ignoree, !testEnCours, !arrete, suite.isEmpty,
              actionsFaites > 0, !tempsReel, !rapideUtilise, !reponse.trimmingCharacters(in: .whitespaces).hasSuffix("?"),
              horloge().timeIntervalSince(derniereAnticipation) >= Pilote.INTERVALLE_ANTICIPATION,
              let s = session, iaPermise(s), decision(s, [.d1, .d2]).ok else { return false }
        guard let devant = await systeme.appliDevant() else { return false }        // sans appli connue, pas de borne : rien
        let nom = simplifier([devant.nom, devant.titre, devant.bundle, vueDerniere?.appli ?? "", vueDerniere?.fenetre ?? ""].joined(separator: " "))
        guard !Pilote.SANS_ANTICIPATION.trouve(nom) else {
            journal.ecrire("anticipation : pas sur cette appli (messagerie, mail ou banque)")
            return false
        }
        appliAnticipee = devant
        return true
    }

    /// La même appli qu'à la fin de la tâche (nom et paquet) : sinon la préparation s'arrête.
    func memeAppli(_ d: AppliDevant?) -> Bool {
        guard let a = appliAnticipee, let d else { return false }
        return d.nom == a.nom && d.bundle == a.bundle
    }

    func lancerAnticipation() {
        guard let s = session else { return }
        anticipant = true
        outilsPreparation = 0
        preparation = nil
        derniereAnticipation = horloge()
        let n = numeroPhrase
        anticipation = Task { [weak self] in await self?.anticiper(s, n) }
    }

    func anticiper(_ s: Cerveau, _ n: Int) async {
        let delai = Pilote.DUREE_ANTICIPATION * max(rythme, 0.01)
        tourAnticipation = true
        let tour = Task { [weak self] () -> String? in
            guard let self else { return nil }
            return try? await s.tour([.texte(Pilote.DEMANDE_ANTICIPATION)], outils: self, surTexte: { _ in })
        }
        // l'appli au premier plan change : la préparation est abandonnée aussitôt (elle ne vaut que pour cette fenêtre)
        let guet = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(max(0.02, 0.5 * (await self?.rythme ?? 1)) * 1e9))
                guard let self, await self.tourAnticipation, await self.anticipant else { return }
                let devant = await self.systeme.appliDevant()
                if await !self.memeAppli(devant) { await self.abandonnerAnticipation("l'appli au premier plan a changé"); return }
            }
        }
        var r = await course(delai: delai) { await tour.value } ?? nil
        guet.cancel()
        if r == nil {                                              // trop long : coupé, et on attend la fin de son tour
            anticipant = false
            await s.interrompre()
            _ = await tour.value
            r = nil
        }
        tourAnticipation = false
        let devant = await systeme.appliDevant()
        let garde = anticipant && numeroPhrase == n && memeAppli(devant)
        anticipant = false
        guard garde, let t = r?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else {
            return journal.ecrire("anticipation : rien gardé")
        }
        preparation = (String(t.prefix(600)), horloge())
        journal.ecrire("anticipation : \(t.count) caractères préparés en silence, \(outilsPreparation) outil(s)")
    }

    /// La préparation s'arrête et rien n'en est gardé (appli changée).
    func abandonnerAnticipation(_ pourquoi: String) async {
        guard anticipant else { return }
        anticipant = false
        journal.ecrire("anticipation : abandonnée (\(pourquoi))")
        await session?.interrompre()
    }

    /// Il reparle : la préparation en cours s'arrête (ce qu'elle a déjà lu reste dans la conversation du cerveau).
    func annulerAnticipation() async {
        guard anticipant else { return }
        anticipant = false
        journal.ecrire("anticipation : annulée (l'utilisateur parle)")
        await session?.interrompre()
    }

    /// Avant un nouveau tour du même cerveau : la préparation est finie (un cerveau ne mène qu'un tour à la fois).
    func attendreFinAnticipation() async {
        guard let t = anticipation else { return }
        anticipation = nil
        if await course(delai: 5, { await t.value; return true }) == nil {
            await session?.interrompre()                           // pas encore fini : interrompu à nouveau
            _ = await course(delai: 10) { await t.value; return true }
        }
    }
}
