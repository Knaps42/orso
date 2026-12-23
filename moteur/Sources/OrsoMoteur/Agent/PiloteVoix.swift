import Foundation

// Voix (événements de l'Oreille), ordres locaux sans IA, gestes faits à la main depuis le téléphone,
// et canal d'essai (consignes .txt déposées dans un dossier, compte rendu JSON).

let NON_VOIX = Motif(#"^(?:non|nan|no|nope|refuse|je refuse|annule|surtout pas|pas ca|attends|attendez|stop)\b"#)
// la reconnaissance transcrit souvent un « oui » court en « We », un « non » en « No » : on les accepte
let OUI_VOIX = Motif(#"^(?:oui|ouais|ouai|wi|we|yes|yeah|ok|okay|vas-y|vas y|d'accord|c'est bon|autorise|j'autorise|je confirme|valide)\b"#)
/// « bah oui fais-le », « je t'ai dit oui », « feu vert », « mais fais-le » : un oui n'importe où dans la phrase (23/12 :
/// il répétait « oui, fais-le » et Orso répondait « oui ou non ? » en boucle)
let OUI_LARGE = Motif(#"(?:\boui\b|\bouais\b|feux? verts?|fais[- ]le|vas[- ]y|go\b|je t'ai dit oui|bien sur|evidemment|carrement|d'accord|autorise|je valide|valide)"#)

public enum Micro: Sendable { case mac, iphone }

extension Pilote {

    // MARK: voix

    /// Un événement de l'oreille (micro du Mac ou de l'iPhone) : même traitement pour tous.
    public func evenementVoix(_ e: Oreille.Evenement, micro: Micro = .mac) async {
        // l'écho d'Orso (ce qu'il vient de dire, renvoyé par le micro) n'est ni une demande, ni une précision,
        // ni un refus d'accord : jeté avant tout le reste (la voix n'est pas coupée non plus)
        if let t = Pilote.texteEntendu(e), echo.estEcho(t) {
            irritants.noter("echo", "écho d'Orso jeté (\(t.count) caractères)")
            if case .ordre = e, diagnosticActif(dossier, maintenant: horloge()) { journal.ecrire("écho d'Orso jeté : \(t.prefix(120))") }
            return
        }
        switch e {
        case .ordre(let texte, let sur, let nomme):
            paroleLe = .distantPast
            voyant.interrompre(par: texte)       // tu reprends la parole : Orso se tait
            coupureAnnoncee = false
            journal.ecrire(diagnosticActif(dossier, maintenant: horloge()) ? "ordre entendu : \(texte.prefix(200))" : "ordre entendu (\(texte.count) caractères)")
            let s = simplifier(texte)
            let oui = (OUI_VOIX.trouve(s) && s.split(separator: " ").count <= 5)
                || (OUI_LARGE.trouve(s) && !NON_VOIX.trouve(s) && !s.contains("pas fais") && !s.contains("ne fais pas"))
            if let a = accord, NON_VOIX.trouve(s), !OUI_LARGE.trouve(s) {
                repondre(a.id, false)
            } else if let a = accord, oui {
                // un accord à la voix exige une voix sûre ; micro du Mac sans voix encore apprise : la personne devant le Mac
                if sur || (micro == .mac && !(ecoute?.voixConnue ?? false)) {
                    repondre(a.id, true)
                } else {
                    dire(.systeme, "Je n'ai pas reconnu ta voix avec certitude : touche « Oui » pour autoriser.")
                }
            } else if let a = accord, relanceAccord != a.id, !Pilote.TAIS_TOI.entier(s), !Pilote.PARLE.entier(s),
                      !["ou en es-tu", "ou tu en es", "etat", "tu en es ou"].contains(s),
                      ConsigneUtilisateur.detecter(texte)?.durable != true {   // « arrête de me demander… » : notée, pas « oui ou non ? »
                // ni oui ni non : ce n'est pas un refus. On redemande une fois, court ; la phrase suivante décide.
                relanceAccord = a.id
                irritants.noter("accord_relance", "réponse ni oui ni non à une demande d'accord (\(texte.count) caractères)")
                ecoute?.ouvrirSession(30)
                dire(.systeme, "Je n'ai pas compris ta réponse : oui ou non ?")
                if voixPermise { prononcer("Oui ou non ?") }
            } else {
                let avant = dits, enFileAvant = enFile
                await instruction(texte, parVoix: true, nomme: nomme)
                // la phrase a donné une action (ordre, tâche) ou une réponse : elle peut servir à apprendre ta voix
                // (pas « une tâche tourne » : une phrase de la télé pendant une tâche n'a rien donné, elle ne prouve rien)
                if dits > avant + 1 || enFile > enFileAvant { ecoute?.voixUtile(texte) }
            }
        case .stop:
            precoce = nil
            numeroPhrase += 1
            voyant.taire()
            await arreter()
        case .presence:
            await annulerAnticipation()          // il parle à Orso : la préparation silencieuse s'arrête
            // « Orso » (ou « as », « os ») tout seul : « Oui ? » discret, dans la bulle seulement (jamais à voix haute)
            voyant.annoncer(.pense("Oui ?"))
            dernierEtat = ""                     // la bulle a changé d'état : le prochain état est réannoncé
            signaler()
        case .finSession:
            // « ne m'écoute plus » : la conversation (et la session du cerveau) se ferme
            precoce = nil
            await fermerConversation()
            dire(.systeme, "D'accord, je ne t'écoute plus. Dis « Orso » pour reprendre.", bulle: false)
            signaler()
        case .enSuspens(let t):
            paroleLe = horloge()                 // tu parles encore : les actions attendent la fin de ta phrase
            await annulerAnticipation()
            irritants.noter("phrase_coupee", t)
            // phrase manifestement coupée : rien à voix haute (sa voix aurait été recollée à ta phrase) ;
            // un indice discret dans la bulle, et la suite passe sans redire « Orso »
            if !coupureAnnoncee && !testEnCours {
                coupureAnnoncee = true
                ecoute?.ouvrirSession(Attention.SESSION)
                voyant.annoncer(.pense("… je t'écoute"))
                dernierEtat = ""                 // la bulle a changé d'état : le prochain état est réannoncé
            }
            await phraseEnSuspens(t)             // la partie claire (ouvrir Netflix) est faite sans attendre la suite
            signaler()
        case .partiel(let t, let fiable):
            await partiel(t, fiable: fiable)
        case .ignore(let t):
            precoce = nil                        // ce qui a été lancé sur un provisoire n'appartient à aucune phrase finale
            let raisons = ["(autre voix) ": "autre voix", "(écho) ": "écho d'Orso", "(nom mal compris) ": "nom mal compris",
                           "(voix pas apprise) ": "sans le nom, voix pas encore apprise", "(fragment) ": "bout de phrase sans suite"]
            let prefixe = raisons.keys.first { t.hasPrefix($0) }
            let raison = prefixe.map { raisons[$0]! } ?? "pas adressée à Orso"
            let net = prefixe.map { String(t.dropFirst($0.count)) } ?? t
            let diag = diagnosticActif(dossier, maintenant: horloge())
            // vie privée : souvent la phrase d'un tiers (télé, autre personne) ; son texte seulement en diagnostic
            if prefixe == "(nom mal compris) " {
                // la phrase commençait par un mot proche de « Orso » mais a été refusée : à corriger dans l'audit
                irritants.noter("nom_mal_compris", "début proche du nom, phrase refusée — \(net.count) caractères" + (diag ? " — \(net)" : ""))
            } else {
                irritants.noter("ignoree", "raison : \(raison) — \(net.count) caractères" + (diag ? " — \(net)" : ""))
            }
            if diag { journal.ecrire("entendu, pas pour Orso : \(t.prefix(120))") }
            entendus.append(String(t.prefix(60)))      // 5 dernières, en mémoire : seul « !etat » les montre
            if entendus.count > 5 { entendus.removeFirst() }
        case .voixApprise:
            irritants.noter("voix_apprise", "empreinte de la voix inscrite")
            dire(.systeme, "C'est bon, je reconnais ta voix : tu peux me parler sans dire « Orso ».")
        case .inscription(let reste):
            voyant.annoncer(.pense(reste > 1 ? "Encore \(reste) phrases…" : "Encore une phrase…"))
            dernierEtat = ""
        case .inscriptionRatee:
            irritants.noter("voix_inscription", "inscription ratée : phrases trop différentes (bruit ou autre voix)")
            dire(.systeme, "Je n'ai pas reconnu une seule et même voix (bruit ou autre voix ?). Dernier essai : trois phrases courtes.")
        case .inscriptionArretee(let echec):
            irritants.noter("voix_inscription", echec ? "inscription abandonnée après 2 essais" : "inscription annulée")
            dire(.systeme, echec ? "Je n'arrive pas à isoler ta voix (bruit ou autre voix ?) : je m'arrête là. Réessaie plus tard, au calme, "
                 + "ou continue à me parler en disant « Orso » : je l'apprendrai au fil des phrases."
                 : "D'accord, j'arrête d'apprendre ta voix.")
        case .autre:
            break
        }
    }

    /// Le texte entendu d'un événement qui pourrait être l'écho d'Orso.
    static func texteEntendu(_ e: Oreille.Evenement) -> String? {
        switch e {
        case .ordre(let t, _, _), .enSuspens(let t), .partiel(let t, _): return t
        default: return nil
        }
    }

    // MARK: ordres locaux

    func executerOrdres(_ ordres: [Ordre]) async throws {
        if actif { await arreter("Tu as repris la main : Orso s'est arrêté.") }
        repartir()
        let debut = Date()
        for (i, o) in ordres.enumerated() {
            if i > 0 {          // laisse l'appli ou la page s'ouvrir avant l'ordre suivant
                switch ordres[i - 1] {
                case .appli, .url, .clic: try await pause(1.5)
                default: try await pause(0.25)
                }
            }
            try verifier()
            switch o {
            case .voir: continue
            case .texte(let t): _ = try await mains.agir(.ecrire(t))
            case .touche(let k):
                if k == "Return", await systeme.dialogueOuvert(), !(await demander("appuyer sur Entrée dans une boîte de dialogue")) {
                    throw ErreurOutil("refusé")
                }
                _ = try await mains.agir(.touches(k))
            case .defiler(let s): _ = try await mains.agir(.defiler(nil, dx: 0, dy: s == "down" ? -8 : 8))
            case .media(let m): try await systeme.media(m)
            case .volume(let v): try await systeme.volume(v)
            case .quitter(let a): try await systeme.quitter(a)
            case .url(let u): _ = try await mains.ouvrir(u)
            case .appli(let a): _ = try await mains.ouvrir(a)
            case .elements:
                let p = try await lireVue()
                let b = p.actifs.filter { !$0.nom.isEmpty }
                if b.isEmpty { throw ErreurOutil("cette fenêtre n'expose aucun bouton") }
                voyant.annoncer(.systeme(b.prefix(30).map { "[\($0.ref)] \($0.nom.prefix(30))" }.joined(separator: " · ")))
            case .clic(let nom): try await cliquerNom(nom)
            }
        }
        dire(.action, String(format: "Fait en %.1f s, sans IA.", Date().timeIntervalSince(debut)))
    }

    /// « clique sur Lecture », « clique sur 3 » : jamais un contraire, jamais au hasard entre homonymes.
    func cliquerNom(_ cible0: String) async throws {
        let cible = simplifier(cible0)
        var choisi: (Noeud, VueFenetre)?
        if let ref = Int(cible) {
            guard vus[ref] != nil else { throw ErreurOutil("numéro inconnu ou périmé : redemande « montre les boutons »") }
            choisi = try await retrouver(ref)
        } else {
            for essai in 0..<3 {
                let v = try await mains.lireFenetre()
                if v.privee { throw ErreurOutil("fenêtre privée au premier plan : seul toi peux y agir") }
                let notes = Photo(v).actifs.map { (ressemblanceBouton(cible, simplifier($0.nom)), $0) }.filter { $0.0 > 0 }
                if let mieux = notes.map(\.0).max() {
                    let gagnants = notes.filter { $0.0 == mieux }.map(\.1)
                    if gagnants.count > 1 {
                        montrer(Photo(v))
                        throw ErreurOutil("plusieurs « \(cible) » : dis le numéro (\(gagnants.prefix(6).map { String($0.ref) }.joined(separator: ", ")))")
                    }
                    choisi = (gagnants[0], v)
                    break
                }
                if essai < 2 { try await pause(0.5) }       // une page peut finir de se charger
            }
        }
        guard let (n, v) = choisi else { throw ErreurOutil("aucun bouton de ce nom : essaie « montre les boutons »") }
        if SENSIBLE.trouve(simplifier(n.nom)), !(await demander("cliquer sur « \(n.nom.prefix(60)) »")) {
            throw ErreurOutil("refusé")
        }
        _ = try await mains.agirSur(EtapeElement(ref: n.ref, action: "clic"), vue: v)
    }

    // MARK: gestes du téléphone

    public func geste(_ g: Geste) { envoyer(.geste(g)) }

    func faireGeste(_ g: Geste) async throws {
        if actif { await arreter("Tu as repris la main : Orso s'est arrêté.") }
        repartir()
        let e = await systeme.ecran()
        func pt(_ x: Double, _ y: Double) -> Point {
            Point(x: e.x + min(max(x, 0), 1) * e.l, y: e.y + min(max(y, 0), 1) * e.h)
        }
        switch g {
        case .clic(let x, let y, let type):
            let fois = type == "double" || type == "second" ? 2 : 1
            _ = try await mains.agir(.clic(pt(x, y), bouton: type == "droit" ? "right" : "left", fois: fois))
        case .defiler(let x, let y, let n, let m):
            // le contenu suit le doigt, comme sur iPhone
            _ = try await mains.agir(.defiler(pt(x, y), dx: -max(-40, min(40, m)), dy: max(-40, min(40, n))))
        case .glisser(let de, let a):
            _ = try await mains.agir(.glisser(de: pt(de.x, de.y), vers: pt(a.x, a.y)))
        case .ecranSuivant:
            await systeme.ecranSuivant()
        case .ecrire(let t):
            _ = try await mains.agir(.ecrire(String(t.prefix(5000))))
        case .touche(let t, let fois):
            for _ in 0..<min(max(fois, 1), 100) { _ = try await mains.agir(.touches(t)) }
        }
    }

    /// Ordres directs envoyés par le téléphone (boutons de la page).
    public func ordres(_ o: [Ordre]) { envoyer(.ordres(o)) }

    // MARK: canal d'essai

    /// Une passe sur le dossier d'essai. Faux : canal fermé (drapeau absent, expiré ou fermé à la voix).
    @discardableResult
    public func traiterCanal(_ d: URL) async -> Bool {
        let fm = FileManager.default
        let drapeau = dossier.appendingPathComponent("canal")
        guard !canalFerme, let attr = try? fm.attributesOfItem(atPath: drapeau.path) else { return false }
        if let m = attr[.modificationDate] as? Date, horloge().timeIntervalSince(m) > 48 * 3600 {      // il expire seul au bout de 48 h
            try? fm.removeItem(at: drapeau)
            voyant.annoncer(.systeme("Canal d'essai fermé (48 h écoulées)."))
            return false
        }
        var estDossier: ObjCBool = false
        guard fm.fileExists(atPath: d.path, isDirectory: &estDossier), estDossier.boolValue else { return true }
        let resultats = d.appendingPathComponent("resultats")
        for vieux in (try? fm.contentsOfDirectory(at: resultats, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            if let m = (try? vieux.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
               horloge().timeIntervalSince(m) > 24 * 3600 { try? fm.removeItem(at: vieux) }   // comptes rendus effacés au bout de 24 h
        }
        let txt = ((try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "txt" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        for f in txt {
            guard let a = try? fm.attributesOfItem(atPath: f.path) else { continue }
            if let m = a[.modificationDate] as? Date, horloge().timeIntervalSince(m) < 1.5 { continue }   // peut-être encore en cours d'écriture
            if ((a[.size] as? NSNumber)?.intValue ?? 0) > 4000 {
                try? fm.moveItem(at: f, to: f.deletingPathExtension().appendingPathExtension("trop_long"))
                continue
            }
            guard let texte = try? String(contentsOf: f, encoding: .utf8) else { continue }
            // une consigne n'est traitée qu'UNE fois : si « x.lu » existe déjà (même nom réutilisé), le
            // renommage échouait en silence et « x.txt » était rejoué chaque seconde (12 h de boucle le 22/12)
            guard Self.marquerLu(f, fm: fm) else {
                irritants.noter("repetition", "canal d'essai : consigne \(f.lastPathComponent) impossible à marquer lue, ignorée")
                continue
            }
            try? fm.createDirectory(at: resultats, withIntermediateDirectories: true)
            let base = f.deletingPathExtension().lastPathComponent
            let r = await consigneEssai(texte.trimmingCharacters(in: .whitespacesAndNewlines),
                                        image: resultats.appendingPathComponent(base + ".png"))
            let sortie = resultats.appendingPathComponent(base + ".json")
            if let data = try? JSONSerialization.data(withJSONObject: r, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: sortie)
            }
        }
        return true
    }

    /// Renomme « x.txt » en « x.lu » (ou « x-2.lu », « x-3.lu »… si le nom est pris). Faux si le .txt est
    /// toujours là : la consigne ne doit alors pas être traitée (sinon elle reviendrait à chaque passe).
    static func marquerLu(_ f: URL, fm: FileManager = .default) -> Bool {
        let base = f.deletingPathExtension()
        for i in 1...50 {
            let cible = i == 1 ? base.appendingPathExtension("lu")
                               : base.deletingLastPathComponent().appendingPathComponent("\(base.lastPathComponent)-\(i).lu")
            if fm.fileExists(atPath: cible.path) { continue }
            if (try? fm.moveItem(at: f, to: cible)) != nil { return true }
        }
        if (try? fm.removeItem(at: f)) != nil { return true }
        return !fm.fileExists(atPath: f.path)
    }

    /// Canal d'essai : chaque fichier .txt déposé dans `d` est une consigne, traitée comme si tu l'avais dite.
    /// Toute demande d'accord y est refusée. Effacer le drapeau ~/.pilote-mac/canal coupe le canal.
    public func canal(_ d: URL) async {
        journal.ecrire("canal d'essai ouvert")
        while await traiterCanal(d) {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if Task.isCancelled { break }
        }
        journal.ecrire("canal d'essai fermé")
    }

    /// Une consigne du canal d'essai. `image` : où écrire l'image de « !capture » / « !capture_orso » (PNG 0600).
    func consigneEssai(_ texte: String, image: URL? = nil) async -> [String: Any] {
        let debut = Date()
        var r: [String: Any] = ["consigne": texte, "heure": ISO8601DateFormatter().string(from: horloge())]
        if texte == "!capture" || texte == "!capture_orso" {
            // audit visuel : tout l'écran (fenêtres d'Orso comprises, fenêtres privées noircies) ou les fenêtres
            // d'Orso seules, composées sur un damier, avec leurs cadres. Rien ne quitte le Mac.
            guard let c = await systeme.captureAudit(ecranEntier: texte == "!capture", dossier: dossier) else {
                r["erreur"] = "capture impossible (pas d'app, ou macOS refuse l'enregistrement de l'écran à Orso)"
                return r
            }
            for (k, v) in c.json { r[k] = v }
            guard !c.png.isEmpty else {
                r["remarque"] = "aucune fenêtre d'Orso affichée"
                return r
            }
            guard let f = image else {
                r["erreur"] = "pas de dossier où écrire l'image"
                return r
            }
            do {
                try ecrireFichierPrive(c.png, f)
                r["image"] = f.lastPathComponent
            } catch {
                r["erreur"] = "image non écrite : \(error.localizedDescription)"
            }
            return r
        }
        // l'utilisateur parle à Orso (ou vient de le faire) : une consigne d'essai ne doit pas se mêler à sa conversation
        if !texte.hasPrefix("!"), horloge().timeIntervalSince(derniereParoleUtilisateur) < 600 || (actif && !testEnCours) {
            r["refus"] = "l'utilisateur utilise Orso : consigne d'essai non envoyée (réessaie plus tard)"
            return r
        }
        if texte == "!etat" {
            let c = await cerveauDisponible("")     // vérification muette : aucune annonce de repli à voix haute
            r["confidentialite"] = politique.etat()
            r["ia_permise"] = iaPermise(c)
            r["cerveau"] = c?.nomAffiche ?? NSNull()
            r["conversation"] = ["ouverte": session != nil, "cerveau": session?.nomAffiche ?? NSNull(),
                                 "inactive_depuis_s": session == nil ? NSNull() : Int(horloge().timeIntervalSince(derniereActivite))] as [String: Any]
            r["voix"] = ecoute != nil
            r["voix_inscrite"] = ecoute?.voixConnue ?? false
            r["autorisations"] = await systeme.autorisationManquante(outil: "voir") ?? "ok"
            r["entendu_sans_nom"] = entendus
            r["procedures"] = recettes.d.keys.sorted()
            r["journal"] = histoire.suffix(15).map { ["qui": $0.qui, "texte": $0.texte] }
            return r
        }
        if texte.hasPrefix("!") {
            r["erreur"] = "commande d'essai inconnue du moteur Swift (connues : !etat, !capture, !capture_orso)"
            return r
        }
        var attente = 0
        while occupe && attente < 600 {          // attend la fin de la tâche précédente
            try? await Task.sleep(nanoseconds: 500_000_000)
            attente += 1
        }
        journalEssai = []
        essaiDebut = horloge()
        testEnCours = true
        let confirmer = confirmerTout
        confirmerTout = false                    // essai en autonome : seul le sensible demande (et est refusé)
        await instruction(texte)
        try? await Task.sleep(nanoseconds: UInt64(max(0.05, rythme) * 1e9))
        while occupe && Date().timeIntervalSince(debut) < 300 { try? await Task.sleep(nanoseconds: 50_000_000) }
        if occupe { await arreter("Arrêté : essai trop long (5 min).") }
        testEnCours = false
        confirmerTout = confirmer
        if let v = try? await mains.lireFenetre() {
            r["apres"] = v.privee ? ["appli": "(privée)"] : ["appli": v.appli, "fenetre": String(v.titre.prefix(120)), "elements": v.elements.count] as [String: Any]
        }
        r["duree_s"] = (Date().timeIntervalSince(debut) * 10).rounded() / 10
        r["evenements"] = journalEssai
        return r
    }
}
