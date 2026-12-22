import Foundation

// Texte → phonèmes IPA pour la voix Piper, avec espeak-ng lancé comme programme séparé (livré dans
// Contents/Resources/espeak, GPL v3 : simple agrégation, aucune liaison). sherpa-onnx 2.0 n'a plus
// de frontend espeak : on lui donne directement les phonèmes (SherpaOnnxGenerationConfig.phoneme_codepoints).
// Même convention que Piper (piper_tts/phonemize_espeak.py) : une proposition à la fois, marques de
// langue « (en) » retirées, ponctuation finale gardée (« , » suivie d'une espace si la phrase continue),
// décomposition NFD (les accents deviennent des phonèmes à part), une liste par phrase.

/// Ce qu'Orso dit, nettoyé pour être lu : ni mise en forme, ni adresse web épelée, ni émoji.
public func texteAPrononcer(_ texte: String) -> String {
    var t = texte
    t = Motif(#"```[\s\S]*?```"#).remplacer(t, par: " ")                 // blocs de code : rien à lire
    t = Motif(#"!?\[([^\]]*)\]\([^)]*\)"#).remplacer(t, par: "$1")         // [texte](lien) → texte
    // adresse web → son nom de domaine (« netflix.com »), lu « netflix point com »
    t = Motif(#"(?:https?://|www\.)(?:www\.)?([A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+)[^\s)]*"#).remplacer(t, par: "$1")
    t = Motif(#"\b([A-Za-z0-9-]+)\.(com|fr|net|org|io|app|dev)\b"#).remplacer(t, par: "$1 point $2")
    t = Motif(#"https?://\S*"#).remplacer(t, par: " ")
    t = Motif(#"(?m)^\s*(?:[-*+•]|\d+[.)])\s+"#).remplacer(t, par: "")      // puces de liste
    t = Motif(#"[*_`#>|~\[\]{}<>\\^]"#).remplacer(t, par: " ")
    t = Motif("\\s*/\\s*").remplacer(t, par: " ou ")                          // « oui/non »
    var s = String.UnicodeScalarView()
    for u in t.unicodeScalars {
        let p = u.properties
        if p.isEmojiPresentation || (p.isEmoji && u.value > 0x2100) || u.value == 0xFE0F || u.value == 0x200D
            || (0x1F000...0x1FAFF).contains(u.value) { continue }
        s.append(u)
    }
    t = String(s)
    t = t.replacingOccurrences(of: "…", with: ".").replacingOccurrences(of: "–", with: ",").replacingOccurrences(of: "—", with: ",")
    return t.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
}

/// Une proposition et la ponctuation qui la termine.
public struct Proposition: Equatable, Sendable {
    public var texte: String
    public var terminateur: String          // « . », « ? », « ! », « , », « : », « ; » ou vide
    public var finDePhrase: Bool
}

public enum ErreurPhonemes: Error, CustomStringConvertible {
    case espeak(String)
    public var description: String {
        if case .espeak(let m) = self { return "espeak-ng : \(m)" }
        return "espeak-ng"
    }
}

public final class PhonemiseurEspeak: @unchecked Sendable {
    public let executable: URL
    /// Dossier qui contient `espeak-ng-data` (option `--path`).
    public let racineDonnees: URL
    public let langue: String
    /// Symboles connus du modèle (tokens.txt) : les autres sont laissés de côté.
    public let symboles: Set<UInt32>

    /// nil si le programme ou ses données manquent.
    public init?(executable: URL, racineDonnees: URL, symboles: Set<UInt32>, langue: String = "fr") {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: executable.path),
              fm.fileExists(atPath: racineDonnees.appendingPathComponent("espeak-ng-data/phontab").path),
              fm.fileExists(atPath: racineDonnees.appendingPathComponent("espeak-ng-data/\(langue)_dict").path) else { return nil }
        self.executable = executable
        self.racineDonnees = racineDonnees
        self.symboles = symboles
        self.langue = langue
    }

    /// Lit tokens.txt (« symbole identifiant » par ligne ; la ligne de l'espace commence par une espace).
    public static func symboles(tokens: URL) -> Set<UInt32> {
        guard let t = try? String(contentsOf: tokens, encoding: .utf8) else { return [] }
        var r: Set<UInt32> = []
        for ligne in t.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let i = ligne.lastIndex(of: " ") else { continue }
            let sym = ligne[..<i]
            if sym.unicodeScalars.count == 1, let u = sym.unicodeScalars.first { r.insert(u.value) }
        }
        return r
    }

    /// Découpe en propositions comme espeak-ng (ponctuation suivie d'une espace ou de la fin du texte).
    public static func propositions(_ texte: String) -> [Proposition] {
        var r: [Proposition] = []
        var courant = ""
        let c = Array(texte)
        var i = 0
        func pousser(_ term: String, fin: Bool) {
            let t = courant.trimmingCharacters(in: .whitespaces)
            courant = ""
            if t.contains(where: { $0.isLetter || $0.isNumber }) {
                r.append(Proposition(texte: t, terminateur: term, finDePhrase: fin))
            } else if fin, let d = r.last, !d.finDePhrase {       // « … , ! » : la phrase finit quand même
                r[r.count - 1] = Proposition(texte: d.texte, terminateur: term, finDePhrase: true)
            }
        }
        func libre(_ k: Int) -> Bool { k >= c.count || c[k].isWhitespace || "\"»)".contains(c[k]) }
        while i < c.count {
            let ch = c[i]
            if ".?!,:;".contains(ch) {
                // une suite de signes (« ?! », « ... ») compte pour un ; « 3.5 », « 14:30 » ne coupent pas
                var j = i
                while j + 1 < c.count, ".?!,:;".contains(c[j + 1]) { j += 1 }
                if libre(j + 1) {
                    let signes = c[i...j]
                    let fin = signes.first { ".?!".contains($0) }
                    pousser(String(fin ?? ch), fin: fin != nil)
                    i = j + 1
                    continue
                }
            }
            courant.append(ch)
            i += 1
        }
        pousser("", fin: true)
        return r
    }

    /// Phonèmes IPA d'une proposition (sans ponctuation), par espeak-ng.
    public func ipa(_ texte: String) throws -> String {
        let p = Process()
        p.executableURL = executable
        p.arguments = ["--path=" + racineDonnees.path, "-q", "-b", "1", "--ipa", "-v", langue, "--stdin"]
        let entree = Pipe(), sortie = Pipe()
        p.standardInput = entree
        p.standardOutput = sortie
        p.standardError = FileHandle.nullDevice            // rien du texte dans aucun journal
        do { try p.run() } catch { throw ErreurPhonemes.espeak("ne démarre pas") }
        // fin de ligne obligatoire : sans elle, espeak-ng 1.52 (--stdin) perd la dernière lettre
        let ligne = texte.replacingOccurrences(of: "\n", with: " ") + "\n"
        entree.fileHandleForWriting.write(Data(ligne.utf8))
        try? entree.fileHandleForWriting.close()
        let d = sortie.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw ErreurPhonemes.espeak("code \(p.terminationStatus)") }
        let brut = String(decoding: d, as: UTF8.self)
        let sansLangue = Motif(#"\([^)]+\)"#).remplacer(brut, par: "")
        return sansLangue.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// Phonèmes du texte, une liste de codes Unicode par phrase (prête pour sherpa-onnx).
    public func phrases(_ texte: String) throws -> [[Int32]] {
        var r: [[Int32]] = []
        var phrase = ""
        for p in PhonemiseurEspeak.propositions(texte) {
            let ph = try ipa(p.texte)
            if !ph.isEmpty {
                phrase += ph + p.terminateur
                if !p.finDePhrase { phrase += " " }
            }
            if p.finDePhrase, !phrase.isEmpty {
                r.append(codes(phrase))
                phrase = ""
            }
        }
        if !phrase.isEmpty { r.append(codes(phrase)) }
        return r.filter { !$0.isEmpty }
    }

    func codes(_ phrase: String) -> [Int32] {
        let nfd = phrase.trimmingCharacters(in: .whitespaces).decomposedStringWithCanonicalMapping
        return nfd.unicodeScalars.filter { symboles.isEmpty || symboles.contains($0.value) }.map { Int32($0.value) }
    }
}
