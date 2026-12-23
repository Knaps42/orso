import Foundation

// Les outils d'Orso appelés par les cerveaux. Toutes les protections sont ici, indépendantes de l'IA :
// autorisations macOS manquantes, fenêtres privées, confidentialité (captures D3, sorties D2), accords pour
// envoyer/publier/supprimer/acheter/installer, anti-fuite, mots de passe jamais tapés, codes seulement dictés.

let SANS_EFFET: Set<String> = ["wait", "mouse_move"]
let OUTILS_ACTION: Set<String> = ["agir_sur", "agir", "ouvrir", "terminal"]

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
        enOutil += 1
        defer { enOutil -= 1 }
        do {
            dernierOutilEchoue = false
            var r = try await outil(nom, a)
            if case .texte(let t)? = r.first, t.hasPrefix("BLOQUÉ") { irritants.noter("bloque", "\(nom) : \(t)") }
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
        guard actif else { throw ErreurOutil("aucune tâche en cours") }
        guard let requis = Consignes.requis[nom] else { throw ErreurOutil("outil inconnu : \(nom)") }
        let manque = requis.filter { a[$0] == nil }
        if !manque.isEmpty { throw ErreurOutil("il manque : " + manque.joined(separator: ", ")) }
        try verifier()
        if OUTILS_ACTION.contains(nom), !precisions.isEmpty {
            let p = precisions.joined(separator: " / ")
            precisions.removeAll()
            throw ErreurOutil("Non exécuté : l'utilisateur vient de préciser « \(p) ». Tiens-en compte avant d'agir.")
        }
        if !["demander_accord", "se_souvenir", "chercher", "terminal"].contains(nom),
           let m = await systeme.autorisationManquante(outil: nom) {
            dire(.systeme, m)
            return [.texte("BLOQUÉ PAR MACOS : \(m) Ne dis pas qu'il n'y a pas de fenêtre : tu ne peux simplement pas la voir. "
                           + "Dis-le à l'utilisateur en une phrase courte et arrête-toi.")]
        }
        switch nom {
        case "voir", "zoomer":
            if let refus = await refusImage() { return [.texte(refus)] }
            var zone: Rectangle?
            if nom == "zoomer" {
                let r = (a["region"] as? [Any])?.compactMap(nombreDe) ?? []
                guard r.count == 4 else { throw ErreurOutil("region : x0, y0, x1, y1") }
                zone = try zoneEcran(r)
            }
            let img = try await mains.capturer(zone: zone)
            if zone == nil { derniereCapture = img }
            return [.image(jpeg: img.jpeg)]
        case "regarder":
            let photo = try await lireVue()
            var r: [Bloc] = [.texte(photo.texte(filtre: texteDe(a["filtre"])))]
            if photo.pauvre, session?.prend_images ?? false, await refusImage() == nil, let img = try? await mains.capturer(zone: nil) {
                derniereCapture = img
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
        case "se_souvenir":
            let t = texteDe(a["texte"]) ?? ""
            if testEnCours { return [.texte("(essai) rien n'est retenu par le canal d'essai.")] }
            // appliqué tout de suite seulement si la note reprend les mots que l'utilisateur vient de dire ET porte
            // sur le comportement d'Orso (rien de sensible) ; sinon (fait personnel, méthode du cerveau, texte lu à
            // l'écran) elle attend sa validation dans Mémoire. La bulle montre toujours le texte retenu.
            let direct = Memoire.appliqueeDirectement(t, paroles: paroles)
            let note: Memoire.Note
            do {
                note = try memoire.ajouter(t, sorte: texteDe(a["sorte"]) == "methode" ? "methode" : "preference", valide: direct, auto: direct)
            } catch { return [.texte("Pas retenu : \(error).")] }
            let montre = String(note.texte.prefix(200)) + (note.texte.count > 200 ? "…" : "")
            if direct {
                dire(.systeme, "Noté : \(montre)")
                return [.texte("Retenu et appliqué dès maintenant (Orso a déjà affiché « Noté : … » : n'en reparle pas).")]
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
        default:
            throw ErreurOutil("outil inconnu : \(nom)")
        }
    }

    /// nil si une capture peut partir vers le cerveau de la conversation, sinon le texte « BLOQUÉ » à lui renvoyer.
    func refusImage() async -> String? {
        if let s = session, !s.prend_images { return "BLOQUÉ : ce cerveau ne lit pas les images. Travaille avec `regarder` (texte)." }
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
            let engage = SENSIBLE.trouve(simplifier(n.nom)) || (appliPersonnelle(v) && ENREGISTRER.trouve(simplifier(n.nom)))
            if ["clic", "double_clic"].contains(e.action), engage {
                if modeAnalyse { throw ErreurOutil(MODE_ANALYSE) }
                if !confirmerTout, !(await demander(dit)) { throw ErreurOutil("refusé par l'utilisateur, ne le refais pas") }
            }
            if ["ecrire", "remplacer"].contains(e.action) {
                try securiteSaisie(e.texte, champ: n.genre)
                // contenu personnel (bio, profil, message…) : le texte exact est montré, et écrit seulement après « oui »
                if !confirmerTout, contenuPersonnel(n, v, e.texte), !texteDicte(e.texte),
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
        guard xy.count == 2, (0...Double(c.largeur)).contains(xy[0]), (0...Double(c.hauteur)).contains(xy[1]) else {
            throw ErreurOutil("coordonnées hors de l'image (\(c.largeur)x\(c.hauteur)) : \(xy)")
        }
        return Point(x: c.origine.x + xy[0] * c.echelle, y: c.origine.y + xy[1] * c.echelle)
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
        let p = try coord.map { try versEcran($0) }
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

    func agir(_ actions: [[String: Any]]) async throws -> [Bloc] {
        guard (1...25).contains(actions.count) else { throw ErreurOutil("donne de 1 à 25 actions") }
        let noms = actions.map { texteDe($0["nom"]) ?? "" }
        let traduites = try zip(noms, actions).map { try actionMac($0, $1) }       // tout est vérifié avant la première action
        if modeAnalyse, noms.contains(where: { ["type", "key", "left_click_drag"].contains($0) }) { throw ErreurOutil(MODE_ANALYSE) }
        if !confirmerTout, noms.contains("left_click_drag"), let v = try? await mains.lireFenetre(), appliPersonnelle(v),
           !(await demander("déplacer des éléments par glisser-déposer dans \(v.appli) (réordonner)")) {
            throw ErreurOutil("refusé par l'utilisateur : ne réordonne rien, propose plutôt l'ordre dans ta réponse.")
        }
        try await avantAction(zip(noms, actions).filter { !SANS_EFFET.contains($0.0) }.map { decrire($0.0, $0.1) }.joined(separator: "\n"))
        for (i, (nom, b)) in zip(noms, actions).enumerated() {
            do {
                if i > 0 {
                    if noms[i - 1] == "key" || noms[i - 1].contains("click") { try await pause(0.35) }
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
                for a in traduites[i] { _ = try await mains.agir(a) }
            } catch is Interrompu {
                throw Interrompu()
            } catch {
                throw ErreurOutil("action \(i + 1) sur \(actions.count) (\(nom)) : \(error). Les suivantes n'ont pas été faites.")
            }
        }
        return try await apresAction()
    }

    /// Image de l'écran si la politique la permet sans demander, sinon le texte de la fenêtre.
    func apresAction() async throws -> [Bloc] {
        try await pause(0.3)
        if session?.prend_images ?? false, decision(session, [.d1, .d2, .d3]).ok, let img = try? await mains.capturer(zone: nil) {
            derniereCapture = img
            return [.texte("Fait. Écran obtenu :"), .image(jpeg: img.jpeg)]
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
            let interdit = [".command", ".sh", ".app", ".pkg", ".terminal", ".webloc", ".mobileconfig", ".tool", ".scpt", ".workflow"]
            guard let r = relatif, FileManager.default.fileExists(atPath: chemin.path),
                  !r.split(separator: "/").contains(where: { $0.hasPrefix(".") }),
                  !interdit.contains("." + chemin.pathExtension.lowercased()) else {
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
        var dossierTravail = maison
        if let d = texteDe(a["dossier"]), !d.isEmpty {
            let u = (d.hasPrefix("~/") ? maison.appendingPathComponent(String(d.dropFirst(2))) : (d == "~" ? maison : URL(fileURLWithPath: d)))
            var estDossier: ObjCBool = false
            guard FileManager.default.fileExists(atPath: u.path, isDirectory: &estDossier), estDossier.boolValue else {
                throw ErreurOutil("dossier introuvable : \(d)")
            }
            dossierTravail = u
        }
        let delai = min(max(nombreDe(a["delai"]) ?? Terminal.DELAI_DEFAUT, 1), Terminal.DELAI_MAX)
        // la sortie partira vers le cerveau de la conversation : décidé AVANT de lancer quoi que ce soit (D2)
        if let f = session?.fournisseurDistant,
           !(await obtenir([.d1, .d2], session, "envoyer la sortie du terminal à \(nomFournisseur(f))")) {
            return [.texte("BLOQUÉ PAR LA CONFIDENTIALITÉ : la sortie du terminal ne peut pas être envoyée à \(nomFournisseur(f)). "
                           + "Dis-le en une phrase et arrête-toi.")]
        }
        if modeAnalyse, Terminal.risque(commande) != nil { throw ErreurOutil(MODE_ANALYSE) }
        if let raison = Terminal.risque(commande),
           !(await demander("lancer dans le terminal « \(commande.prefix(200)) » (\(raison))")) {
            throw ErreurOutil("Refusé par l'utilisateur : ne lance pas cette commande, ni une autre qui ferait la même chose.")
        }
        try await sortieControlee("lancer cette commande", commande)
        try verifier()
        rejouable = false
        dire(.action, "terminal : \(commande.prefix(80))")
        let r = try await executeur.executer(commande, dossier: dossierTravail, delai: delai)
        let sortie = Terminal.preparerSortie(r.sortie)
        return [.texte("Code de sortie \(r.code)" + (r.depasse ? " (arrêtée : plus de \(Int(delai)) s)" : "") + "\n"
                       + (sortie.isEmpty ? "(aucune sortie)" : sortie))]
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
