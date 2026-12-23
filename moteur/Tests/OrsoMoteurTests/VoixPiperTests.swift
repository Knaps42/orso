import XCTest
import Foundation
@testable import OrsoMoteur

/// Voix Piper fr_FR UPMC (locuteur 0) : texte → espeak-ng → phonèmes → sherpa-onnx VITS.
/// Les essais sur vrais modèles sont ignorés si le modèle, espeak-ng ou Parakeet manquent
/// (ORSO_PIPER, ORSO_ESPEAK — construit par scripts/espeak.sh —, ORSO_MODELES, ORSO_VOIX_REF).
final class VoixPiperTests: XCTestCase {
    let env = ProcessInfo.processInfo.environment
    var piper: URL { URL(fileURLWithPath: env["ORSO_PIPER"] ?? "/home/claude/voix/vits-piper-fr_FR-upmc-medium") }
    var espeak: URL { URL(fileURLWithPath: env["ORSO_ESPEAK"] ?? "/home/claude/voix/espeak-ng") }
    var modeles: URL { URL(fileURLWithPath: env["ORSO_MODELES"] ?? "/home/claude/modeles") }
    var references: URL { URL(fileURLWithPath: env["ORSO_VOIX_REF"] ?? "/home/claude/voix/ecoute") }

    // MARK: sans modèle

    func testTexteAPrononcer() {
        XCTAssertEqual(texteAPrononcer("**Fait** ✅ ! Voir [la page](https://exemple.fr/x?y=1) 😀"), "Fait ! Voir la page")
        XCTAssertEqual(texteAPrononcer("Ouvre https://www.netflix.com/browse maintenant"), "Ouvre netflix point com maintenant")
        XCTAssertEqual(texteAPrononcer("- un\n- deux\n1. trois"), "un deux trois")
        XCTAssertEqual(texteAPrononcer("Code : ```let x = 1``` fini… oui/non"), "Code : fini. oui ou non")
        XCTAssertEqual(texteAPrononcer("Il est 14:30, il fait 3.5 °C"), "Il est 14:30, il fait 3.5 °C")
    }

    func testPropositions() {
        let p = PhonemiseurEspeak.propositions("Bonjour, je suis Orso. Comment puis-je t'aider ?! Il est 14:30 ; 3.5 degrés")
        XCTAssertEqual(p.map(\.texte), ["Bonjour", "je suis Orso", "Comment puis-je t'aider", "Il est 14:30", "3.5 degrés"])
        XCTAssertEqual(p.map(\.terminateur), [",", ".", "?", ";", ""])
        XCTAssertEqual(p.map(\.finDePhrase), [false, true, true, false, true])
        XCTAssertEqual(PhonemiseurEspeak.propositions("Oui , !").map(\.terminateur), ["!"])
        XCTAssertTrue(PhonemiseurEspeak.propositions(" ... ").isEmpty)
    }

    func testSymbolesDuModele() throws {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("tokens-\(UUID().uuidString).txt")
        try Data("_ 0\n^ 1\n  3\nɔ 66\ñ 141\n".utf8).write(to: f)
        defer { try? FileManager.default.removeItem(at: f) }
        XCTAssertEqual(PhonemiseurEspeak.symboles(tokens: f), [0x5F, 0x5E, 0x20, 0x254, 0x303])
    }

    func testReechantillonnage() {
        let x = (0..<22050).map { Float(sin(2 * Double.pi * 440 * Double($0) / 22050)) }
        let y = reechantillonner(x, de: 22050, vers: 16000)
        XCTAssertEqual(y.count, 16000)
        // même fréquence après : passages par zéro ≈ 880 par seconde
        let zeros = zip(y, y.dropFirst()).filter { ($0 < 0) != ($1 < 0) }.count
        XCTAssertEqual(Double(zeros), 880, accuracy: 6)
    }

    // MARK: vrais modèles

    func phonemiseur() throws -> PhonemiseurEspeak {
        let s = PhonemiseurEspeak.symboles(tokens: piper.appendingPathComponent("tokens.txt"))
        try XCTSkipIf(s.isEmpty, "modèle Piper absent")
        guard let p = PhonemiseurEspeak(executable: espeak.appendingPathComponent("espeak-ng"), racineDonnees: espeak, symboles: s) else {
            throw XCTSkip("espeak-ng absent (scripts/espeak.sh)")
        }
        return p
    }

    func texte(_ c: [Int32]) -> String { String(String.UnicodeScalarView(c.compactMap { Unicode.Scalar(UInt32($0)) })) }

    /// Mêmes phonèmes que Piper (piper_tts 1.9.2, phonemize_espeak) sur ces phrases.
    func testPhonemesCommePiper() throws {
        let p = try phonemiseur()
        let attendu: [(String, [String])] = [
            ("Bonjour, je suis Orso. Comment puis-je t'aider aujourd'hui ?", ["bɔ̃ʒˈuʁ, ʒə- syˌiz ɔʁsˈo.", "kɔmˌɑ̃ pyˈiʒ tɛdˈe oʒuʁdyˈi?"]),
            ("Il fait beau à Paris ; on peut sortir ce soir.", ["il fˈɛ bˈo a paʁˈi; ɔ̃ pˈø sɔʁtˈiʁ sə- swˈaʁ."]),
            ("J'ai ouvert la page : tout est prêt !", ["ʒe uvˈɛʁ la- pˈaʒ: tut ɛ pʁˈɛ!"]),
        ]
        for (t, a) in attendu {
            let r = try p.phrases(t).map(texte)
            XCTAssertEqual(r.map { $0.precomposedStringWithCanonicalMapping }, a.map { $0.precomposedStringWithCanonicalMapping }, t)
            // NFD : la nasale ɔ̃ devient deux symboles, comme chez Piper
            if t.hasPrefix("Bonjour") { XCTAssertTrue(try p.phrases(t)[0].prefix(3) == [0x62, 0x254, 0x303]) }
        }
        // un mot anglais : marques de langue retirées, phonèmes anglais gardés
        XCTAssertFalse(try p.phrases("Lance Spotify.").map(texte).joined().contains("("))
    }

    final class SortieMemoire: SortieSon, @unchecked Sendable {
        let v = NSLock()
        var morceaux: [(Date, Int)] = []
        var tout: [Float] = []
        var arrets = 0
        func jouer(_ e: [Float], frequence: Int) { v.withLock { morceaux.append((Date(), e.count)); tout += e } }
        func arreter() { v.withLock { arrets += 1 } }
        var joue: Bool { false }
    }

    func voix(_ sortie: SortieSon) throws -> VoixPiper {
        _ = try phonemiseur()
        guard let v = VoixPiper.charger(modele: piper, espeak: espeak, sortie: sortie) else { throw XCTSkip("voix Piper non chargée") }
        return v
    }

    func attendre(_ f: () -> Bool, delai: Double = 60) {
        let fin = Date().addingTimeInterval(delai)
        while !f() && Date() < fin { Thread.sleep(forTimeInterval: 0.02) }
    }

    func lireWav16k(_ f: URL) throws -> [Float] {
        let d = try Data(contentsOf: f)
        guard let r = d.range(of: Data("data".utf8)) else { return [] }
        return d[(r.upperBound + 4)...].withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }.map { Float($0) / 32768 }
    }

    func ecrireWav(_ x: [Float], frequence: Int, _ f: URL) {
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + x.count * 2)); d.append(contentsOf: Array("WAVEfmt ".utf8))
        u32(16); u16(1); u16(1); u32(UInt32(frequence)); u32(UInt32(frequence * 2)); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(UInt32(x.count * 2))
        for s in x { u16(UInt16(bitPattern: Int16(max(-1, min(1, s)) * 32767))) }
        try? d.write(to: f)
    }

    /// Trois phrases par le code Swift, réécoutées par Parakeet (le moteur) et comparées au timbre de
    /// l'extrait choisi par l'utilisateur (piper-upmc) avec l'empreinte CAM++.
    func testTroisPhrasesIntelligiblesEtBonTimbre() throws {
        let sortie = SortieMemoire()
        let v = try voix(sortie)
        let parakeet = modeles.appendingPathComponent(ModelesVoix.PARAKEET)
        guard let asr = try? Transcripteur(dossier: parakeet.path) else { throw XCTSkip("Parakeet absent") }
        let phrases = ["Bonjour, je suis Orso. Comment puis-je t'aider aujourd'hui ?",
                       "J'ai ouvert Safari et la météo de Paris est affichée.",
                       "Tu as trois nouveaux messages, dont un de ta banque."]
        var sons: [[Float]] = []
        var scores: [Double] = []
        for (i, p) in phrases.enumerated() {
            var son: [Float] = []
            for ph in try v.phonemiseur.phrases(texteAPrononcer(p)) { son += v.synthese.synthetiser(ph) }
            XCTAssertGreaterThan(son.count, v.synthese.frequence)          // plus d'une seconde
            ecrireWav(son, frequence: v.synthese.frequence, FileManager.default.temporaryDirectory.appendingPathComponent("orso-piper-\(i).wav"))
            let x16 = reechantillonner(son, de: v.synthese.frequence, vers: 16000)
            sons.append(x16)
            let entendu = asr.transcrire(x16)
            let a = simple(p).split(whereSeparator: { !$0.isLetter }).map(String.init)
            let b = Set(simple(entendu).split(whereSeparator: { !$0.isLetter }).map(String.init))
            let justes = Double(a.filter { b.contains($0) }.count) / Double(a.count)
            print("voix piper \(i) : « \(entendu) » (\(Int(justes * 100)) % des mots)")
            // VITS tire un bruit au hasard à chaque synthèse : une phrase isolée peut tomber à ~50 %. On juge l'ensemble.
            XCTAssertGreaterThanOrEqual(justes, 0.5, "inintelligible : \(entendu)")
            scores.append(justes)
        }
        XCTAssertGreaterThanOrEqual(scores.reduce(0, +) / Double(scores.count), 0.75, "voix peu intelligible dans l'ensemble")
        guard let campp = try? EmpreinteVocale(modele: modeles.appendingPathComponent(ModelesVoix.CAMPP).path) else { throw XCTSkip("CAM++ absent") }
        let refs = ["piper-upmc-16k.wav", "piper-tom-16k.wav", "piper-siwis-16k.wav"].map { references.appendingPathComponent($0) }
        try XCTSkipUnless(refs.allSatisfy { FileManager.default.fileExists(atPath: $0.path) }, "extraits de référence absents")
        let e = refs.map { campp.calculer((try? lireWav16k($0)) ?? []) }
        let notre = campp.calculer(sons.flatMap { $0 })
        let s = e.map { ressemblance(notre, $0) }
        print("timbre : UPMC \(s[0]), Tom \(s[1]), Siwis \(s[2])")
        XCTAssertGreaterThan(s[0], 0.6)
        XCTAssertGreaterThan(s[0], s[1] + 0.1)
        XCTAssertGreaterThan(s[0], s[2] + 0.1)
    }

    /// La première phrase part avant que les suivantes soient calculées ; « tais-toi » coupe tout.
    func testEnFluxEtInterruptible() throws {
        let sortie = SortieMemoire()
        let v = try voix(sortie)
        let debut = Date()
        v.direPhrases(["Première phrase, assez courte.", "Deuxième phrase, un peu plus longue que la première.",
                       "Troisième phrase pour finir la réponse d'Orso."])
        XCTAssertTrue(v.parle)
        attendre { sortie.v.withLock { sortie.morceaux.count >= 3 } }
        let m = sortie.v.withLock { sortie.morceaux }
        XCTAssertEqual(m.count, 3)
        // la première est prête bien avant la dernière
        XCTAssertLessThan(m[0].0.timeIntervalSince(debut), m[2].0.timeIntervalSince(debut))
        XCTAssertNotNil(v.dernierDelaiPremierSon)
        print("premier son après \(v.dernierDelaiPremierSon ?? -1) s")
        attendre { !v.parle }

        // interruption : une longue réponse, coupée tout de suite
        let avant = sortie.v.withLock { sortie.morceaux.count }
        v.direPhrases((1...8).map { "Phrase numéro \($0) d'une très longue réponse qu'on n'écoutera pas jusqu'au bout." })
        attendre { sortie.v.withLock { sortie.morceaux.count > avant } }
        let arretsAvant = sortie.v.withLock { sortie.arrets }
        v.taire()
        XCTAssertGreaterThan(sortie.v.withLock { sortie.arrets }, arretsAvant)     // le son est coupé aussitôt
        let apresTaire = sortie.v.withLock { sortie.morceaux.count }
        attendre { !v.parle }
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertLessThanOrEqual(sortie.v.withLock { sortie.morceaux.count }, apresTaire + 1)   // au plus la phrase déjà en calcul… jetée
        XCTAssertLessThan(sortie.v.withLock { sortie.morceaux.count } - avant, 8)
    }

    func testEchoReconnu() throws {
        let v = try voix(SortieMemoire())
        v.direPhrases(["J'ai ouvert Safari et la météo de Paris est affichée."])
        XCTAssertTrue(v.estEcho("ouvert safari et la météo de paris"))
        XCTAssertFalse(v.estEcho("stop arrête tout"))
        XCTAssertFalse(v.estEcho("Orso ouvre Mail"))
        v.taire()
    }

    func testTexteIllisibleNonDit() throws {
        let sortie = SortieMemoire()
        let v = try voix(sortie)
        v.direPhrases(["😀😀", "https://"])
        XCTAssertFalse(v.parle)
        XCTAssertEqual(sortie.v.withLock { sortie.morceaux.count }, 0)
    }

    /// Téléchargement du premier lancement (ici depuis l'archive officielle déjà présente) : empreinte, décompression.
    func testInstallationDuModele() async throws {
        let archive = modeles.appendingPathComponent(ModelesVoix.PIPER + ".tar.bz2")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: archive.path), "archive officielle absente")
        struct Copie: Telechargeur {
            let source: URL
            func telecharger(_ url: URL, vers f: URL) async throws {
                XCTAssertEqual(url.absoluteString, ModelesVoix.BASE + "tts-models/vits-piper-fr_FR-upmc-medium.tar.bz2")
                try FileManager.default.copyItem(at: source, to: f)
            }
        }
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("piper-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: d) }
        XCTAssertNil(ModelesVoix.piper(livres: d.appendingPathComponent("rien"), telecharges: d))
        let m = try await ModelesVoix.installerPiper(dans: d, telechargeur: Copie(source: archive))
        XCTAssertEqual(ModelesVoix.piper(livres: d.appendingPathComponent("rien"), telecharges: d), m)
        XCTAssertFalse(FileManager.default.fileExists(atPath: m.appendingPathComponent("espeak-ng-data").path))
        XCTAssertNotNil(VoixPiper.charger(modele: m, espeak: espeak, sortie: SortieMemoire()))
    }

    // MARK: jamais muet

    /// Voix de secours factice : note ce qu'on lui fait dire.
    final class SecoursMemoire: Parole, @unchecked Sendable {
        let v = NSLock()
        var dites: [String] = []
        func direPhrases(_ phrases: [String]) { v.withLock { dites += phrases } }
        func taire() {}
        var parle: Bool { false }
    }

    /// Dossier espeak dont le programme échoue toujours (données réelles, programme cassé).
    func espeakCasse() throws -> URL {
        let d = dossierTemporaire("espeak-casse")
        try FileManager.default.createSymbolicLink(at: d.appendingPathComponent("espeak-ng-data"),
                                                   withDestinationURL: espeak.appendingPathComponent("espeak-ng-data"))
        let prog = d.appendingPathComponent("espeak-ng")
        try "#!/bin/sh\nexit 3\n".write(to: prog, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: prog.path)
        return d
    }

    func testChargementRefuseSiBonjourImpossible() throws {
        _ = try voix(SortieMemoire())
        let d = try espeakCasse()
        defer { try? FileManager.default.removeItem(at: d) }
        XCTAssertNil(VoixPiper.charger(modele: piper, espeak: d, sortie: SortieMemoire()))
    }

    func testPhraseDiteParLeMacSiPhonemesImpossibles() throws {
        let bonne = try voix(SortieMemoire())
        let d = try espeakCasse()
        defer { try? FileManager.default.removeItem(at: d) }
        let ph = try XCTUnwrap(PhonemiseurEspeak(executable: d.appendingPathComponent("espeak-ng"), racineDonnees: d,
                                                 symboles: bonne.phonemiseur.symboles))
        let sortie = SortieMemoire()
        let v = VoixPiper(phonemiseur: ph, synthese: bonne.synthese, sortie: sortie)
        let secours = SecoursMemoire()
        v.secours = secours
        v.direPhrases(["Bonjour Anthony.", "Il fait beau."])
        attendre { !v.parle }
        XCTAssertEqual(secours.v.withLock { secours.dites }, ["Bonjour Anthony.", "Il fait beau."])
        XCTAssertEqual(sortie.v.withLock { sortie.morceaux.count }, 0)
    }

    func testModeleAbimeSignale() throws {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: piper.appendingPathComponent("tokens.txt").path), "modèle Piper absent")
        let d = dossierTemporaire("piper-abime")
        defer { try? FileManager.default.removeItem(at: d) }
        try FileManager.default.copyItem(at: piper.appendingPathComponent("tokens.txt"), to: d.appendingPathComponent("tokens.txt"))
        try Data(repeating: 7, count: 1000).write(to: d.appendingPathComponent("fr_FR-upmc-medium.onnx"))
        try FileManager.default.copyItem(at: piper.appendingPathComponent("fr_FR-upmc-medium.onnx.json"),
                                         to: d.appendingPathComponent("fr_FR-upmc-medium.onnx.json"))
        let signale = UneSeuleFois()
        XCTAssertNil(VoixPiper.charger(modele: d, espeak: espeak, sortie: SortieMemoire(), modeleAbime: { _ = signale.premiere() }))
        XCTAssertFalse(signale.premiere(), "le modèle illisible doit être signalé")
    }

    /// Un dossier de modèle tronqué n'est jamais « installé » ; l'installation le remplace.
    func testModeleIncompletRetelecharge() async throws {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: piper.appendingPathComponent("tokens.txt").path), "modèle Piper absent")
        let d = dossierTemporaire("piper-incomplet")
        defer { try? FileManager.default.removeItem(at: d) }
        let m = d.appendingPathComponent(ModelesVoix.PIPER)
        try FileManager.default.createDirectory(at: m, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: piper.appendingPathComponent("tokens.txt"), to: m.appendingPathComponent("tokens.txt"))
        try Data(repeating: 0, count: 4096).write(to: m.appendingPathComponent("fr_FR-upmc-medium.onnx"))
        XCTAssertNil(ModelesVoix.piper(livres: d.appendingPathComponent("rien"), telecharges: d))
        let archive = modeles.appendingPathComponent(ModelesVoix.PIPER + ".tar.bz2")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: archive.path), "archive officielle absente")
        let t = FauxTelechargeur(contenus: [ModelesVoix.PIPER + ".tar.bz2": try Data(contentsOf: archive)])
        _ = try await ModelesVoix.installerPiper(dans: d, telechargeur: t)
        XCTAssertEqual(ModelesVoix.piper(livres: d.appendingPathComponent("rien"), telecharges: d)?.path, m.path)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: d.path).allSatisfy { !$0.hasPrefix(".decompression") && !$0.hasSuffix(".part") })
    }
}
