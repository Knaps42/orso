import XCTest
@testable import OrsoMoteur

final class AttentionTests: XCTestCase {
    func pourMoi(_ t: String) -> Bool { Attention(nom: "Orso").analyser(t).pourMoi }

    func testQuestionsAdressees() {
        for t in ["Orsault, m'entends-tu?", "Orso, m'entends-tu ?", "Orso tu m'entends ?", "Orso, tu es là ?",
                  "Orsot ouvre la calculette", "Orsaud, ouvre Safari", "Dis Orso, mets de la musique", "Ouvre Safari, Orso"] {
            XCTAssertTrue(pourMoi(t), t)
        }
    }
    func testOnParleDeLui() {
        for t in ["Orso est sympa", "Orso m'a dit non", "Orso il est lent"] { XCTAssertFalse(pourMoi(t), t) }
    }
    func testSansNomHorsConversation() {
        for t in ["Par seulement tant plus.", "Spicers.", "Alors comme une histoire d'amour", "Tu viens manger ce soir ?"] {
            XCTAssertFalse(pourMoi(t), t)
        }
    }
    func testFormulationsNaturelles() {
        for t in ["J'aimerais que tu ouvres Safari", "Je voudrais que tu lances la calculette", "Est-ce que tu pourrais ouvrir Safari",
                  "Il faudrait que tu mettes le son un peu plus fort", "J'ai besoin que tu recherches mon dernier document",
                  "Aide-moi à trouver le fichier", "Connecte-toi"] {
            // sans le nom : seulement TA voix reconnue (la télé disait « ouvre … ») ; avant l'inscription, noté sans rien lancer
            XCTAssertTrue(Attention(nom: "Orso").analyser(t, voixSure: true, voixConnue: true).pourMoi, t)
            let r = Attention(nom: "Orso").analyser(t)
            XCTAssertFalse(r.pourMoi, t)
            XCTAssertTrue(r.sansNomAvantVoix, t)
            XCTAssertTrue(Attention(nom: "Orso").analyser("Orso, " + t).pourMoi, t)
        }
    }
    /// Le défaut du 21/12 : pendant la partie d'échecs, « Tu dois jouer vite » était jeté.
    func testConversationOuverteToutPasse() {
        let a = Attention(nom: "Orso")
        XCTAssertTrue(a.analyser("Orso, lance une partie d'échecs").pourMoi)
        for t in ["Tu dois jouer vite.", "Qu'est-ce qui n'est pas clair avec tu dois jouer vite", "Moins d'une seconde par coup.",
                  "Oublie pas que c'est une 3-2", "Que tu le fermes"] {
            let r = a.analyser(t)
            XCTAssertTrue(r.pourMoi, t)
            XCTAssertFalse(r.nomme, t)
        }
    }
    func testTacheEnCoursGardeLaConversation() {
        var t: TimeInterval = 0
        let a = Attention(nom: "Orso"); a.horloge = { t }
        XCTAssertTrue(a.analyser("Orso, ouvre Safari").pourMoi)
        t = 1000
        XCTAssertFalse(a.analyser("Tu dois jouer vite").pourMoi)      // conversation expirée (15 min)
        a.occupe = true
        XCTAssertTrue(a.analyser("Tu dois jouer vite").pourMoi)       // mais une tâche tourne : c'est pour Orso
    }
    func testFinDeConversation() {
        let a = Attention(nom: "Orso")
        XCTAssertTrue(a.analyser("Orso").pourMoi)
        XCTAssertFalse(a.analyser("ne m'écoute plus").pourMoi)
        XCTAssertFalse(a.enSession)
        a.ouvrirSession()
        XCTAssertFalse(a.analyser("Orso, arrête de m'écouter").pourMoi)
        XCTAssertFalse(a.enSession)
    }
    func testNomRetireDeLaPhrase() {
        XCTAssertEqual(Attention(nom: "Orso").analyser("Orsault, ouvre Safari.").phrase, "ouvre Safari")
        XCTAssertEqual(Attention(nom: "Orso").analyser("Ouvre Safari, Orso").phrase, "Ouvre Safari")
    }
    func testTexte() {
        XCTAssertEqual(simple("  Écoute-MOI… bien ! "), "ecoute-moi… bien")
        XCTAssertEqual(prononciation("Orsault"), "orso")
        XCTAssertEqual(prononciation("Orceau"), "orso")
        XCTAssertNotEqual(prononciation("Orsay"), "orso")
        XCTAssertTrue(phraseInachevee("J'aimerais que tu ouvres le site de"))
        XCTAssertFalse(phraseInachevee("Ouvre le site de la météo."))
        XCTAssertTrue(estArret("Stop stop"))
        XCTAssertFalse(lisible("У"))
    }
}

final class AttentionSansNomTests: XCTestCase {
    func testTaVoixSansNom() {
        let a = Attention(nom: "Orso")
        XCTAssertTrue(a.analyser("Tu peux me montrer mes mails ?", voixSure: true).pourMoi)
        XCTAssertTrue(a.enSession)
        let b = Attention(nom: "Orso")
        XCTAssertTrue(b.analyser("C'est quoi la météo demain", voixSure: true).pourMoi)
        XCTAssertTrue(Attention(nom: "Orso").analyser("Regarde mon profil et dis-moi ce qui ne va pas", voixSure: true).pourMoi)
    }
    func testAutreVoixOuPhraseQuiNeLuiParlePas() {
        XCTAssertFalse(Attention(nom: "Orso").analyser("Tu peux me montrer mes mails ?", voixSure: false).pourMoi)
        XCTAssertFalse(Attention(nom: "Orso").analyser("Hier j'ai mangé des pâtes", voixSure: true).pourMoi)
        XCTAssertFalse(Attention(nom: "Orso").analyser("Il est parti tôt ce matin", voixSure: true).pourMoi)
    }
    func testConversationQuinzeMinutes() {
        var t: TimeInterval = 0
        let a = Attention(nom: "Orso"); a.horloge = { t }
        XCTAssertTrue(a.analyser("Orso, ouvre Safari").pourMoi)
        t = 600
        XCTAssertTrue(a.analyser("Et mets le son plus fort").pourMoi)   // 10 min après : toujours ouverte
    }
}

final class BruitDeFondTests: XCTestCase {
    func testInterjectionsIgnoreesEnConversation() {
        let a = Attention(nom: "Orso")
        XCTAssertTrue(a.analyser("Orso, analyse mon profil").pourMoi)
        XCTAssertFalse(a.analyser("Thank you.").pourMoi)
        XCTAssertFalse(a.analyser("Wow").pourMoi)
        XCTAssertTrue(a.analyser("Oui").pourMoi)
        XCTAssertTrue(a.analyser("Non mais je veux un rapport").pourMoi)
    }
    func testDebutAPrononcer() {
        let long = "# Rapport\nTon profil est bien. Les photos sont bonnes. " + String(repeating: "Détail très long. ", count: 40)
        let d = Pilote.debutAPrononcer(long)
        XCTAssertTrue(d.hasPrefix("Rapport"))
        XCTAssertTrue(d.hasSuffix("bulle."))
        XCTAssertLessThan(d.count, 400)
        XCTAssertEqual(Pilote.debutAPrononcer("Safari ouvert."), "Safari ouvert.")
        XCTAssertTrue(Pilote.PLAINTE.trouve("oh c'est tres moche tes pop-up la"))
        XCTAssertTrue(Pilote.PLAINTE.trouve("bah deja tu parles pas alors que t'es cense parler"))
        XCTAssertFalse(Pilote.PLAINTE.trouve("ouvre safari"))
    }
}

final class VeilleTests: XCTestCase {
    func testCommandesDeVeille() {
        for p in ["coupe-toi", "coupe toi n'ecoute plus", "n'ecoute plus", "arrete d'ecouter", "mets-toi en veille", "coupe ton micro"] {
            XCTAssertTrue(Pilote.VEILLE.trouve(p), p)
        }
        XCTAssertFalse(Pilote.VEILLE.entier("coupe le son de la video"))
    }
}

final class FragmentTests: XCTestCase {
    func testFragments() {
        XCTAssertTrue(estFragment("But"))
        XCTAssertTrue(estFragment("osm"))
        XCTAssertTrue(estFragment("Et le"))
        XCTAssertFalse(estFragment("Oui"))
        XCTAssertFalse(estFragment("Je valide"))
        XCTAssertFalse(estFragment("Pourquoi ?"))
        XCTAssertFalse(estFragment("Ouvre Safari maintenant"))
    }
}

final class OuiLargeTests: XCTestCase {
    func testOuiDansLaPhrase() {
        for p in ["bah oui, fais-le, pourquoi tu me demandes", "je t'ai dit oui, fais-le, tu me saoules", "oui, feu vert", "huit feux vert", "mais fais-le"] {
            XCTAssertTrue(OUI_LARGE.trouve(simple(p)), p)
        }
        XCTAssertFalse(OUI_LARGE.trouve(simple("ne touche a rien")))
    }
}
