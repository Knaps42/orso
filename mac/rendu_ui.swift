// Audit visuel : `Orso --rendu-ui <dossier>` dessine les VRAIES vues de la bulle (mac/bulle.swift) et du curseur
// d'Orso (Mac/Curseur.swift) dans tous leurs états, en PNG, puis quitte. Aucun moteur, aucun micro, aucune
// demande d'autorisation (seules ses propres fenêtres sont capturées), rien n'est envoyé.
// Pour chaque état, sur un damier (clair ou sombre, pour voir les bords, les coins et les ombres) :
//   <état>-<thème>-ecran@<n>x.png : la fenêtre telle que macOS la compose (la vérité : matériau, rognures),
//                                   à la densité de l'écran (1x sur une machine de CI) ;
//   <état>-<thème>@2x.png         : la même pile redessinée par SwiftUI à 2 pixels par point (texte net ; le verre
//                                   y est remplacé par un gris sombre, le texte qui défile montre son début) ;
//   curseur-… : même chose pour le curseur (redessiné par Core Animation pour le @2x).
// Des coins magenta marquent le cadre de chaque fenêtre, À L'EXTÉRIEUR : ce qui touche ces coins est rogné.
// etats.json : écran, taille de chaque fenêtre (calculée et réelle), texte tronqué ou non (hauteur que SwiftUI
// donne au texte comparée à sa place), côté de l'étiquette du curseur, méthode de chaque image.
import AppKit
import SwiftUI

@MainActor
final class RenduUI: NSObject, NSApplicationDelegate {
    static var actuel: RenduUI?
    let dossier: URL
    var rendus: [[String: Any]] = []
    var erreurs: [String] = []
    var infos: [String: Any] = [:]

    init(dossier: URL) { self.dossier = dossier }

    /// Point d'entrée (mac/main.swift, avant tout le reste). Ne revient pas : quitte à la fin.
    static func lancer(dossier: URL) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let r = RenduUI(dossier: dossier)
        actuel = r
        app.delegate = r
        // garde-fou : jamais bloqué plus de 4 minutes (etats.json est écrit après chaque rendu)
        DispatchQueue.global().asyncAfter(deadline: .now() + 240) {
            FileHandle.standardError.write(Data("rendu-ui : trop long, arrêté (résultats partiels)\n".utf8))
            exit(3)
        }
        app.run()
        exit(0)
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        Task { @MainActor in
            await self.toutRendre()
            self.ecrireEtats()
            print("rendu-ui : \(self.rendus.count) rendus dans \(self.dossier.path)")
            exit(self.erreurs.isEmpty ? 0 : 2)
        }
    }

    // MARK: déroulé

    func toutRendre() async {
        try? FileManager.default.createDirectory(at: dossier, withIntermediateDirectories: true)
        // machine de CI (variable CI) : on demande quand même à macOS de composer nos fenêtres ; chez l'utilisateur,
        // seulement s'il a déjà donné l'enregistrement de l'écran (aucune pop-up d'autorisation)
        CaptureOrso.essayerSansAutorisation = ProcessInfo.processInfo.environment["CI"] != nil
        let ecran = NSScreen.main ?? NSScreen.screens.first
        infos = [
            "macos": ProcessInfo.processInfo.operatingSystemVersionString,
            "ecran": ecran.map { ["l": Double($0.frame.width), "h": Double($0.frame.height),
                                  "visible_h": Double($0.visibleFrame.height), "echelle": Double($0.backingScaleFactor)] } ?? [:],
            "enregistrement_ecran_autorise": CGPreflightScreenCaptureAccess(),
            "capture_par_macos_tentee": CaptureOrso.serveurPermis,
        ]
        ecrireEtats()
        for theme in ["clair", "sombre"] {
            NSApp.appearance = NSAppearance(named: theme == "clair" ? .aqua : .darkAqua)
            for c in RenduUI.cas() {
                await rendreBulle(c.nom, theme: theme, messages: c.messages, niveau: c.niveau)
            }
            await rendreCurseurs(theme: theme)
        }
    }

    struct Cas {
        let nom: String
        let messages: [[String: Any]]
        var niveau: CGFloat = 0
    }

    /// Un texte français de `n` caractères environ, en phrases entières.
    static func texte(_ n: Int) -> String {
        let phrases = [
            "J'ai regardé ta page d'accueil : le titre est clair, mais le bouton d'inscription se perd sous l'image.",
            "Je te propose de le remonter juste sous le titre, en orange, avec le texte « Commencer gratuitement ».",
            "La section des tarifs est trop dense : trois colonnes suffisent, avec le prix en gros et deux lignes au plus.",
            "Les témoignages sont bien, garde les deux premiers et ajoute une photo pour chacun.",
            "En bas de page, le formulaire de contact demande six champs : le nom et l'adresse e-mail suffisent.",
            "Enfin, la page met quatre secondes à s'afficher sur mobile ; l'image du haut pèse 3 Mo, il faut la réduire.",
        ]
        var t = ""
        var i = 0
        while t.count < n {
            t += (t.isEmpty ? "" : " ") + phrases[i % phrases.count]
            i += 1
        }
        return t
    }

    static func cas() -> [Cas] {
        [
            // l'orbe seule : conversation ouverte, tu ne parles pas (repos), puis tu parles (niveau du micro moyen)
            Cas(nom: "orbe-repos", messages: [["etat": "ecoute"]], niveau: 0),
            Cas(nom: "orbe-ecoute", messages: [["etat": "ecoute"]], niveau: 0.5),
            // ta phrase n'est plus recopiée : il ne reste que l'orbe qui réfléchit
            Cas(nom: "orbe-apres-ta-phrase", messages: [["etat": "ecoute"],
                                                        ["etat": "reflechit", "texte": "Ouvre Safari et va sur la météo de Lyon", "sorte": "toi"]]),
            Cas(nom: "reponse-courte", messages: [["etat": "repos"], ["bulle": "Firefox ouvert.", "qui": "claude"]]),
            Cas(nom: "reponse-600", messages: [["etat": "repos"], ["bulle": texte(600), "qui": "claude"]]),
            Cas(nom: "reponse-3000", messages: [["etat": "repos"], ["bulle": texte(3000), "qui": "claude"]]),
            Cas(nom: "carte-action", messages: [["etat": "agit", "texte": "Je clique sur « Envoyer » dans Mail"]]),
            Cas(nom: "carte-systeme", messages: [["etat": "repos"], ["bulle": "Micro coupé : je n'entends plus rien.", "qui": "systeme"]]),
            Cas(nom: "accord", messages: [["etat": "accord", "texte": "Je supprime le fichier « rapport-final.pdf » ?"]]),
            Cas(nom: "deux-cartes", messages: [["etat": "agit", "texte": "J'ouvre Réglages Système"],
                                               ["bulle": texte(220), "qui": "claude"], ["etat": "repos"]]),
            Cas(nom: "trois-cartes-longues", messages: [["etat": "agit", "texte": "Je lis la page"],
                                                        ["bulle": texte(1400), "qui": "claude"],
                                                        ["bulle": texte(300), "qui": "systeme"], ["etat": "repos"]]),
        ]
    }

    // MARK: bulle

    func rendreBulle(_ nom: String, theme: String, messages: [[String: Any]], niveau: CGFloat) async {
        let b = Bulle()
        b.memoriserPlace = false
        b.reglerPourRendu(niveau: niveau)
        b.demarrer()
        for m in messages { b.recevoir(m) }
        // fondu d'entrée (0,22 s), animations de SwiftUI (0,34 s), réduction différée de la fenêtre (0,45 s)
        try? await Task.sleep(nanoseconds: 1_100_000_000)
        guard let w = b.fenetre else {
            erreurs.append("\(nom) \(theme) : pas de fenêtre")
            b.arreter()
            return
        }
        var r: [String: Any] = ["nom": nom, "theme": theme]
        for (k, v) in b.etatRendu() { r[k] = v }
        r["fenetre_visible"] = w.isVisible
        var fichiers: [String] = []
        let sombre = theme == "sombre"
        let c = await CaptureOrso.fenetresOrso(marge: 24, sombre: sombre, seulement: [w])
        r["capture"] = c.json
        if !c.png.isEmpty && c.cadres.contains(where: { $0.methode == "serveur" }) {      // sinon : le même rendu que le @2x
            let f = "\(nom)-\(theme)-ecran@\(Int(c.echelle.rounded()))x.png"
            if ecrire(c.png, f) { fichiers.append(f) }
        }
        if let img = b.imageVue(echelle: 2) {
            let cadre = CaptureOrso.cadreEcran(w)
            if let fin = CaptureOrso.composer([(img, cadre)], zone: cadre.insetBy(dx: -24, dy: -24), echelle: 2, sombre: sombre,
                                              reperes: [cadre]) {
                let f = "\(nom)-\(theme)@2x.png"
                if ecrire(CaptureOrso.png(fin), f) { fichiers.append(f) }
            }
        } else if fichiers.isEmpty {
            erreurs.append("\(nom) \(theme) : rendu SwiftUI impossible")
        }
        r["fichiers"] = fichiers
        if (r["texte_tronque"] as? Bool) == true { erreurs.append("\(nom) \(theme) : texte tronqué") }
        if (r["fenetre_trop_petite"] as? Bool) == true { erreurs.append("\(nom) \(theme) : fenêtre plus petite que la pile") }
        rendus.append(r)
        ecrireEtats()
        b.arreter()
        try? await Task.sleep(nanoseconds: 150_000_000)
    }

    // MARK: curseur

    func rendreCurseurs(theme: String) async {
        let ecran = CaptureEcran.ecrans().first?.1 ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let sombre = theme == "sombre"
        let positions: [(String, CGFloat)] = [("gauche", ecran.minX + 30), ("centre", ecran.midX), ("droite", ecran.maxX - 30)]
        for (nom, x) in positions {
            let tache = "rendu-\(nom)-\(theme)"
            let c = Curseurs.partage.curseur(tache, etiquette: "Safari")
            let p = CGPoint(x: x, y: ecran.midY)
            c.poser(p)
            try? await Task.sleep(nanoseconds: 400_000_000)
            var r = infosCurseur(c, p, ecran: ecran)
            r["nom"] = "curseur-\(nom)"
            r["theme"] = theme
            var fichiers: [String] = []
            let cap = await CaptureOrso.fenetresOrso(marge: 12, sombre: sombre, seulement: [c.fenetre])
            r["capture"] = cap.json
            if !cap.png.isEmpty && cap.cadres.contains(where: { $0.methode == "serveur" }) {
                let f = "curseur-\(nom)-\(theme)-ecran@\(Int(cap.echelle.rounded()))x.png"
                if ecrire(cap.png, f) { fichiers.append(f) }
            }
            if let img = c.imageCalques(echelle: 2) {
                let cadre = CaptureOrso.cadreEcran(c.fenetre)
                if let fin = CaptureOrso.composer([(img, cadre)], zone: cadre.insetBy(dx: -12, dy: -12), echelle: 2, sombre: sombre,
                                                  reperes: [cadre]) {
                    let f = "curseur-\(nom)-\(theme)@2x.png"
                    if ecrire(CaptureOrso.png(fin), f) { fichiers.append(f) }
                }
            }
            r["fichiers"] = fichiers
            if (r["etiquette_dans_l_ecran"] as? Bool) == false { erreurs.append("curseur-\(nom) \(theme) : étiquette hors de l'écran") }
            rendus.append(r)
            ecrireEtats()
            Curseurs.partage.retirer(tache)
        }
        // hystérésis : du centre au bord droit, puis un peu en arrière : l'étiquette ne rebascule pas
        let tache = "rendu-suite-\(theme)"
        let c = Curseurs.partage.curseur(tache, etiquette: "Safari")
        var suite: [[String: Any]] = []
        var bascules = 0
        var avant = c.coteEtiquette
        for x in [ecran.midX, ecran.maxX - 30, ecran.maxX - 140, ecran.maxX - 60, ecran.maxX - 200, ecran.maxX - 30,
                  ecran.midX + 40, ecran.midX - 80, ecran.minX + 30] {
            let p = CGPoint(x: x, y: ecran.midY)
            c.poser(p)
            if c.coteEtiquette != avant { bascules += 1 }
            avant = c.coteEtiquette
            suite.append(["x": Double(x), "cote": c.coteEtiquette.rawValue])
        }
        rendus.append(["nom": "curseur-suite", "theme": theme, "positions": suite, "bascules": bascules,
                       "attendu": "droite, gauche ×5 (près du bord droit), gauche au centre-droit, droite dans la moitié gauche : 2 bascules"])
        if bascules > 2 { erreurs.append("curseur-suite \(theme) : \(bascules) bascules de l'étiquette (2 attendues)") }
        Curseurs.partage.retirer(tache)
        ecrireEtats()
    }

    func infosCurseur(_ c: CurseurOrso, _ p: CGPoint, ecran: CGRect) -> [String: Any] {
        let l = c.largeurDeLEtiquette
        let gauche = p.x + CGFloat(PlacementEtiquette.decalage(c.coteEtiquette, largeur: Double(l)))
        let f = CaptureOrso.cadreEcran(c.fenetre)
        return [
            "point": ["x": Double(p.x), "y": Double(p.y)],
            "cote_etiquette": c.coteEtiquette.rawValue,
            "etiquette": ["x": Double(gauche), "l": Double(l)],
            "etiquette_dans_l_ecran": gauche >= ecran.minX && gauche + l <= ecran.maxX,
            "fenetre": ["x": Double(f.minX), "y": Double(f.minY), "l": Double(f.width), "h": Double(f.height)],
        ]
    }

    // MARK: fichiers

    @discardableResult
    func ecrire(_ d: Data, _ nom: String) -> Bool {
        do {
            try d.write(to: dossier.appendingPathComponent(nom))
            return true
        } catch {
            erreurs.append("\(nom) : \(error.localizedDescription)")
            return false
        }
    }

    func ecrireEtats() {
        var tout = infos
        tout["rendus"] = rendus
        tout["erreurs"] = erreurs
        let objet: Any = JSONSerialization.isValidJSONObject(tout) ? tout : ["erreur": "etats.json invalide", "erreurs": erreurs.map { String(describing: $0) }]
        if let d = try? JSONSerialization.data(withJSONObject: objet, options: [.prettyPrinted, .sortedKeys]) {
            try? d.write(to: dossier.appendingPathComponent("etats.json"))
        }
    }
}
