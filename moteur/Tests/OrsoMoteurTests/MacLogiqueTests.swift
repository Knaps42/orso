import XCTest
@testable import OrsoMoteur

/// Logique du pilotage du Mac, sans AppKit (port de pilote_mac.py et ecran.py).
final class MacLogiqueTests: XCTestCase {
    // MARK: ressemblance

    func testRatioCommePython() {
        // valeurs de difflib.SequenceMatcher(None, a, b).ratio()
        XCTAssertEqual(ressemblanceTexte("abcd", "bcde"), 0.75, accuracy: 1e-9)
        XCTAssertEqual(ressemblanceTexte("safari", "safarri"), 12.0 / 13.0, accuracy: 1e-9)
        XCTAssertEqual(ressemblanceTexte("", ""), 1)
        XCTAssertEqual(ressemblanceTexte("activer", "desactiver"), 14.0 / 17.0, accuracy: 1e-9)
        XCTAssertEqual(ressemblanceTexte("lecture", "lectures"), 14.0 / 15.0, accuracy: 1e-9)
    }

    func testRessemblance() {
        XCTAssertEqual(ressemblanceBouton("lecture", "lecture"), 1)
        XCTAssertEqual(ressemblanceBouton("activer", "desactiver"), 0)               // jamais le contraire
        XCTAssertEqual(ressemblanceBouton("enregistrer", "ne pas enregistrer"), 0)   // négation d'un seul côté
        XCTAssertEqual(ressemblanceBouton("envoyer", "envoyer le message"), 0.95)
        XCTAssertEqual(ressemblanceBouton("lecture", "lectures"), 14.0 / 15.0, accuracy: 1e-9)
        XCTAssertEqual(ressemblanceBouton("lecture", "electure"), 0)                  // début différent
        XCTAssertEqual(ressemblanceBouton("ok", "ok annuler"), 0)                     // cible trop courte pour le mot entier
    }

    func testSensible() {
        for n in ["Supprimer", "Envoyer", "Payer", "Passer la commande", "Ne pas enregistrer", "Se déconnecter", "Quitter"] {
            XCTAssertTrue(sensible(n), n)
        }
        for n in ["Continuer", "Pays", "Virtuel", "Lecture", "Enregistrer", "Ouvrir"] { XCTAssertFalse(sensible(n), n) }
    }

    // MARK: numérotation

    func testNumeroterTrieEtDedoublonne() {
        let ecran = Rectangle(x: 0, y: 0, l: 1000, h: 800)
        let bruts = [
            ElementBrut(nom: "Droite", role: "bouton", x: 500, y: 100, l: 40, h: 20),
            ElementBrut(nom: "Gauche", role: "bouton", x: 10, y: 103, l: 40, h: 20),   // même ligne (à 12 points près)
            ElementBrut(nom: "Bas", role: "lien", x: 10, y: 400, l: 40, h: 20),
            ElementBrut(nom: "Doublon", role: "bouton", x: 501, y: 101, l: 40, h: 20),  // même endroit
            ElementBrut(nom: "", role: "bouton", x: 10, y: 600, l: 40, h: 20),          // sans nom
            ElementBrut(nom: "Ailleurs", role: "bouton", x: 1200, y: 10, l: 40, h: 20), // autre écran
        ]
        let n = numeroter(bruts, ecran: ecran)
        XCTAssertEqual(n.map(\.nom), ["Gauche", "Droite", "Bas"])
        XCTAssertEqual(n.map(\.n), [1, 2, 3])
        XCTAssertNotNil(retrouverElement(n[1], dans: numeroter(bruts, ecran: ecran)))
        var bouge = bruts; bouge[0].x += 30
        XCTAssertNil(retrouverElement(n[1], dans: numeroter(bouge, ecran: ecran)))
    }

    func testChoisirParNom() {
        let e = numeroter([ElementBrut(nom: "Lecture", role: "bouton", x: 0, y: 0, l: 20, h: 20),
                           ElementBrut(nom: "Pause", role: "bouton", x: 100, y: 0, l: 20, h: 20),
                           ElementBrut(nom: "Pause", role: "bouton", x: 200, y: 0, l: 20, h: 20)],
                          ecran: Rectangle(x: 0, y: 0, l: 500, h: 500))
        if case .un(let x) = choisirParNom("lecture", dans: e) { XCTAssertEqual(x.nom, "Lecture") } else { XCTFail() }
        if case .plusieurs(let ns) = choisirParNom("Pause", dans: e) { XCTAssertEqual(ns, [2, 3]) } else { XCTFail() }
        if case .aucun = choisirParNom("Désactiver", dans: e) {} else { XCTFail() }
    }

    // MARK: applis

    func testLsappinfo() {
        let t = """
        2 apps; 1 hidden
         1) "Finder" ASN:0x0-0x1001:
            bundleID="com.apple.finder"
            type="Foreground"
         2) "Dock" ASN:0x0-0x2002:
            bundleID="com.apple.dock"
            type="UIElement"
         3) "Safari" ASN:0x0-0x3003:
            bundleID="com.apple.Safari"
            type="Foreground"
        """
        XCTAssertEqual(analyserLsappinfo(t), ["com.apple.finder": "Finder", "com.apple.Safari": "Safari"])
    }

    func testAppliProche() {
        let installees = ["Safari", "Notes", "Calculator", "Firefox", "Mail"]
        XCTAssertEqual(appliProche("sa farée", choix: installees), "Safari")
        XCTAssertEqual(appliProche("calculette", choix: installees), "Calculator")      // nom français
        XCTAssertEqual(appliProche("fire fox", choix: installees), "Firefox")
        XCTAssertNil(appliProche("bonjour", choix: installees))
    }

    func testClasserCible() {
        let m = "/Users/moi"
        XCTAssertEqual(classerCible("~/Documents/a.txt", maison: m), .fichier("/Users/moi/Documents/a.txt"))
        XCTAssertEqual(classerCible("le monde point fr", maison: m), .url("https://lemonde.fr"))
        XCTAssertEqual(classerCible("https://exemple.fr/Page?q=A", maison: m), .url("https://exemple.fr/Page?q=A"))
        XCTAssertEqual(classerCible("Netflix", maison: m), .url("https://www.netflix.com"))
        XCTAssertEqual(classerCible("Netflix", maison: m, appliExiste: { _ in true }), .appli("Netflix"))
        XCTAssertEqual(classerCible("calculette", maison: m), .appli("Calculator"))
        XCTAssertEqual(classerCible("Safari", maison: m), .appli("Safari"))
        XCTAssertNil(classerCible("rm -rf /; echo", maison: m))
    }

    func testCheminAutorise() {
        let existe: (String) -> Bool = { _ in true }
        XCTAssertEqual(cheminAutorise("/Users/moi/Documents/a.pdf", maison: "/Users/moi", existe: existe), "/Users/moi/Documents/a.pdf")
        XCTAssertNil(cheminAutorise("/Users/moi/.ssh/id", maison: "/Users/moi", existe: existe))
        XCTAssertNil(cheminAutorise("/Users/moi/x.command", maison: "/Users/moi", existe: existe))
        XCTAssertNil(cheminAutorise("/Users/moi/../autre/a.pdf", maison: "/Users/moi", existe: existe))
        XCTAssertNil(cheminAutorise("/etc/hosts", maison: "/Users/moi", existe: existe))
        XCTAssertNil(cheminAutorise("/Users/moi/absent.pdf", maison: "/Users/moi", existe: { _ in false }))
    }

    func testSpotlight() {
        XCTAssertEqual(requeteSpotlight("rapport \"x\"*"), "kMDItemDisplayName == \"*rapport  x*\"cd")
        XCTAssertEqual(requeteSpotlight("bonjour", sorte: "contenu"), "kMDItemTextContent == \"bonjour\"cd")
        XCTAssertNil(requeteSpotlight(" * "))
        let sortie = "/Users/moi/Documents/projets/b/rapport.pdf\n/Users/moi/rapport.txt\n/Users/moi/.cache/rapport\n" +
            "/Users/moi/Library/x/rapport\n/Users/moi/code/node_modules/rapport.js"
        XCTAssertEqual(trierSpotlight(sortie, maison: "/Users/moi"), ["~/rapport.txt", "~/Documents/projets/b/rapport.pdf"])
    }

    // MARK: confidentialité

    func testTerminalNestPlusPrive() {
        let mots = MOTS_PRIVES.map(simple)
        XCTAssertFalse(estPrive("Terminal — zsh — 80×24", mots: mots))
        XCTAssertFalse(estPrive("iTerm2", mots: mots))
        XCTAssertFalse(estPrive("Warp", mots: mots))
        XCTAssertTrue(estPrive("1Password 8", mots: mots))
        XCTAssertTrue(estPrive("Safari Navigation privée", mots: mots))
        XCTAssertFalse(estPrive("Banquet de Noël", mots: mots))      // mot entier seulement
    }

    func testFichierPriveMigre() throws {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("orso-prive-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: d) }
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        // fichier de l'ancienne version : Terminal y était
        try "1password\nterminal\niterm2\nma banque perso\n".write(to: d.appendingPathComponent("prive.txt"), atomically: true, encoding: .utf8)
        XCTAssertEqual(motsPrives(dossier: d), ["1password", "ma banque perso"])
        // si l'utilisateur remet Terminal ensuite, on le respecte
        try "1password\nterminal\n".write(to: d.appendingPathComponent("prive.txt"), atomically: true, encoding: .utf8)
        XCTAssertEqual(motsPrives(dossier: d), ["1password", "terminal"])
        // fichier neuf
        let d2 = d.appendingPathComponent("neuf")
        XCTAssertEqual(motsPrives(dossier: d2), MOTS_PRIVES.map(simple))
    }

    func testZonesPrivees() {
        let ecran = Rectangle(x: 0, y: 0, l: 1000, h: 1000)
        let f = [FenetreVisible(nom: "Bitwarden Coffre", cadre: Rectangle(x: 0, y: 0, l: 400, h: 400), couche: 0),
                 FenetreVisible(nom: "Safari Accueil", cadre: Rectangle(x: 100, y: 100, l: 800, h: 800), couche: 0),
                 FenetreVisible(nom: "Banque voile", cadre: Rectangle(x: 0, y: 0, l: 1000, h: 1000), couche: 3)]
        let (zones, devant) = zonesPrivees(f, nomActif: "", mots: MOTS_PRIVES, ecran: ecran)
        XCTAssertTrue(devant)
        XCTAssertEqual(zones, [Rectangle(x: 0, y: 0, l: 400, h: 400)])      // la couche plein écran n'est pas noircie
        let (_, devant2) = zonesPrivees(Array(f.dropFirst()), nomActif: "Safari", mots: MOTS_PRIVES, ecran: ecran)
        XCTAssertFalse(devant2)
        let (_, devant3) = zonesPrivees(Array(f.dropFirst()), nomActif: "Trousseau d'accès", mots: MOTS_PRIVES, ecran: ecran)
        XCTAssertTrue(devant3)
    }

    // MARK: touches et danger

    func testCombinaisons() throws {
        let c = try combinaison("cmd+shift+t")
        XCTAssertTrue(c.cmd && c.shift && !c.alt && !c.ctrl)
        XCTAssertEqual(c.touche, .caractere("t"))
        XCTAssertEqual(try combinaison("Return").touche, .code(36))
        XCTAssertEqual(try combinaison("+").touche, .caractere("+"))
        XCTAssertEqual(try combinaison("cmd+plus").touche, .caractere("+"))
        XCTAssertEqual(try combinaison("page down").touche, .code(121))
        XCTAssertEqual(try combinaison("media_play_pause").touche, .media(16))
        XCTAssertNil(try combinaison("shift").touche)
        XCTAssertThrowsError(try combinaison("cmd+truc"))
        XCTAssertThrowsError(try combinaison("a+b"))
    }

    func testDanger() {
        let p = Point(x: 10, y: 10)
        XCTAssertEqual(dangerAction(.clic(p), nomSousPoint: { "Supprimer le fichier" }, dialogue: { false }), "Supprimer le fichier")
        XCTAssertNil(dangerAction(.clic(p), nomSousPoint: { "Ouvrir" }, dialogue: { true }))
        XCTAssertNil(dangerAction(.clic(p, bouton: "right"), nomSousPoint: { "Supprimer" }, dialogue: { false }))
        XCTAssertNotNil(dangerAction(.touches("return"), nomSousPoint: { "" }, dialogue: { true }))
        XCTAssertNotNil(dangerAction(.touches("cmd+d"), nomSousPoint: { "" }, dialogue: { true }))
        XCTAssertNil(dangerAction(.touches("return"), nomSousPoint: { "" }, dialogue: { false }))
        XCTAssertNil(dangerAction(.touches("cmd+t"), nomSousPoint: { "" }, dialogue: { true }))
        XCTAssertNotNil(dangerAction(.ecrire("oui\n"), nomSousPoint: { "" }, dialogue: { true }))
        XCTAssertNil(dangerAction(.ecrire("oui"), nomSousPoint: { "" }, dialogue: { true }))
    }

    func testDecrire() {
        XCTAssertEqual(decrire(.clic(Point(x: 0, y: 0), fois: 2)), "double-clic")
        XCTAssertEqual(decrire(.clic(Point(x: 0, y: 0), bouton: "right")), "clic droit")
        XCTAssertEqual(decrire(.clic(Point(x: 0, y: 0), touches: "cmd")), "clic avec cmd")
        XCTAssertEqual(decrire(.defiler(nil, dx: 0, dy: -8)), "défiler down x8")
        XCTAssertEqual(decrire(.ecrire("bonjour")), "écrire « bonjour »")
        XCTAssertEqual(decrire(.attendre(2)), "attendre 2 s")
    }

    // MARK: coordonnées, images, voix

    func testCoordonnees() {
        let c = Capture(jpeg: Data(), largeur: 1280, hauteur: 800, echelle: 1.5, origine: Point(x: 100, y: 0))
        XCTAssertEqual(c.versEcran(Point(x: 10, y: 20)), Point(x: 115, y: 30))
        XCTAssertEqual(c.versImage(Point(x: 115, y: 30)), Point(x: 10, y: 20))
        XCTAssertNil(c.versImage(Point(x: 50, y: 30)))
        XCTAssertEqual(borner(Point(x: 0, y: 0), ecran: Rectangle(x: 0, y: 0, l: 100, h: 100)), Point(x: 2, y: 2))
        XCTAssertEqual(borner(Point(x: 500, y: 50), ecran: Rectangle(x: 0, y: 0, l: 100, h: 100)), Point(x: 98, y: 50))
        XCTAssertTrue(tailleReduite(2880, 1800) == (1280, 800))
        XCTAssertTrue(tailleReduite(800, 600) == (800, 600))
        XCTAssertTrue(tailleReduite(320, 200, agrandir: true) == (1280, 800))
        XCTAssertEqual(pointsChanges([0, 10, 100, 200], [0, 30, 100, 0]), 2)
    }

    func testVoix() {
        let v = trierVoix([VoixDispo(nom: "Jacques", identifiant: "j", qualite: 1),
                           VoixDispo(nom: "Thomas", identifiant: "t", qualite: 1),
                           VoixDispo(nom: "Audrey (Premium)", identifiant: "a", qualite: 3),
                           VoixDispo(nom: "Marie", identifiant: "m", qualite: 2)])
        XCTAssertEqual(v.map(\.identifiant), ["a", "m", "t", "j"])
        XCTAssertEqual(choisirVoix("masculine", parmi: v, actuelle: 0), 2)
        XCTAssertEqual(choisirVoix("féminine", parmi: v, actuelle: 2), 0)
        XCTAssertEqual(choisirVoix("", parmi: v, actuelle: 3), 0)           // la suivante, en boucle
        XCTAssertEqual(choisirVoix("change", parmi: v, actuelle: 0), 1)
        XCTAssertNil(choisirVoix("x", parmi: [], actuelle: nil))
    }
}

/// L'écran en texte (port de ecran.py).
final class EcranTexteTests: XCTestCase {
    func bruts() -> [NoeudBrut] {
        [NoeudBrut(ax: "AXButton", nom: "", x: 0, y: 0, l: 50, h: 20),
         NoeudBrut(ax: "AXStaticText", nom: "", valeur: "Envoyer", x: 2, y: 2, l: 40, h: 16, parent: 0),
         NoeudBrut(ax: "AXTextField", nom: "Code de sécurité", valeur: "123", x: 0, y: 40, l: 100, h: 20),
         NoeudBrut(ax: "AXStaticText", nom: "", valeur: "IBAN FR76 3000 6000 0112 3456 7890 189", x: 0, y: 80, l: 300, h: 20),
         NoeudBrut(ax: "AXCheckBox", nom: "Se souvenir", valeur: "1", x: 0, y: 120, l: 20, h: 20),
         NoeudBrut(ax: "AXTextField", nom: "Objet", valeur: "Bonjour", x: 0, y: 160, l: 200, h: 20, focus: true),
         NoeudBrut(ax: "AXButton", nom: "Annuler", x: 60, y: 0, l: 50, h: 20, inactif: true),
         NoeudBrut(ax: "AXGroup", nom: "conteneur", x: 0, y: 0, l: 500, h: 500)]
    }

    func testPreparerEtTexte() throws {
        var lecture = LectureFenetre(appli: "Mail", fenetre: "Nouveau message", bruts: bruts())
        let vue = VueEcran { lecture }
        let p = try vue.regarder()
        let t = p.vue.texte()
        XCTAssertEqual(t, """
        Appli : Mail — fenêtre « Nouveau message »
        [1] bouton « Envoyer »
        [2] champ « Code de sécurité » (rempli par l'utilisateur seulement)
        · IBAN ••• 189
        [3] case « Se souvenir » (coché)
        [4] champ « Objet » = « Bonjour » ← curseur ici
        [5] bouton « Annuler » (grisé)
        """)
        XCTAssertFalse(t.contains("123"))                    // valeur d'un champ secret jamais lue
        XCTAssertTrue(p.vue.elements.first { $0.ref == 2 }!.secret)
        XCTAssertEqual(p.vue.texte(filtre: "objet").components(separatedBy: "\n").count, 2)
        // références stables d'une lecture à l'autre, même si l'ordre change
        lecture.bruts.swapAt(4, 6)
        let p2 = try vue.regarder()
        XCTAssertEqual(p2.vue.elements.first { $0.nom == "Annuler" }?.ref, 5)
        XCTAssertEqual(p2.vue.elements.first { $0.nom == "Se souvenir" }?.ref, 3)
    }

    func testRetrouverRefuseUnElementQuiABouge() throws {
        var lecture = LectureFenetre(appli: "Mail", fenetre: "M", bruts: bruts())
        let vue = VueEcran { lecture }
        _ = try vue.regarder()
        XCTAssertEqual(try vue.retrouver(1).0.nom, "Envoyer")
        XCTAssertThrowsError(try vue.retrouver(99))
        lecture.bruts[0].y = 300
        lecture.bruts[1].y = 302
        XCTAssertThrowsError(try vue.retrouver(1)) { XCTAssertTrue("\($0.localizedDescription)".contains("bougé")) }
        lecture.bruts.remove(at: 6)
        _ = try vue.regarder()
        XCTAssertThrowsError(try vue.retrouver(5)) { XCTAssertTrue("\($0.localizedDescription)".contains("plus à l'écran")) }
    }

    func testDifference() throws {
        var lecture = LectureFenetre(appli: "Mail", fenetre: "M", bruts: bruts())
        let vue = VueEcran { lecture }
        let avant = try vue.regarder().vue
        XCTAssertTrue(EcranMac.difference(avant, try vue.photographier().vue).hasPrefix("Rien n'a changé"))
        lecture.bruts[5].valeur = "Salut"
        lecture.bruts.append(NoeudBrut(ax: "AXButton", nom: "Joindre", x: 0, y: 200, l: 50, h: 20))
        lecture.bruts.remove(at: 6)
        let d = EcranMac.difference(avant, try vue.photographier().vue)
        XCTAssertEqual(d, """
        Appli : Mail — fenêtre « M »
        Modifié :
        [4] champ « Objet » = « Salut » ← curseur ici
        Apparu :
        [6] bouton « Joindre »
        Disparu :
        [5] bouton « Annuler » (grisé)
        """)
        lecture.appli = "Safari"
        XCTAssertTrue(EcranMac.difference(avant, try vue.photographier().vue).hasPrefix("Nouvelle vue."))
    }

    func testPauvreEtPrivee() throws {
        XCTAssertTrue(EcranMac.estPauvre(appli: "Jeu", elements: []))
        let lecture = LectureFenetre(appli: "Safari", fenetre: "Vidéo", bruts: (0..<6).map {
            NoeudBrut(ax: "AXButton", nom: "b\($0)", x: Double($0) * 30, y: 0, l: 20, h: 20) })
        XCTAssertTrue(try VueEcran { lecture }.regarder().vue.pauvre)          // navigateur sans contenu
        let privee = try VueEcran { LectureFenetre(appli: "1Password", fenetre: "Coffre", bruts: self.bruts(), privee: true) }.regarder()
        XCTAssertTrue(privee.vue.privee)
        XCTAssertTrue(privee.vue.elements.isEmpty)
        XCTAssertFalse(privee.vue.texte().contains("Envoyer"))
    }

    func testStabiliser() throws {
        var n = 0
        let vue = VueEcran {
            n += 1
            return LectureFenetre(appli: "A", fenetre: "F", bruts: [NoeudBrut(ax: "AXButton", nom: n < 3 ? "charge \(n)" : "prêt", l: 5, h: 5)])
        }
        var t = 0.0
        vue.dormir = { t += $0 }
        vue.horloge = { t }
        XCTAssertEqual(try vue.stabiliser().noeuds.first?.nom, "prêt")
    }

    func testEtapes() {
        XCTAssertNoThrow(try EcranMac.verifierEtapes([EtapeElement(ref: 3, action: "clic"), EtapeElement(ref: 0, action: "touche", texte: "return")]))
        XCTAssertThrowsError(try EcranMac.verifierEtapes([]))
        XCTAssertThrowsError(try EcranMac.verifierEtapes([EtapeElement(ref: 0, action: "clic")]))
        XCTAssertThrowsError(try EcranMac.verifierEtapes([EtapeElement(ref: 1, action: "ecrire")]))
        XCTAssertThrowsError(try EcranMac.verifierEtapes([EtapeElement(ref: 1, action: "formater")]))
        // nouvelles actions d'accessibilité (sans souris)
        XCTAssertNoThrow(try EcranMac.verifierEtapes([EtapeElement(ref: 2, action: "choisir", texte: "France"),
                                             EtapeElement(ref: 3, action: "augmenter"), EtapeElement(ref: 4, action: "valider")]))
        XCTAssertThrowsError(try EcranMac.verifierEtapes([EtapeElement(ref: 2, action: "choisir")]))
        XCTAssertEqual(EcranMac.libelle(EtapeElement(ref: 2, action: "choisir", texte: "France"), nom: "Pays"), "choisir « France » dans « Pays »")
        XCTAssertEqual(EcranMac.libelle(EtapeElement(ref: 3, action: "ecrire", texte: "bonjour"), nom: "Objet"), "écrire « bonjour » dans « Objet »")
        XCTAssertEqual(EcranMac.libelle(EtapeElement(ref: 3, action: "clic")), "cliquer sur [3]")
    }

    func testElementVueDecodeAncienJSON() throws {
        let json = #"{"ref":1,"role":"AXButton","nom":"OK","cadre":{"x":0,"y":0,"l":1,"h":1},"actif":true}"#
        let e = try JSONDecoder().decode(ElementVue.self, from: Data(json.utf8))
        XCTAssertFalse(e.focus); XCTAssertFalse(e.secret)
    }
}
