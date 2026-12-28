import Foundation

/// Outils de texte communs : normalisation, expressions des ordres, nom d'appel.
/// Port fidèle de `app/oreille.py` et `app/cerveau.py` (Python), testé dans OrsoMoteurTests.

/// Minuscules, sans accents, apostrophes droites, espaces réduits, sans ponctuation aux bords.
public func simple(_ t: String) -> String {
    let bas = t.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
    let sansAccents = String(String.UnicodeScalarView(
        bas.decomposedStringWithCanonicalMapping.unicodeScalars.filter { $0.properties.generalCategory != .nonspacingMark }))
    let mots = sansAccents.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    return mots.trimmingCharacters(in: CharacterSet(charactersIn: " .!?"))
}

/// Une expression régulière compilée une fois ; `nil` impossible : les motifs sont des constantes testées.
public struct Motif: @unchecked Sendable {
    let re: NSRegularExpression
    public init(_ motif: String) { re = try! NSRegularExpression(pattern: motif) }

    /// Correspond au début du texte (équivalent de `re.match` en Python).
    public func debut(_ t: String) -> Bool {
        let r = NSRange(t.startIndex..., in: t)
        return re.firstMatch(in: t, options: [.anchored], range: r) != nil
    }
    /// Correspond quelque part (`re.search`).
    public func trouve(_ t: String) -> Bool {
        re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil
    }
    /// Correspond au texte entier (`re.fullmatch`).
    public func entier(_ t: String) -> Bool {
        guard let m = re.firstMatch(in: t, options: [.anchored], range: NSRange(t.startIndex..., in: t)) else { return false }
        return m.range.length == (t as NSString).length
    }
    public func remplacer(_ t: String, par: String) -> String {
        re.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: par)
    }
    /// Groupes capturés de la première correspondance (vide si aucune).
    public func groupes(_ t: String) -> [String?] {
        guard let m = re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) else { return [] }
        return (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: t).map { String(t[$0]) } }
    }
}

/// « stop » seul est si court qu'il est souvent mal transcrit : arrêter pour rien est sans danger.
public let ARRETS: Set<String> = ["stop", "top", "sto", "сто", "стоп", "stoppe", "stopp", "stock", "stops", "c'est tout", "arrete",
                                  "arretes", "arrete tout", "arrete toi", "arrete-toi", "stop stop", "claude stop"]

/// Sans redire le nom, seuls passent des ordres d'ordinateur sans ambiguïté (hors conversation ouverte).
public let ORDRE = Motif(#"^(?:et |puis |ensuite |maintenant )*(?:ouvre (?!la porte|la bouche|les yeux|le frigo)|lance l'appli|va sur |clique|"#
    + #"montre (?:les |moi les )?(?:boutons|numeros|l'ecran)|ferme (?:la|cette) fenetre|nouvel onglet|descends$|monte$|"#
    + #"volume \d|retiens que|oublie que|copie$|colle$|annule$|entree$|efface$|echap$|stop|ensuite |ecris |"#
    + #"ou en es-tu|autorise$|refuse$|je refuse$|je confirme$|j'autorise$)"#)

/// Écoute continue : une demande claire faite à l'ordinateur passe sans son nom (et ouvre la conversation).
public let ORDI = Motif(#"^(?:(?:oui|ouais|ok|bon|alors|euh|et|vas-y|allez)[ ,]+)*"#
    + #"(?:(?:est-ce que )?(?:tu peux|tu pourrais|peux-tu|pourrais-tu|tu veux|tu voudrais) |"#
    + #"(?:je veux que tu |je voudrais que tu |j'aimerais que tu |j'aimerais bien que tu |il faudrait que tu |"#
    + #"j'ai besoin que tu |je souhaite que tu |aide-moi a |aide moi a ))?"#
    + #"(?:ouvre|ouvres|ouvrir|ferme|fermes|fermer|quitte|quitter|lance|lances|lancer|relance|relances|"#
    + #"mets|met|mettes|mettre|remets|remet|coupe|coupes|couper|monte|montes|monter|baisse|baisses|baisser|"#
    + #"augmente|augmentes|augmenter|diminue|diminues|diminuer|reprends|reprendre|pause|cherche|cherches|chercher|"#
    + #"recherche|recherches|rechercher|va sur|aller sur|retourne|reviens|clique|cliques|cliquer|appuie|appuies|appuyer|"#
    + #"tape|tapes|taper|ecris|ecrives|ecrire|envoie|envoies|envoyer|reponds|repondes|repondre|lis-moi|affiche|affiches|"#
    + #"afficher|montre-moi|montres|agrandis|agrandisses|agrandir|reduis|reduises|reduire|zoome|zoomes|zoomer|"#
    + #"passe a|passe au|suivant|precedent|copie|copies|copier|colle|colles|coller|annule|annules|annuler|"#
    + #"supprime|supprimes|supprimer|efface|effaces|effacer|enregistre|enregistres|enregistrer|sauvegarde|sauvegardes|"#
    + #"sauvegarder|imprime|imprimes|imprimer|telecharge|telecharges|telecharger|joue|joues|jouer|arrete la|arrete le|"#
    + #"stoppe|range|ranges|ranger|trouve|trouves|trouver|ajoute|ajoutes|ajouter|cree|crees|creer|programme|programmes|"#
    + #"programmer|rappelle-moi|fais|faire|fais-moi|connecte|connecte-toi|se connecter)\b"#)

/// « Orso il est parti », « Orso est là » : on parle DE lui, pas À lui.
public let TIERS = Motif(#"^(il|elle|ils|on|est|etait|sera|a|avait|aura|m'a|t'a|lui|et (?:moi|toi|lui|elle|sa|son)|"#
    + #"tu (?!peux|pourrais|sais|dois|vas (?:sur|dans|ouvrir|chercher))|qui|vient|va (?:bien|mieux|venir|arriver)|part|parle|dit|m'a |s'|ne |n'|c'est|son|sa|ses|aussi)\b"#)

public let AMORCES: Set<String> = ["dis", "dit", "dire", "dites", "di", "d", "dine", "ok", "okay", "he", "eh", "hey", "bon", "salut",
                                   "bonjour", "alors", "euh", "allez", "vas-y"]
public let FINS_DE_SESSION: Set<String> = ["ne m'ecoute plus", "arrete de m'ecouter", "fin de conversation", "tu peux dormir", "dors"]

/// Squelette sonore d'un mot français : « Orsault », « or saut », « Orceau », « Orseau » → « orso ».
public func prononciation(_ mot: String) -> String {
    // « Or ça » (transcription vue) : le ç se prononce s
    var m = Motif("[^a-z]").remplacer(simple(mot.lowercased().replacingOccurrences(of: "ç", with: "s")), par: "")
    m = Motif("^h").remplacer(m, par: "")
    m = Motif(#"(.)\1+"#).remplacer(m, par: "$1")
    m = Motif("c(?=[eiy])").remplacer(m, par: "s")
    m = m.replacingOccurrences(of: "ss", with: "s").replacingOccurrences(of: "eau", with: "o")
        .replacingOccurrences(of: "au", with: "o").replacingOccurrences(of: "ao", with: "o")
    m = Motif("o(?:lts?|ts?|ds?|x|s|h)$").remplacer(m, par: "o")
    if Motif("ors[oaeiu]?").entier(m) { return "orso" }
    return m
}

/// Squelette plus large, pour les transcriptions ratées du nom vues sur le Mac (23/12) : « Ours », « Ourso »,
/// « Or saute », « Orsotte » → « orso ». Moins sûr que `prononciation` : une telle variante n'est acceptée
/// que suivie d'une demande (voir Attention).
public func squeletteLarge(_ mot: String) -> String {
    var m = prononciation(mot)
    func nom(_ x: String) -> Bool { Motif("ors[oaeiu]?").entier(x) }
    if nom(m) { return "orso" }
    m = Motif("^ou").remplacer(m, par: "o")
    if nom(m) { return "orso" }
    m = Motif("e$").remplacer(m, par: "")
    m = Motif("(?:t|d|s|x)$").remplacer(m, par: "")
    m = Motif(#"(.)\1+"#).remplacer(m, par: "$1")
    return nom(m) ? "orso" : m
}

/// Mots très courts que la reconnaissance rend pour « Orso » dit vite (« as », « os ») : jamais seuls un nom
/// sûr, acceptés seulement isolés (« oui ? ») ou suivis d'une demande.
public let NOMS_COURTS: Set<String> = ["as", "os", "oz", "hos"]

/// Mots courants dont le son ressemble au nom (« hors de question ») : jamais un nom sûr.
public let MOTS_COURANTS: Set<String> = ["hors", "ors"]

/// Distance d'édition (pour repérer un nom presque reconnu : « Orzo », « Arso »).
func distance(_ a: String, _ b: String) -> Int {
    let x = Array(a), y = Array(b)
    if x.isEmpty { return y.count }
    if y.isEmpty { return x.count }
    var prec = Array(0...y.count)
    for i in 1...x.count {
        var cour = [i] + Array(repeating: 0, count: y.count)
        for j in 1...y.count {
            cour[j] = min(prec[j] + 1, cour[j - 1] + 1, prec[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
        }
        prec = cour
    }
    return prec[y.count]
}

/// « c'est pas moi », « je parlais pas à toi », « c'était la télé » : la phrase précédente n'était pas pour Orso.
/// Elle ne doit jamais servir à apprendre ta voix. Toujours sur la phrase ENTIÈRE (`pasMoi`) : « c'est pas moi
/// qui l'ai cassé » (la télé) ne doit rien effacer.
public let PAS_MOI = Motif(#"^(?:(?:non|nan|mais|euh|eh|oh|ah|orso)[ ,]+)*(?:c'est pas moi|c'etait pas moi|ce n'est pas moi|ce n'etait pas moi|"#
    + #"pas moi|c'est pas (?:a|pour) toi|c'etait pas (?:a|pour) toi|ce n'est pas (?:a|pour) toi|ce n'etait pas (?:a|pour) toi|"#
    + #"pas (?:a|pour) toi|(?:je )?(?:ne )?(?:te )?parlais pas(?: a toi)?|je (?:ne )?te parlais pas|je (?:ne )?parlais pas a toi|"#
    + #"je parlais a quelqu'un d'autre|c'(?:est|etait) la tele(?:vision)?|c'(?:est|etait) la video)(?:[ ,]+orso)?"#)

/// La phrase entière (simplifiée) dit « ce n'était pas pour toi ».
public func pasMoi(_ s: String) -> Bool {
    PAS_MOI_ENTIER.debut(simple(s).trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:!?")))
}
let PAS_MOI_ENTIER = Motif("(?:" + PAS_MOI.re.pattern + ")$")

/// Une vraie phrase en lettres latines : « У » ou un bruit transcrit ne compte jamais comme un ordre.
public func lisible(_ t: String) -> Bool {
    let lettres = t.filter { $0.isLetter }
    guard lettres.count >= 2 else { return false }
    let latines = lettres.filter { c in
        c.isASCII || ("À"..."ÿ").contains(c) || c == "œ" || c == "Œ"
    }
    return Double(latines.count) / Double(lettres.count) > 0.8
}

/// « stop », « stop now », « stop stop »… : un arrêt, même mal transcrit.
public func estArret(_ t: String) -> Bool {
    let s = simple(t)
    let mots = s.split(separator: " ")
    return ARRETS.contains(s) || (mots.count <= 3 && mots.first == "stop")
}

/// La phrase finit en suspens (« … et que tu avances sur ») : elle attend une suite.
public let FIN_EN_SUSPENS = Motif(#"(?:\b(?:de|du|des|que|qu|qui|sur|et|a|au|aux|le|la|les|l|un|une|pour|avec|dans|en|mon|ma|mes|"#
    + #"ton|ta|tes|son|sa|ses|ce|cette|par|chez|vers|puis|ou|mais|comme)|je t'ai demande|j'aimerais|je voudrais|tu peux|peux-tu|il faut)$"#)

/// Réponses courtes qui se suffisent à elles-mêmes (jamais traitées comme un bout de phrase).
let REPONSES_COURTES: Set<String> = ["oui", "non", "ok", "okay", "ouais", "si", "d'accord", "vas-y", "vas y", "go", "stop",
    "merci", "encore", "suivant", "pause", "lecture", "continue", "annule", "valide", "je valide", "c'est bon", "parfait",
    "exactement", "voila", "laisse", "laisse tomber", "tais-toi", "plus fort", "moins fort", "orso", "non merci", "oui merci"]

/// Un bout de 1 ou 2 mots qui n'est pas une réponse courte connue : probablement une phrase coupée par une pause.
public func estFragment(_ texte: String) -> Bool {
    let s = simple(texte).trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:!?"))
    guard !s.isEmpty, !REPONSES_COURTES.contains(s) else { return false }
    if texte.trimmingCharacters(in: .whitespaces).hasSuffix("?") { return false }
    return s.split(separator: " ").count <= 2
}

public func phraseInachevee(_ texte: String) -> Bool {
    let s = simple(texte).trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:"))
    let t = texte.trimmingCharacters(in: .whitespaces)
    if finImpossible(texte) { return true }
    return !s.isEmpty && !(t.hasSuffix("?") || t.hasSuffix("!") || t.hasSuffix(".")) && FIN_EN_SUSPENS.trouve(s)
}

/// (audit 28/12) Fin qu'aucune phrase française ne peut avoir : un pronom sujet ou « que » sans verbe après
/// (« Il faut que tu », « Est-ce que je »). La reconnaissance y met souvent un point : il ne prouve pas que la phrase est finie.
public let FIN_IMPOSSIBLE = Motif(#"(?:^|[ '])(?:que|qu'|tu|je|j'|est-ce que|est ce que|parce que|il faut que|si tu|quand tu)$"#)

public func finImpossible(_ texte: String) -> Bool {
    let t = texte.trimmingCharacters(in: .whitespaces)
    guard !t.hasSuffix("?") else { return false }
    let s = simple(texte).trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:!…"))
    return !s.isEmpty && FIN_IMPOSSIBLE.trouve(s)
}

/// Mots d'une phrase sans la ponctuation collée à la fin de chacun.
func motsNets(_ texte: String) -> [String] {
    simple(texte).split(separator: " ").map { Motif(#"[ ,.:!?]+$"#).remplacer(String($0), par: "") }
}
