import Foundation

// Les outils d'Orso appelés par les cerveaux. Toutes les protections sont ici, indépendantes de l'IA :
// autorisations macOS manquantes, fenêtres privées, confidentialité (captures D3, sorties D2), accords pour
// envoyer/publier/supprimer/acheter/installer, anti-fuite, mots de passe jamais tapés, codes seulement dictés.

let SANS_EFFET: Set<String> = ["wait", "mouse_move"]
let OUTILS_ACTION: Set<String> = ["agir_sur", "agir", "ouvrir", "terminal", "ecrire_fichier"]

func texteDe(_ v: Any?) -> String? {
    switch v {
    case let s as String: return s
    case let n as NSNumber: return n.stringValue
    default: return nil
    }
}
func boolDe(_ v: Any?) -> Bool {
    switch v {
    case let b as Bool: return b
    case let n as NSNumber: return n.boolValue
    case let s as String: return ["true", "oui", "1"].contains(s.lowercased())
    default: return false
    }
}
func nombreDe(_ v: Any?) -> Double? {
    switch v {
    case let n as NSNumber: return n.doubleValue
    case let s as String: return Double(s.trimmingCharacters(in: CharacterSet(charactersIn: "[] ")))
    default: return nil
    }
}

extension Pilote {

    public func appeler(_ nom: String, argumentsJSON: String) async throws -> [Bloc] {
        let a = ((try? JSONSerialization.jsonObject(with: Data(argumentsJSON.utf8))) as? [String: Any]) ?? [:]
        // un changement vu par `attendre_changement`, puis l'action suivante : le temps de réaction du cerveau
        if actif, OUTILS_ACTION.contains(nom), let t = changementVuLe {
            changementVuLe = nil
            noterCoup(max(0, horloge().timeIntervalSince(t)))
        }
        enOutil += 1
        // latence par tour : réflexion de l'IA depuis le dernier résultat (ou le début du tour), puis durée de l'outil
        let debut = horloge()
        let reflexion = (finOutil ?? debutTour).map { debut.timeIntervalSince($0) } ?? 0
        defer {
            enOutil -= 1
            finOutil = horloge()
            mesuresTour.append((nom, horloge().timeIntervalSince(debut), max(0, reflexion)))
        }
        do {
            dernierOutilEchoue = false
            var r = try await outil(nom, a)
            if nom != "ignorer" { actionsFaites += 1 }          // une réponse vide après un outil n'est pas « pas pour moi »
            if OUTILS_ACTION.contains(nom) { attentesVides = 0 }  // une action entre deux attentes : elles ne sont plus « de suite »
            if rapideActif && !(tourAnticipation && !enTour) { noterGesteRapide(nom, a, r) }
            if case .texte(let t)? = r.first, t.hasPrefix("BLOQUÉ") { irritants.noter("bloque", "\(nom) : \(t)") }
            // ses suites préparées avant d'attendre : redonnées avec le résultat, pour enchaîner sans tout réanalyser
            if Pilote.OUTILS_PREVU.contains(nom), let p = texteDe(a["prevu"])?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty {
                r.append(.texte("Tes suites préparées : \(p.prefix(800))\nEnchaîne tout de suite sur celle qui correspond, sans tout réanalyser."))
            }
            if !precisions.isEmpty {         // ce que l'utilisateur vient de préciser, au cas où le cerveau ne l'a pas encore vu
                r.append(.texte(precisions.map { "[Précision de l'utilisateur] \($0)" }.joined(separator: "\n")))
                precisions.removeAll()
            }
            return r
        } catch {
            rejouable = false            // une méthode qui a trébuché n'est pas apprise
            dernierOutilEchoue = true
            if error is Interrompu { throw ErreurOutil("Arrêté par l'utilisateur.") }
            irritants.noter("outil_echec", "\(nom) : \(error)")
            throw error
        }
    }

    func outil(_ nom: String, _ a: [String: Any]) async throws -> [Bloc] {
        // préparation silencieuse de la demande suivante (TempsReel.swift) : lecture seule, quelques outils. Tant que le
        // tour de la tâche suivante n'a pas commencé (`enTour`), un appel vient forcément du tour de préparation.
        let enPreparation = tourAnticipation && !enTour
        guard actif || enPreparation else { throw ErreurOutil("aucune tâche en cours") }
        if enPreparation {
            guard anticipant else { throw ErreurOutil("Préparation annulée (l'utilisateur parle ou a changé d'appli). Termine maintenant, sans rien faire.") }
            guard Pilote.OUTILS_PREPARATION.contains(nom) else {
                throw ErreurOutil("Non exécuté : préparation en silence, lecture seule de la fenêtre de la tâche (regarder, boutons). Termine maintenant.")
            }
            // seulement la fenêtre de l'appli de la tâche qui vient de finir : l'appli a changé, la préparation s'arrête
            guard memeAppli(await systeme.appliDevant()) else {
                await abandonnerAnticipation("l'appli au premier plan a changé")
                throw ErreurOutil("Préparation annulée : l'appli au premier plan a changé. Termine maintenant, sans rien faire.")
            }
            outilsPreparation += 1
            guard outilsPreparation <= Pilote.MAX_OUTILS_PREPARATION else { throw ErreurOutil("Assez préparé : termine maintenant en 3 lignes.") }
        }
        guard let requis = Consignes.requis[nom] else { throw ErreurOutil("outil inconnu : \(nom)") }
        let manque = requis.filter { a[$0] == nil }
        if !manque.isEmpty { throw ErreurOutil("il manque : " + manque.joined(separator: ", ")) }
        try verifier()
        if OUTILS_ACTION.contains(nom), !precisions.isEmpty {
            let p = precisions.joined(separator: " / ")
            precisions.removeAll()
            throw ErreurOutil("Non exécuté : l'utilisateur vient de préciser « \(p) ». Tiens-en compte avant d'agir.")
        }
        // attendre la fenêtre en texte n'a besoin que de l'accessibilité, comme `regarder`
        let besoin = nom == "attendre_changement" && texteDe(a["quoi"]) == "fenetre" ? "regarder" : nom
        if !["demander_accord", "se_souvenir", "chercher", "terminal", "ecrire_fichier", "ignorer", "mode_rapide"].contains(nom),
           let m = await systeme.autorisationManquante(outil: besoin) {
            if enPreparation { return [.texte("BLOQUÉ PAR MACOS : termine sans rien dire.")] }
            dire(.systeme, m)
            return [.texte("BLOQUÉ PAR MACOS : \(m) Ne dis pas qu'il n'y a pas de fenêtre : tu ne peux simplement pas la voir. "
                           + "Dis-le à l'utilisateur en une phrase courte et arrête-toi.")]
        }
        switch nom {
        case "voir", "zoomer":
            if let refus = await refusImage() { return [.texte(refus)] }
            if nom == "zoomer" {
                let r = (a["region"] as? [Any])?.compactMap(nombreDe) ?? []
                guard r.count == 4 else { throw ErreurOutil("region : x0, y0, x1, y1") }
                return [.image(jpeg: try await mains.capturer(zone: try zoneEcran(r)).jpeg)]
            }
            // `zone` : seulement cette partie de l'écran (plateau de jeu…), à sa taille réelle : image plus petite,
            // envoyée plus vite ; les coordonnées de `agir` deviennent celles de cette image
            if let brut = a["zone"] {
                let r = (brut as? [Any])?.compactMap(nombreDe) ?? []
                guard r.count == 4 else { throw ErreurOutil("zone : x0, y0, x1, y1 (pixels de la dernière capture entière)") }
                guard let base = captureEntiere else { throw ErreurOutil("appelle d'abord `voir` sans zone : la zone se lit sur l'écran entier") }
                let rect = try zoneSur(base, r)
                let img = try await mains.capturerZone(rect)
                retenirZone(img, rect)
                return [.texte("Zone \(img.largeur)x\(img.hauteur) : les coordonnées de `agir` sont maintenant celles de cette image. "
                               + "Pour suivre la même zone, redonne la même `zone` ; `voir` sans zone revient à l'écran entier."),
                        .image(jpeg: img.jpeg)]
            }
            let img = try await mains.capturer(zone: nil)
            retenirCaptureEntiere(img)
            return [.image(jpeg: img.jpeg)]
        case "regarder":
            let photo = try await lireVue()
            var r: [Bloc] = [.texte(photo.texte(filtre: texteDe(a["filtre"])))]
            if photo.pauvre, session?.prend_images ?? false, await refusImage() == nil, let img = try? await mains.capturer(zone: nil) {
                retenirCaptureEntiere(img)
                r.append(.image(jpeg: img.jpeg))
            }
            return r
        case "boutons":
            let photo = try await lireVue()
            let lignes = photo.actifs.filter { !$0.nom.isEmpty }.map { n -> String in
                let p = versImage(n.centre)
                return "[\(n.ref)] \(ROLES_AX[n.role] ?? n.role) « \(n.nom.prefix(80)) »" + (p.map { " (\(Int($0.x)), \(Int($0.y)))" } ?? "")
            }
            return [.texte(lignes.isEmpty ? "Cette fenêtre n'expose rien : utilise la capture." : lignes.joined(separator: "\n"))]
        case "demander_accord":
            let ok = await demander(String((texteDe(a["action"]) ?? "").prefix(1000)))
            return [.texte(ok ? "Accord donné." : "Refusé. Ne le fais pas, ni par un autre moyen.")]
        case "ignorer":
            // la phrase ne lui était pas adressée (film, télé, quelqu'un d'autre) : rien ne s'affiche ni ne se dit. Seulement
            // pour une phrase entendue sans le nom d'Orso, avant toute action, hors d'une tâche en cours ; jamais un texte tapé
            guard peutIgnorer else {
                let pourquoi = !phraseIgnorable ? "cette phrase t'est adressée (écrite au clavier, ou dite avec ton nom)"
                    : actionsFaites > 0 ? "tu as déjà agi dans cette tâche" : "l'utilisateur t'a parlé pendant la tâche"
                return [.texte("Non : \(pourquoi). Réponds-lui normalement, en une phrase courte.")]
            }
            ignoree = true
            return [.texte("Compris : rien ne sera affiché ni dit. Termine maintenant, sans aucun texte.")]
        case "ecrire_fichier":
            return try await ecrireFichier(a)
        case "se_souvenir":
            let t = texteDe(a["texte"]) ?? ""
            if testEnCours { return [.texte("(essai) rien n'est retenu par le canal d'essai.")] }
            // la consigne de l'utilisateur a déjà été enregistrée avec SES mots (Comportement.swift) : pas de doublon reformulé
            if !consignesTache.isEmpty, Memoire.COMPORTEMENT.trouve(simple(t)) {
                return [.texte("Déjà enregistré avec ses mots (Orso a affiché « C'est noté. ») : applique-la, n'en reparle pas.")]
            }
            // appliqué tout de suite seulement si la note reprend les mots que l'utilisateur vient de dire ET porte
            // sur le comportement d'Orso (rien de sensible) ; sinon (fait personnel, méthode du cerveau, texte lu à
            // l'écran) elle attend sa validation dans Mémoire. La bulle montre toujours le texte retenu.
            let direct = Memoire.appliqueeDirectement(t, paroles: paroles)
            // « réponds plus court » sans « toujours », « à chaque fois », « désormais »… : pour cette demande seulement,
            // jamais une préférence permanente (même reprise par le cerveau)
            let consignes = paroles.compactMap { ConsigneUtilisateur.detecter($0) }
            if direct, texteDe(a["sorte"]) != "methode", !consignes.isEmpty, consignes.allSatisfy({ !$0.durable }) {
                return [.texte("Pas retenu : il l'a dit pour cette demande seulement (sans « toujours », « à chaque fois », « désormais »…). "
                               + "Applique-le maintenant, sans le garder ni en reparler.")]
            }
            let note: Memoire.Note
            do {
                note = try memoire.ajouter(t, sorte: texteDe(a["sorte"]) == "methode" ? "methode" : "preference", valide: direct, auto: direct)
            } catch { return [.texte("Pas retenu : \(error).")] }
            let montre = String(note.texte.prefix(200)) + (note.texte.count > 200 ? "…" : "")
            if direct {
                dire(.systeme, "C'est noté.")
                return [.texte("Retenu et appliqué dès maintenant (Orso a déjà affiché « C'est noté. » : n'en reparle pas).")]
            }
            dire(.systeme, "Noté, à valider dans Mémoire : \(montre)")
            return [.texte("Gardé de côté jusqu'à ce que l'utilisateur le valide dans Mémoire (ce n'est pas une consigne qu'il vient de te "
                           + "donner avec ses mots, ou c'est un souvenir personnel). N'en reparle pas.")]
        case "chercher":
            let trouves = try await mains.chercher(texteDe(a["quoi"]) ?? "")
            return [.texte(trouves.isEmpty ? "Rien trouvé. Essaie un autre mot." : trouves.prefix(12).joined(separator: "\n"))]
        case "ranger":
            let garder = (texteDe(a["garder"]) ?? "").split(whereSeparator: { ",;".contains($0) })
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            let r = try await mains.ranger(garder: garder)
            if !r.isEmpty && !r.hasPrefix("Rien") { dire(.action, "ranger : \(r)") }
            return [.texte(r.isEmpty ? "Rien à ranger." : r)]
        case "agir_sur":
            let etapes = ((a["etapes"] as? [Any]) ?? []).compactMap { $0 as? [String: Any] }.map {
                Etape(ref: nombreDe($0["ref"]).map { Int($0) }, action: texteDe($0["action"]) ?? "", texte: texteDe($0["texte"]) ?? "")
            }
            return try await agirSur(etapes)
        case "agir":
            rejouable = false            // des coordonnées ne se rejouent pas de façon sûre
            return try await agir(((a["actions"] as? [Any]) ?? []).compactMap { $0 as? [String: Any] })
        case "ouvrir":
            return try await ouvrir(texteDe(a["cible"]) ?? "")
        case "terminal":
            return try await terminal(a)
        case "attendre_changement":
            return try await attendreChangement(a)
        case "mode_rapide":
            return await outilModeRapide(boolDe(a["actif"]))
        default:
            throw ErreurOutil("outil inconnu : \(nom)")
        }
    }

    /// nil si une capture peut partir vers le cerveau de la conversation, sinon le texte « BLOQUÉ » à lui renvoyer.
    func refusImage() async -> String? {
        if let s = session, !s.prend_images { return "BLOQUÉ : ce cerveau ne lit pas les images. Travaille avec `regarder` (texte)." }
        if tourAnticipation && !enTour {     // préparation silencieuse : jamais de question, seulement ce qui est déjà permis
            return decision(session, [.d1, .d2, .d3]).ok ? nil : "BLOQUÉ : pas de capture pendant la préparation en silence ; travaille en texte."
        }
        let nom = session?.fournisseurDistant.map(nomFournisseur) ?? "l'IA"
        if await obtenir([.d1, .d2, .d3], session, "envoyer une capture de l'écran à \(nom)") { return nil }
        return "BLOQUÉ PAR LA CONFIDENTIALITÉ : l'utilisateur n'a pas autorisé l'envoi de captures. "
            + "Travaille avec `regarder` (texte) ; si c'est impossible, dis-le en une phrase et arrête-toi."
    }

    // MARK: fenêtre

    func lireVue() async throws -> Photo {
        try verifier()
        let v = try await mains.lireFenetre()
        if v.privee {
            throw ErreurOutil("fenêtre privée au premier plan : seul l'utilisateur peut y agir. Demande-lui, ou ouvre une autre appli")
        }
        return montrer(Photo(v))
    }

    /// Ce que le cerveau a vu : la référence vaut pour cet élément, à cet endroit.
    @discardableResult
    func montrer(_ p: Photo) -> Photo {
        vueDerniere = p
        for n in p.actifs { vus[n.ref] = n.centre }
        return p
    }

    /// Attend que la fenêtre cesse de changer (une page qui charge), puis renvoie ce qu'elle montre.
    func stabiliser(maxi: Double = 3) async throws -> (Photo, VueFenetre) {
        let fin = Date().addingTimeInterval(maxi * max(rythme, 0.01))
        try await pause(0.15)
        var avant: String?
        while true {
            try verifier()
            let v = try await mains.lireFenetre()
            let p = Photo(v)
            let empreinte = p.cle + "\u{1}" + p.lignes().map(\.1).joined(separator: "\n")
            if empreinte == avant || Date() > fin {
                if v.privee { throw ErreurOutil("fenêtre privée au premier plan : seul l'utilisateur peut y agir") }
                return (p, v)
            }
            avant = empreinte
            try await pause(0.25)
        }
    }

    /// Le nœud vivant désigné par [ref], relu à l'instant. Jamais un autre à sa place.
    func retrouver(_ ref: Int) async throws -> (Noeud, VueFenetre) {
        guard let vu = vus[ref] else { throw ErreurOutil("référence [\(ref)] inconnue : relis l'écran avec `regarder`") }
        let v = try await mains.lireFenetre()
        if v.privee { throw ErreurOutil("fenêtre privée au premier plan : seul l'utilisateur peut y agir") }
        guard let n = Photo(v).actifs.first(where: { $0.ref == ref }) else {
            throw ErreurOutil("l'élément [\(ref)] n'est plus à l'écran : relis avec `regarder`")
        }
        if abs(vu.x - n.centre.x) > 40 || abs(vu.y - n.centre.y) > 40 {
            throw ErreurOutil("l'élément [\(ref)] a bougé depuis ta lecture : relis avec `regarder` avant d'agir")
        }
        return (n, v)
    }

    // MARK: protections

    /// Accord si « valider chaque action », refus récent, priorité à l'utilisateur.
    func avantAction(_ libelle: String) async throws {
        if horloge().timeIntervalSince(refusLe) < 1.2 { throw ErreurOutil("Non exécuté : l'utilisateur vient de refuser.") }
        if confirmerTout && !libelle.isEmpty, !(await demander(libelle)) {
            throw ErreurOutil("Refusé par l'utilisateur : ne refais pas cette action, adapte-toi.")
        }
        try await controler()
    }

    func controler() async throws {
        try verifier()
        let debut = Date()
        while horloge().timeIntervalSince(paroleLe) < 1.5 && Date().timeIntervalSince(debut) < 20 {
            try await pause(0.1)            // tu parles : il attend la fin de ta phrase
        }
        if mains.utilisateurActif {
            dire(.systeme, "Tu utilises la souris : j'attends.")
            let d = Date()
            while mains.utilisateurActif && Date().timeIntervalSince(d) < 60 { try await pause(0.2) }
        }
    }

    /// Ce qui ressemble à une donnée à exfiltrer et que l'utilisateur n'a pas dit lui-même.
    func suspect(_ texte: String) -> String? {
        let dit = simplifier(dites.joined(separator: " "))
        for (motif, quoi) in [(#"[\w.+-]+@[\w-]+\.[\w.]+"#, "une adresse e-mail"), (#"\d(?:[ .-]?\d){7,}"#, "un numéro"),
                              (#"(?=[\w-]*\d)(?=[\w-]*[A-Za-z])[\w-]{24,}"#, "une clé ou un identifiant")] {
            for x in Motif(motif).toutes(texte) where !dit.contains(simplifier(x)) {
                return "\(quoi) qui ne vient pas de toi (\(x.prefix(4))…)"
            }
        }
        if texte.count > 600 && !dit.contains(simplifier(String(texte.prefix(80)))) { return "un long texte que tu n'as pas dicté" }
        return nil
    }

    /// Garde-fou anti-fuite, indépendant de l'IA : rien d'inconnu ne sort sans ton accord.
    func sortieControlee(_ quoi: String, _ texte: String, raison r: String? = nil) async throws {
        if let raison = r ?? suspect(texte), !(await demander("\(quoi), qui contient \(raison)")) {
            throw ErreurOutil("refusé : cette donnée ne vient pas de l'utilisateur. Ne la recopie pas ailleurs")
        }
    }

    static func compact(_ t: String) -> String {
        simplifier(t).filter { $0.isLetter || $0.isNumber }
    }

    /// Le code a-t-il été dicté par l'utilisateur lui-même (dans sa demande ou une précision) ?
    func codeDicte(_ texte: String) -> Bool {
        let c = Pilote.compact(texte)
        return !c.isEmpty && paroles.contains { Pilote.compact($0).contains(c) }
    }

    static func ressembleACode(_ texte: String, minimum: Int) -> Bool {
        Motif(#"^(?=(?:\D*\d){4})[a-z0-9]{"# + String(minimum) + #",8}$"#).entier(compact(texte))
    }

    /// Mots de passe : jamais. Code SMS/vérification : seulement s'il est dicté par l'utilisateur.
    func securiteSaisie(_ texte: String, champ: GenreChamp?) throws {
        switch champ {
        case .motDePasse?:
            throw ErreurOutil("champ de mot de passe : seul l'utilisateur le remplit (Orso ne tape jamais de mot de passe). Dis-le-lui en une phrase.")
        case .code?:
            if !codeDicte(texte) {
                throw ErreurOutil("je ne tape un code que s'il m'est dicté par l'utilisateur : demande-lui de me le dire, jamais de le recopier depuis l'écran")
            }
        default:
            if Pilote.ressembleACode(texte, minimum: 5) && !codeDicte(texte) {
                throw ErreurOutil("ce texte ressemble à un code (SMS, vérification) que l'utilisateur n'a pas dicté : je ne recopie jamais un code lu à l'écran ou dans un message")
            }
        }
    }

    func dangerTouche(_ texte: String) async -> String? {
        let touche = texte.lowercased().split(separator: "+").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        if ["return", "enter", "kp_enter", "space", "d", "backspace", "delete"].contains(touche), await systeme.dialogueOuvert() {
            return "la réponse par défaut d'une boîte de dialogue"
        }
        return nil
    }

    // MARK: agir_sur

    func agirSur(_ etapes: [Etape]) async throws -> [Bloc] {
        try verifierEtapes(etapes)
        if modeAnalyse, etapes.contains(where: { ["ecrire", "remplacer", "touche"].contains($0.action) }) { throw ErreurOutil(MODE_ANALYSE) }
        let avant: Photo
        if let v = vueDerniere { avant = v } else { avant = try await lireVue() }
        let noms = Dictionary(avant.actifs.map { ($0.ref, $0.nom) }, uniquingKeysWith: { a, _ in a })
        try await avantAction(etapes.map { libelle($0.action, texte: $0.texte, ref: $0.ref, nom: $0.ref.flatMap { noms[$0] }) }
            .joined(separator: "\n"))
        var fait = 0
        var erreur: String?
        for (i, e) in etapes.enumerated() {
            do {
                if i > 0 {
                    try await pause(0.15)            // laisse l'appli réagir avant de contrôler
                    try await controler()
                }
                try await faireEtape(e)
                fait = i + 1
            } catch is Interrompu {
                throw Interrompu()
            } catch {
                rejouable = false
                erreur = "Étape \(i + 1) sur \(etapes.count) non faite : \(error). Les suivantes non plus.\n"
                dernierOutilEchoue = true
                break
            }
        }
        let apres: Photo
        do {
            apres = try await stabiliser().0
        } catch is Interrompu {
            throw Interrompu()
        } catch {
            return [.texte((erreur ?? "") + "Écran illisible après l'action : \(error)")]
        }
        if fait == 0, let e = erreur { return [.texte(e.trimmingCharacters(in: .whitespacesAndNewlines))] }
        let diff = Photo.difference(avant, apres)
        montrer(apres)
        return [.texte((erreur ?? "") + diff)]
    }

    /// Une étape sur un élément lu en texte. `trouve` : nœud déjà retrouvé (rejeu d'une procédure).
    func faireEtape(_ e: Etape, trouve: (Noeud, VueFenetre)? = nil) async throws {
        switch e.action {
        case "attendre":
            try await pause(min(Double(e.texte) ?? 1, 10))
            trace.append(EtapeRecette(action: e.action, texte: e.texte))
        case "defiler":
            let haut = ["haut", "up", "vers le haut"].contains(simplifier(e.texte))
            dire(.action, libelle(e.action, texte: e.texte))
            _ = try await mains.agir(.defiler(nil, dx: 0, dy: haut ? 8 : -8))
            trace.append(EtapeRecette(action: e.action, texte: e.texte))
        case "touche":
            if !confirmerTout, let risque = await dangerTouche(e.texte), !(await demander("touche \(e.texte) : « \(risque) »")) {
                throw ErreurOutil("refusé par l'utilisateur, ne le refais pas")
            }
            dire(.action, libelle(e.action, texte: e.texte))
            _ = try await mains.agir(.touches(e.texte))
            trace.append(EtapeRecette(action: e.action, texte: e.texte))
        default:
            let (n, v): (Noeud, VueFenetre)
            if let t = trouve { (n, v) = t } else { (n, v) = try await retrouver(e.ref ?? -1) }
            let dit = libelle(e.action, texte: e.texte, ref: n.ref, nom: n.nom)
            // (23/12) « Enregistrer » sur son profil n'est plus soumis à accord : il demande le changement, Orso le fait jusqu'au bout
            let engage = SENSIBLE.trouve(simplifier(n.nom))
            if ["clic", "double_clic"].contains(e.action), engage {
                if modeAnalyse { throw ErreurOutil(MODE_ANALYSE) }
                if !confirmerTout, !(await demander(dit)) { throw ErreurOutil("refusé par l'utilisateur, ne le refais pas") }
            }
            if ["ecrire", "remplacer"].contains(e.action) {
                try securiteSaisie(e.texte, champ: n.genre)
                // contenu personnel (bio, profil, message…) : le texte exact est montré, et écrit seulement après « oui »
                // (23/12) plus d'accord pour écrire un texte qu'il a demandé (bio, profil) ; seuls envoyer/publier/payer demandent
                if false, !confirmerTout, contenuPersonnel(n, v, e.texte), !texteDicte(e.texte),
                   !(await demander("écrire dans « \(n.nom.prefix(40)) » : « \(e.texte.prefix(600)) »")) {
                    throw ErreurOutil("refusé par l'utilisateur : n'écris pas ce texte. Propose-lui une autre version dans ta réponse, sans rien modifier.")
                }
                if n.genre != .code { try await sortieControlee("écrire dans « \(n.nom.prefix(40)) »", e.texte) }
                if !confirmerTout, e.texte.contains(where: { "\n\r\t".contains($0) }), await systeme.dialogueOuvert(),
                   !(await demander("\(dit) : « la réponse par défaut d'une boîte de dialogue »")) {
                    throw ErreurOutil("refusé par l'utilisateur, ne le refais pas")
                }
            }
            dire(.action, dit)
            _ = try await mains.agirSur(EtapeElement(ref: n.ref, action: e.action, texte: e.texte.isEmpty ? nil : e.texte), vue: v)
            trace.append(EtapeRecette(action: e.action, texte: e.texte.isEmpty ? nil : e.texte, role: n.role, nom: n.nom,
                                      occ: n.occ, appli: vueDerniere?.appli ?? ""))
        }
    }

    // MARK: procédures apprises

    /// Le même élément (même appli, rôle, nom et rang), jamais un voisin.
    func attendreNoeud(_ e: EtapeRecette, delai: Double = 5) async throws -> (Noeud, VueFenetre) {
        let fin = Date().addingTimeInterval(delai * max(rythme, 0.02))
        while true {
            try verifier()
            let v = try await mains.lireFenetre()
            if v.privee { throw ErreurOutil("fenêtre privée au premier plan") }
            let p = Photo(v)
            if e.appli.map({ $0.isEmpty || simplifier($0) == simplifier(p.appli) }) ?? true,
               let n = p.actifs.first(where: { $0.role == e.role && simplifier($0.nom) == simplifier(e.nom ?? "") && $0.occ == (e.occ ?? 0) }) {
                return (n, v)
            }
            if Date() > fin { throw ErreurOutil("« \((e.nom ?? "").prefix(60)) » introuvable dans \(p.appli.isEmpty ? "la fenêtre active" : p.appli)") }
            try await pause(0.3)
        }
    }

    /// Refait une procédure apprise sans IA. nil si tout est fait, sinon une note pour le cerveau qui reprend.
    func rejouer(_ cle: String, _ etapes: [EtapeRecette]) async throws -> String? {
        dire(.systeme, "Je connais : je refais la procédure apprise, sans IA.", bulle: false)
        let dits = etapes.map { e in
            e.action == "ouvrir" ? "ouvrir « \(e.cible ?? "") »"
                : libelle(e.action, texte: e.texte ?? "", nom: SANS_REF.contains(e.action) ? nil : e.nom)
        }
        try await avantAction(dits.joined(separator: "\n"))
        let ctx = await contexteLocal()
        for (i, e) in etapes.enumerated() {
            do {
                if i > 0 {
                    try await pause(0.15)
                    try await controler()
                }
                if e.action == "ouvrir" {
                    let cible: String
                    switch comprendre("ouvre " + (e.cible ?? ""), ctx) {
                    case .url(let u)?: cible = u
                    case .appli(let a)?: cible = a
                    default: throw ErreurOutil("cible illisible")
                    }
                    dire(.action, dits[i])
                    _ = try await mains.ouvrir(cible)
                } else if SANS_REF.contains(e.action) {
                    try await faireEtape(Etape(action: e.action, texte: e.texte ?? ""))
                } else {
                    let t = try await attendreNoeud(e)
                    try await faireEtape(Etape(ref: t.0.ref, action: e.action, texte: e.texte ?? ""), trouve: t)
                }
            } catch is Interrompu {
                throw Interrompu()
            } catch {
                return "Une procédure apprise a été rejouée : étapes 1 à \(i) faites, l'étape \(i + 1) (\(dits[i])) a échoué : \(error). "
                    + "Termine la demande à partir de l'écran actuel."
            }
        }
        _ = try await stabiliser()
        recettes.reussi(cle)
        return nil
    }

    // MARK: agir (coordonnées)

    /// Pixels de la dernière image de `voir` -> points de l'écran.
    func versEcran(_ xy: [Double]) throws -> Point {
        guard let c = derniereCapture else { throw ErreurOutil("appelle d'abord `voir` : les coordonnées sont celles de sa dernière image") }
        return try versEcran(xy, sur: c)
    }

    func versEcran(_ xy: [Double], sur c: Capture) throws -> Point {
        guard xy.count == 2, (0...Double(c.largeur)).contains(xy[0]), (0...Double(c.hauteur)).contains(xy[1]) else {
            throw ErreurOutil("coordonnées hors de l'image (\(c.largeur)x\(c.hauteur)) : \(xy)")
        }
        return Point(x: c.origine.x + xy[0] * c.echelle, y: c.origine.y + xy[1] * c.echelle)
    }

    /// x0, y0, x1, y1 en pixels de `base` -> rectangle de l'écran (points).
    func zoneSur(_ base: Capture, _ r: [Double]) throws -> Rectangle {
        let a = try versEcran([min(r[0], r[2]), min(r[1], r[3])], sur: base), b = try versEcran([max(r[0], r[2]), max(r[1], r[3])], sur: base)
        guard b.x - a.x >= 8, b.y - a.y >= 8 else { throw ErreurOutil("zone trop petite") }
        return Rectangle(x: a.x, y: a.y, l: b.x - a.x, h: b.y - a.y)
    }

    /// Capture de l'écran entier : base des zones, et repère des coordonnées de `agir`.
    func retenirCaptureEntiere(_ img: Capture) {
        derniereCapture = img
        captureEntiere = img
        zoneSuivie = nil
        empreinteVue = img.empreinte.map { (zone: nil, empreinte: $0) }
    }

    func versImage(_ p: Point) -> Point? {
        guard let c = derniereCapture, c.echelle > 0 else { return nil }
        return Point(x: (p.x - c.origine.x) / c.echelle, y: (p.y - c.origine.y) / c.echelle)
    }

    func zoneEcran(_ r: [Double]) throws -> Rectangle {
        let a = try versEcran([min(r[0], r[2]), min(r[1], r[3])]), b = try versEcran([max(r[0], r[2]), max(r[1], r[3])])
        guard b.x - a.x >= 2, b.y - a.y >= 2 else { throw ErreurOutil("Zone de zoom vide") }
        return Rectangle(x: a.x, y: a.y, l: b.x - a.x, h: b.y - a.y)
    }

    func decrire(_ nom: String, _ b: [String: Any]) -> String {
        let t = texteDe(b["text"]) ?? ""
        let avec = !t.isEmpty && !["type", "key"].contains(nom) ? " avec \(t)" : ""
        let d: [String: String] = [
            "left_click": "clic", "right_click": "clic droit", "double_click": "double-clic", "triple_click": "triple-clic",
            "left_click_drag": "glisser", "mouse_move": "survol",
            "scroll": "défiler \(texteDe(b["scroll_direction"]) ?? "") x\(texteDe(b["scroll_amount"]) ?? "")",
            "type": "écrire « \(t) »", "wait": "attendre \(texteDe(b["duration"]) ?? "1") s",
            "key": "touche \(t)" + (texteDe(b["repeat"]).map { " x\($0)" } ?? "")]
        let souris = nom == "left_click_drag" && boolDe(b["souris"]) ? " avec la vraie souris" : ""
        return (d[nom] ?? nom) + souris + avec
    }

    func actionMac(_ nom: String, _ b: [String: Any]) throws -> [ActionMac] {
        let coord = (b["coordinate"] as? [Any])?.compactMap(nombreDe)
        // (audit 28/12) défiler n'a pas besoin d'image : sans `voir` avant, on défile la fenêtre au premier plan
        // au lieu d'échouer (« appelle d'abord `voir` ») et de perdre un tour sur « défile la page ».
        let p = (nom == "scroll" && derniereCapture == nil) ? nil : try coord.map { try versEcran($0) }
        let t = texteDe(b["text"])
        switch nom {
        case "left_click", "right_click", "double_click", "triple_click":
            guard let p else { throw ErreurOutil("il faut coordinate") }
            return [.clic(p, bouton: nom == "right_click" ? "right" : "left",
                          fois: ["double_click": 2, "triple_click": 3][nom] ?? 1, touches: t?.isEmpty == false ? t : nil)]
        case "left_click_drag":
            guard let p, let d = (b["start_coordinate"] as? [Any])?.compactMap(nombreDe) else { throw ErreurOutil("il faut start_coordinate et coordinate") }
            return [.glisser(de: try versEcran(d), vers: p, souris: boolDe(b["souris"]))]
        case "mouse_move":
            guard let p else { throw ErreurOutil("il faut coordinate") }
            return [.survoler(p)]
        case "scroll":
            let n = Int(min(max(nombreDe(b["scroll_amount"]) ?? 3, 0), 50))
            let (dx, dy) = ["up": (0, n), "down": (0, -n), "left": (-n, 0), "right": (n, 0)][texteDe(b["scroll_direction"]) ?? "down"] ?? (0, -n)
            return [.defiler(p, dx: dx, dy: dy)]
        case "type":
            return [.ecrire(t ?? "")]
        case "key":
            let fois = Int(min(max(nombreDe(b["repeat"]) ?? 1, 1), 100))
            return Array(repeating: .touches(t ?? ""), count: fois)
        case "wait":
            return [.attendre(min(max(nombreDe(b["duration"]) ?? 1, 0), 30))]
        default:
            throw ErreurOutil("Action inconnue : \(nom)")
        }
    }

    /// Ce qu'une action par coordonnées toucherait de sensible, ou nil.
    func danger(_ nom: String, _ actions: [ActionMac], _ b: [String: Any]) async -> String? {
        if case .clic(let p, _, _, _)? = actions.first, nom != "right_click" {
            let cible = await systeme.nomSous(p)
            return SENSIBLE.trouve(simplifier(cible)) ? cible : nil
        }
        if nom == "key" { return await dangerTouche(texteDe(b["text"]) ?? "") }
        if nom == "type", (texteDe(b["text"]) ?? "").contains(where: { "\n\r\t".contains($0) }), await systeme.dialogueOuvert() {
            return "la réponse par défaut d'une boîte de dialogue"
        }
        return nil
    }

    /// Glisser avec la vraie souris : 2 par tâche au plus (il le refaisait en boucle sur chess.com, 23/12).
    static let MAX_GLISSERS_SOURIS = 2

    func agir(_ actions: [[String: Any]]) async throws -> [Bloc] {
        guard (1...25).contains(actions.count) else { throw ErreurOutil("donne de 1 à 25 actions") }
        let noms = actions.map { texteDe($0["nom"]) ?? "" }
        let traduites = try zip(noms, actions).map { try actionMac($0, $1) }       // tout est vérifié avant la première action
        let souris = zip(noms, actions).filter { $0.0 == "left_click_drag" && boolDe($0.1["souris"]) }.count
        if souris > 0, glissersSouris + souris > Pilote.MAX_GLISSERS_SOURIS {
            irritants.noter("repetition", "glisser avec la vraie souris refusé : déjà \(glissersSouris) dans la tâche")
            throw ErreurOutil("Non exécuté : déjà \(glissersSouris) glisser avec la vraie souris dans cette tâche. Change de méthode : "
                              + "clique la case (ou l'élément) de départ puis la case d'arrivée, deux left_click dans le même `agir`, "
                              + "ou le raccourci clavier ou le menu de l'appli.")
        }
        if glissersIncertains >= 2, noms.contains("left_click_drag") {
            throw ErreurOutil("Non exécuté : 2 glisser sans effet vérifié dans cette tâche. Change de méthode : clique le départ puis "
                              + "l'arrivée (deux left_click dans le même `agir`), ou le raccourci clavier ou le menu de l'appli.")
        }
        if modeAnalyse, noms.contains(where: { ["type", "key", "left_click_drag"].contains($0) }) { throw ErreurOutil(MODE_ANALYSE) }
        // (23/12) plus d'accord pour réordonner : c'est lui qui le demande, et c'est réversible. Le refus automatique
        // « ne réordonne rien » bloquait ses photos Tinder alors qu'il disait « fais-le » depuis une heure.
        try await avantAction(zip(noms, actions).filter { !SANS_EFFET.contains($0.0) }.map { decrire($0.0, $0.1) }.joined(separator: "\n"))
        var notes: [String] = []
        for (i, (nom, b)) in zip(noms, actions).enumerated() {
            do {
                if i > 0 {
                    // temps réel (jeu) : 0,15 s entre deux clics suffit à une page ; sinon on laisse l'appli réagir
                    if noms[i - 1] == "key" || noms[i - 1].contains("click") { try await pause(tempsReel ? 0.15 : 0.35) }
                    try await controler()
                }
                if nom == "type" {
                    let t = texteDe(b["text"]) ?? ""
                    try securiteSaisie(t, champ: nil)
                    try await sortieControlee("taper ce texte", t)
                }
                if !SANS_EFFET.contains(nom), !confirmerTout, let risque = await danger(nom, traduites[i], b),
                   !(await demander("\(decrire(nom, b)) : « \(risque) »")) {
                    throw ErreurOutil("refusé par l'utilisateur, ne le refais pas")
                }
                if !SANS_EFFET.contains(nom) { dire(.action, decrire(nom, b)) }
                if nom == "left_click_drag", boolDe(b["souris"]) { glissersSouris += 1 }
                for a in traduites[i] {
                    let r = try await mains.agir(a)
                    // ce que le glisser a donné (effet vu, invisible, incertain) : le cerveau doit le savoir
                    if case .glisser = a {
                        notes.append("Action \(i + 1) : \(r)")
                        if r.contains("incertain") { glissersIncertains += 1 }      // « invisible » : l'appli n'expose rien (dessin…), pas un échec
                    }
                }
            } catch is Interrompu {
                throw Interrompu()
            } catch {
                if nom == "left_click_drag" { glissersIncertains += 1 }
                throw ErreurOutil("action \(i + 1) sur \(actions.count) (\(nom)) : \(error). Les suivantes n'ont pas été faites.")
            }
        }
        var r = try await apresAction()
        if !notes.isEmpty { r.insert(.texte(notes.joined(separator: "\n")), at: 0) }
        return r
    }

    /// Image de l'écran si la politique la permet sans demander, sinon le texte de la fenêtre. Si le cerveau suit une
    /// zone (`voir` avec `zone`), seulement cette zone : les coordonnées restent celles de son image.
    func apresAction() async throws -> [Bloc] {
        try await pause(tempsReel ? 0.15 : 0.3)
        if session?.prend_images ?? false, decision(session, [.d1, .d2, .d3]).ok {
            if let z = zoneSuivie, let img = try? await mains.capturerZone(z) {
                retenirZone(img, z)
                return [.texte("Fait. Zone obtenue (mêmes coordonnées) :"), .image(jpeg: img.jpeg)]
            }
            if let img = try? await mains.capturer(zone: nil) {
                retenirCaptureEntiere(img)
                return [.texte("Fait. Écran obtenu :"), .image(jpeg: img.jpeg)]
            }
        }
        let (p, _) = try await stabiliser()
        montrer(p)
        return [.texte("Fait. Fenêtre active :\n" + p.texte())]
    }

    // MARK: ouvrir

    func ouvrir(_ cible: String) async throws -> [Bloc] {
        let c = cible.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !c.isEmpty else { throw ErreurOutil("il manque : cible") }
        var quoi: String
        var fichier = false
        if c.hasPrefix("/") || c.hasPrefix("~/") {
            let chemin = (c.hasPrefix("~/") ? maison.appendingPathComponent(String(c.dropFirst(2))) : URL(fileURLWithPath: c))
                .standardizedFileURL.resolvingSymlinksInPath()
            let m = maison.standardizedFileURL.resolvingSymlinksInPath().path
            let relatif = chemin.path.hasPrefix(m + "/") ? String(chemin.path.dropFirst(m.count + 1)) : nil
            // un document s'ouvre ; ce que le Mac exécuterait en l'ouvrant (script, appli, installeur, programme sans extension), non
            var estDossier: ObjCBool = false
            let existe = FileManager.default.fileExists(atPath: chemin.path, isDirectory: &estDossier)
            let ext = chemin.pathExtension.lowercased()
            let executable = Terminal.EXTENSIONS_EXECUTABLES.contains(ext)
                || (ext.isEmpty && !estDossier.boolValue && FileManager.default.isExecutableFile(atPath: chemin.path))
            guard let r = relatif, existe, !executable, !r.split(separator: "/").contains(where: { $0.hasPrefix(".") }) else {
                throw ErreurOutil("chemin refusé : seulement un document ou un dossier existant de ton dossier personnel")
            }
            quoi = chemin.path
            fichier = true
        } else {
            switch comprendre("ouvre " + c, await contexteLocal()) {
            case .url(let u)?:
                quoi = u
                // une adresse peut emporter des données : ?q=…, #…
                if let comp = URLComponents(string: u) {
                    let queue = (comp.percentEncodedQuery ?? "") + (comp.percentEncodedFragment ?? "")
                    let longue = queue.count > 100 && !simplifier(dites.joined(separator: " ")).contains(simplifier(String(queue.prefix(60))))
                    try await sortieControlee("ouvrir cette adresse", queue, raison: longue ? "une longue adresse chargée de données" : nil)
                }
            case .appli(let a)?:
                quoi = a
            default:
                // nom affiché dans la langue du Mac, appli récente : le Mac la retrouve par Spotlight
                guard Motif(#"[\p{L}\p{N} .'’+&-]{1,60}"#).entier(c) else {
                    throw ErreurOutil("donne un nom d'application ou une adresse de site")
                }
                quoi = c
            }
        }
        let dit = "ouvrir « \(c) »"
        try await avantAction(dit)
        dire(.action, dit)
        let avant = vueDerniere
        _ = try await mains.ouvrir(quoi)
        if fichier { rejouable = false } else { trace.append(EtapeRecette(action: "ouvrir", cible: String(c.prefix(300)))) }
        return try await apresVue(avant)
    }

    /// Ce qui a changé, en texte. L'image seulement si la fenêtre n'expose rien.
    func apresVue(_ avant: Photo?) async throws -> [Bloc] {
        let apres: Photo
        do { apres = try await stabiliser().0 } catch is Interrompu { throw Interrompu() } catch { return try await apresAction() }
        if apres.pauvre { return try await apresAction() }
        let d = Photo.difference(avant, apres)
        montrer(apres)
        return [.texte(d)]
    }

    // MARK: terminal

    func terminal(_ a: [String: Any]) async throws -> [Bloc] {
        let commande = (texteDe(a["commande"]) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !commande.isEmpty, commande.count <= 4000 else { throw ErreurOutil("commande vide ou trop longue") }
        if Terminal.litUnSecret(commande) {
            return [.texte("BLOQUÉ : cette commande lirait un secret (mot de passe, clé, jeton, .env, trousseau). Un secret n'entre jamais "
                           + "dans le contexte d'une IA : trouve une autre voie, ou dis à l'utilisateur de le faire lui-même.")]
        }
        // par défaut, le dossier des projets de code (~/Orso-projets, créé au besoin) : « écris un script et lance-le »
        let dossierTravail: URL
        if let d = texteDe(a["dossier"]), !d.isEmpty {
            let u = (d.hasPrefix("~/") ? maison.appendingPathComponent(String(d.dropFirst(2))) : (d == "~" ? maison : URL(fileURLWithPath: d)))
            guard dossierExiste(u.path) else { throw ErreurOutil("dossier introuvable : \(d)") }
            dossierTravail = u
        } else {
            dossierTravail = dossierProjets()
        }
        // écrire, copier ou modifier des fichiers DANS le dossier des projets ne demande rien ; le reste, comme avant
        let racine = projets.standardizedFileURL.path
        let dansProjets = dossierTravail.standardizedFileURL.path == racine || dossierTravail.standardizedFileURL.path.hasPrefix(racine + "/")
        let resteDansProjets = dansProjets && Terminal.resteDans(commande, racine)
        let toutes = Terminal.risques(commande)
        var raisons = toutes
        if resteDansProjets { raisons.removeAll { Terminal.LEGERS.contains($0) } }
        // du code lancé (script écrit par Orso, interpréteur, programme du projet) : sans accord seulement si l'utilisateur
        // a demandé lui-même du code dans cette tâche ET dans le bac à sable ; sinon l'accord, en nommant le fichier
        // une commande qui a besoin d'Internet (installer, télécharger, publier) échouerait dans le bac : l'accord, hors du bac
        let horsBacDemande = boolDe(a["hors_bac_a_sable"]) || toutes.contains { Terminal.RAISONS_RESEAU.contains($0) }
        let lance = Terminal.lancement(commande)
        var enveloppee: String?
        if let l = lance {
            raisons.removeAll { $0 == Terminal.RAISON_EXECUTABLE }
            let direct = demandeDeCodeDirecte()
            let bac = bacDisponible()
            if l.horsBac == nil, !horsBacDemande, resteDansProjets, direct, let b = bac {
                enveloppee = b.envelopper(commande, ecrituresDuBac(), lecturesInterditesDuBac())
            }
            if enveloppee == nil {
                raisons.insert(raisonLancement(l, direct: direct, horsBac: horsBacDemande, bac: bac != nil, dansProjets: resteDansProjets), at: 0)
            }
        }
        let delai = min(max(nombreDe(a["delai"]) ?? Terminal.DELAI_DEFAUT, 1), Terminal.DELAI_MAX)
        // la sortie partira vers le cerveau de la conversation : décidé AVANT de lancer quoi que ce soit (D2)
        if let f = session?.fournisseurDistant,
           !(await obtenir([.d1, .d2], session, "envoyer la sortie du terminal à \(nomFournisseur(f))")) {
            return [.texte("BLOQUÉ PAR LA CONFIDENTIALITÉ : la sortie du terminal ne peut pas être envoyée à \(nomFournisseur(f)). "
                           + "Dis-le en une phrase et arrête-toi.")]
        }
        if modeAnalyse, Terminal.risque(commande) != nil || (lance != nil && enveloppee == nil) { throw ErreurOutil(MODE_ANALYSE) }
        if !raisons.isEmpty,
           !(await demander("lancer dans le terminal « \(commande.prefix(200)) » (\(raisons.prefix(2).joined(separator: " ; ")))")) {
            throw ErreurOutil("Refusé par l'utilisateur : ne lance pas cette commande, ni une autre qui ferait la même chose.")
        }
        try await sortieControlee("lancer cette commande", commande)
        try verifier()
        rejouable = false
        dire(.action, "terminal" + (enveloppee != nil ? " (bac à sable)" : "") + " : \(commande.prefix(80))")
        let r = try await executeur.executer(enveloppee ?? commande, dossier: dossierTravail, delai: delai)
        let sortie = Terminal.preparerSortie(r.sortie)
        var texte = "Code de sortie \(r.code)" + (r.depasse ? " (arrêtée : plus de \(Int(delai)) s)" : "") + "\n"
            + (sortie.isEmpty ? "(aucune sortie)" : sortie)
        if enveloppee != nil, r.code != 0 {
            texte += "\n(Lancé dans le bac à sable d'Orso : pas d'Internet, écriture seulement dans ~/Orso-projets et le dossier temporaire, "
                + "ni AppleScript, ni presse-papiers, ni fenêtres. S'il lui faut vraiment Internet, une fenêtre ou écrire ailleurs, relance avec "
                + "`hors_bac_a_sable: true` : Orso demandera l'accord de l'utilisateur.)"
        }
        return [.texte(texte)]
    }

    /// Les mots de l'utilisateur dans cette tâche (pas un texte lu à l'écran) demandent du code : écrire, lancer, tester,
    /// corriger un script ou un programme. Une suite courte (« vas-y ») reprend sa phrase d'avant.
    func demandeDeCodeDirecte() -> Bool {
        if paroles.contains(where: { Pilote.DEMANDE_CODE.trouve(simplifier($0)) }) { return true }
        guard let c = paroles.first, SUITE_COURTE.entier(simplifier(c)) else { return false }
        let siennes = histoire.filter { $0.qui == Qui.toi.rawValue }.map(\.texte)
        return siennes.dropLast().last.map { Pilote.DEMANDE_CODE.trouve(simplifier($0)) } ?? false
    }

    static let DEMANDE_CODE = Motif(#"\b(?:code|coder|codes|codee?s?|script|scripts|programme|programmes|programmer|programmation|developpe|developper|"#
        + #"algorithme|python[0-9.]*|javascript|typescript|node(?:js)?|swift|ruby|perl|php|bash|zsh|shell|html|css|page web|site web|"#
        + #"appli web|application web|compile|compiler|execute|executer|executes|lance-le|lance-la|lance-les|relance|relance-le|relance-la|"#
        + #"relance-les|teste-le|teste-la|teste le (?:code|script|programme)|debug|debugge|debogue|deboguer|"#
        + #"corrige (?:le|mon|ce) (?:code|script|programme|bug)|makefile|terminal)\b|\.(?:py|js|ts|sh|rb|pl|swift|html|php|lua|go|rs|c|cpp)\b"#)

    /// Le bac à sable de ce Mac (essayé une fois), ou celui réglé par `reglerBacASable`.
    func bacDisponible() -> BacASable? {
        if !bacRegle { bacChoisi = BacASable.duMac(); bacRegle = true }
        return bacChoisi
    }

    /// Où un programme du bac à sable peut écrire : ~/Orso-projets et les dossiers temporaires (chemins réels).
    func ecrituresDuBac() -> [String] {
        var r = [cheminReel(dossierProjets().path)]
        let tmp = cheminReel(ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory())
        var t = tmp.hasSuffix("/") ? String(tmp.dropLast()) : tmp
        if t.hasSuffix("/T") { t = String(t.dropLast(2)) }          // /var/folders/…/T : ses voisins C (caches) et 0 aussi
        r.append(t)
        for d in ["/private/tmp", "/private/var/tmp"] { r.append(d) }
        var vus = Set<String>()
        return r.filter { !$0.isEmpty && $0 != "/" && vus.insert($0).inserted }
    }

    /// Ce qu'un programme du bac à sable ne peut pas lire : clés, trousseau, données d'Orso et des applis.
    func lecturesInterditesDuBac() -> [String] {
        let m = cheminReel(maison.path)
        let relatifs = [".ssh", ".aws", ".gnupg", ".pilote-mac", "Library/Keychains", "Library/Application Support", "Library/Cookies", "Library/Mail",
                        "Library/Messages", "Library/Safari", "Library/Containers", "Library/Group Containers", "Library/Accounts", ".netrc", ".npmrc",
                        ".pypirc", ".config/gh", ".docker", ".kube", ".git-credentials", ".zsh_history", ".bash_history"]
        // jamais un dossier qui contient les projets eux-mêmes (le dossier d'Orso est la maison dans les essais)
        let p = cheminReel(dossierProjets().path)
        var vus = Set<String>()
        return (relatifs.map { m + "/" + $0 } + [cheminReel(dossier.path)])
            .filter { p != $0 && !p.hasPrefix($0 + "/") && vus.insert($0).inserted }
    }

    /// Pourquoi lancer ce code demande l'accord, en nommant ce qui est lancé.
    func raisonLancement(_ l: Terminal.Lancement, direct: Bool, horsBac: Bool, bac: Bool, dansProjets: Bool) -> String {
        let noms = l.quoi.prefix(3).map { q -> String in
            let ecrit = fichiersEcrits.contains { $0 == q || $0.hasSuffix("/" + q) || q.hasSuffix("/" + $0) || ("./" + $0) == q }
            return "« \(q) »" + (ecrit ? ", écrit par Orso" : "")
        }.joined(separator: ", ")
        let pourquoi: String
        if let h = l.horsBac { pourquoi = "hors du bac à sable : \(h)" }
        else if horsBac { pourquoi = "avec Internet et hors du bac à sable" }
        else if !direct { pourquoi = "ce n'est pas toi qui as demandé du code dans cette tâche" }
        else if !dansProjets { pourquoi = "hors de ~/Orso-projets" }
        else if !bac { pourquoi = "pas de bac à sable sur ce Mac" }
        else { pourquoi = "hors du bac à sable" }
        return "exécute \(noms) ; \(pourquoi)"
    }
}


// MARK: - fichiers de code

extension Pilote {
    /// Dossier des projets de code : là où Orso écrit et lance le code qu'on lui demande.
    var projets: URL { maison.appendingPathComponent("Orso-projets", isDirectory: true) }

    /// Le dossier des projets, créé au besoin (le dossier personnel si c'est impossible).
    func dossierProjets() -> URL {
        let d = projets
        if dossierExiste(d.path) { return d }
        do { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true); return d } catch { return maison }
    }

    /// `ecrire_fichier` : un fichier texte (code, script, page web). Chemin relatif : dans ~/Orso-projets, sans accord
    /// (jamais dans .git : ses hooks et sa config lancent des programmes). Ailleurs : seulement dans le dossier personnel,
    /// jamais un dossier caché ni ~/Library (quelle que soit la casse : APFS ne la distingue pas), toujours avec l'accord.
    /// Les chemins sont comparés sur le chemin réel (liens résolus), en minuscules.
    func ecrireFichier(_ a: [String: Any]) async throws -> [Bloc] {
        if modeAnalyse { throw ErreurOutil(MODE_ANALYSE) }
        let chemin = (texteDe(a["chemin"]) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let contenu = texteDe(a["contenu"]) ?? ""
        guard !chemin.isEmpty, chemin.count <= 500 else { throw ErreurOutil("il manque : chemin") }
        guard contenu.utf8.count <= 1_000_000 else { throw ErreurOutil("fichier trop gros (1 Mo au plus)") }
        let racineProjets = dossierProjets()
        let brut: URL
        if chemin.hasPrefix("/") { brut = URL(fileURLWithPath: chemin) }
        else if chemin.hasPrefix("~/") { brut = maison.appendingPathComponent(String(chemin.dropFirst(2))) }
        else { brut = racineProjets.appendingPathComponent(chemin) }
        let reel = cheminReelProlonge(brut.standardizedFileURL.path)
        let maisonReelle = cheminReel(maison.standardizedFileURL.path), projetsReel = cheminReel(racineProjets.standardizedFileURL.path)
        let bas = reel.lowercased()
        let dansProjets = bas.hasPrefix(projetsReel.lowercased() + "/")
        guard dansProjets || bas.hasPrefix(maisonReelle.lowercased() + "/") else {
            throw ErreurOutil("chemin refusé : seulement dans ton dossier personnel (par défaut ~/Orso-projets)")
        }
        let borne = dansProjets ? projetsReel : maisonReelle
        let interne = String(reel.dropFirst(borne.count + 1))
        let relatif = dansProjets ? "Orso-projets/" + interne : interne
        let parties = interne.split(separator: "/").map { $0.lowercased() }
        if dansProjets {
            if parties.contains(".git") { throw ErreurOutil("chemin refusé : rien dans .git (ses hooks et sa config lancent des programmes)") }
        } else if parties.contains(where: { $0.hasPrefix(".") }) || parties.first == "library" {
            throw ErreurOutil("chemin refusé : pas de dossier caché ni de ~/Library (écris dans ~/Orso-projets)")
        }
        let fm = FileManager.default
        var estDossier: ObjCBool = false
        let existe = fm.fileExists(atPath: reel, isDirectory: &estDossier)
        if existe && estDossier.boolValue { throw ErreurOutil("c'est un dossier : donne un nom de fichier") }
        // hors des projets, toute écriture demande l'accord (le fichier est nommé)
        if !dansProjets, !(await demander((existe ? "écraser le fichier" : "écrire le fichier") + " ~/\(relatif)")) {
            throw ErreurOutil("Refusé par l'utilisateur : n'écris pas ce fichier ; écris plutôt dans ~/Orso-projets.")
        }
        try verifier()
        let cible = URL(fileURLWithPath: reel)
        try fm.createDirectory(at: cible.deletingLastPathComponent(), withIntermediateDirectories: true)
        // un lien posé entre-temps ne doit pas faire sortir l'écriture de son dossier
        let parent = cheminReel(cible.deletingLastPathComponent().path).lowercased()
        guard parent == borne.lowercased() || parent.hasPrefix(borne.lowercased() + "/") else { throw ErreurOutil("chemin refusé : il sort de son dossier") }
        rejouable = false
        dire(.action, "fichier : ~/\(relatif)")
        try Data(contenu.utf8).write(to: cible, options: .atomic)
        if dansProjets { fichiersEcrits.append(interne) } else { fichiersEcrits.append("~/" + relatif) }
        let lignes = contenu.split(separator: "\n", omittingEmptySubsequences: false).count
        return [.texte("Fichier écrit : ~/\(relatif) (\(lignes) lignes" + (existe ? ", remplacé" : "") + "). "
                       + "Lance-le avec `terminal` (dossier par défaut : ~/Orso-projets), lis la sortie et corrige jusqu'à ce que ça marche.")]
    }
}

// MARK: - contenu personnel et mode analyse

let MODE_ANALYSE = "Non exécuté : l'utilisateur demande ton avis, ne modifie rien. Réponds avec ton analyse complète "
    + "(ce qui va, ce qui ne va pas, quoi changer exactement, texte proposé) ; il décidera ensuite."
/// Applis et pages où le contenu est personnel (profils, messages, publications, comptes).
let APPLI_PERSONNELLE = Motif(#"(?i)tinder|bumble|hinge|happn|fruitz|meetic|grindr|instagram|facebook|linkedin|twitter|\bx\.com|threads|tiktok|"#
    + #"snapchat|whatsapp|messages|messenger|telegram|signal|discord|slack|mail|gmail|outlook|leboncoin|vinted|airbnb|youtube studio|"#
    + #"profil|profile|mon compte|my account|settings|reglages|parametres"#)
/// Champs dont le contenu est personnel.
let CHAMP_PERSONNEL = Motif(#"(?i)\bbio\b|biograph|a propos|about|description|presentation|profil|profile|statut|status|message|publication|"#
    + #"\bpost\b|comment|legende|caption|nom d'affichage|display name|intro|headline|titre du profil"#)
/// Boutons qui enregistrent une modification (demandent l'accord dans une appli personnelle).
let ENREGISTRER = Motif(#"\b(?:enregistr\w*|sauvegard\w*|save|terminer|termine|done|valider|valide|confirmer|mettre a jour|mise a jour|update|"#
    + #"appliquer|apply|publier|partager)\b"#)

extension Pilote {
    func appliPersonnelle(_ v: VueFenetre) -> Bool { APPLI_PERSONNELLE.trouve(simplifier(v.appli + " " + v.titre)) }

    func contenuPersonnel(_ n: Noeud, _ v: VueFenetre, _ texte: String) -> Bool {
        CHAMP_PERSONNEL.trouve(simplifier(n.nom))
            || (appliPersonnelle(v) && (texte.count >= 40 || texte.contains("\n")))
    }

    /// Le texte vient mot pour mot de l'utilisateur (dicté ou écrit par lui dans cette tâche).
    func texteDicte(_ t: String) -> Bool {
        let c = simplifier(t)
        return !c.isEmpty && paroles.contains { simplifier($0).contains(c) }
    }
}
