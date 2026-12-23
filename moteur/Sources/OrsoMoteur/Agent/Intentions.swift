import Foundation

// Compréhension locale des phrases (sans IA) : port de `simplifier`, `nettoyer`, `phrase_courte`,
// `reponse_immediate`, `comprendre`, `decouper` et `appli_proche` de app/pilote_mac.py.
// Changements voulus :
// - « suivant » / « précédent » ne sont la touche multimédia que si une appli de musique ou de vidéo
//   est au premier plan, ou si la phrase parle de musique (sinon c'est une demande normale) ;
// - une appli inconnue du Mac n'est jamais un ordre direct : la phrase part au cerveau.

/// Minuscules, sans accents, apostrophes droites, sans « .!? » ni blancs aux bords (espaces internes gardés).
public func simplifier(_ t: String) -> String {
    let bas = t.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
    let sans = String(String.UnicodeScalarView(
        bas.decomposedStringWithCanonicalMapping.unicodeScalars.filter { $0.properties.generalCategory != .nonspacingMark }))
    return sans.trimmingCharacters(in: CharacterSet(charactersIn: " .!?\n\t"))
}

/// Un ordre direct, exécuté sans IA.
public enum Ordre: Equatable, Sendable {
    case voir
    case texte(String)
    case touche(String)
    case defiler(String)        // "up" ou "down"
    case media(String)          // play_pause, next, previous
    case volume(String)         // "+", "-", ou "0"…"100"
    case quitter(String)
    case elements
    case clic(String)
    case url(String)
    case appli(String)
}

/// Ce que `comprendre` sait du Mac au moment de la phrase (fourni par le Pilote, lu via `SystemeMac`).
public struct ContexteLocal: Sendable {
    /// Vrai sur le Mac : une appli inconnue n'est alors jamais un ordre direct.
    public var surMac: Bool
    /// Applis installées (noms de fichiers ET noms affichés dans la langue du Mac).
    public var applis: [String]
    /// Appli et titre de la fenêtre au premier plan (« Music », « Safari — YouTube »…).
    public var devant: String
    public init(surMac: Bool = false, applis: [String] = [], devant: String = "") {
        self.surMac = surMac; self.applis = applis; self.devant = devant
    }
    /// Une appli de musique ou de vidéo est au premier plan (ou un site de musique/vidéo dans le navigateur).
    public var multimediaDevant: Bool { MULTIMEDIA.trouve(simplifier(devant)) }
}

let MULTIMEDIA = Motif(#"\b(?:music|musique|spotify|deezer|vlc|iina|quicktime|tv|apple tv|podcasts?|youtube|netflix|twitch|"#
    + #"prime video|disney|canal|molotov|soundcloud|tidal|qobuz|plex|infuse|mpv|elmedia|movist)\b"#)

public let APPLIS: [String: String] = [
    "chrome": "Google Chrome", "reglages": "System Settings", "calculette": "Calculator",
    "calculatrice": "Calculator", "calendrier": "Calendar", "musique": "Music",
    "rappels": "Reminders", "plans": "Maps", "apercu": "Preview", "aide-memoire": "Stickies",
    "raccourcis": "Shortcuts", "dictaphone": "VoiceMemos", "moniteur d'activite": "Activity Monitor"]
public let SITES: [String: String] = [
    "netflix": "https://www.netflix.com", "youtube": "https://www.youtube.com", "gmail": "https://mail.google.com",
    "google": "https://www.google.com", "prime video": "https://www.primevideo.com", "disney+": "https://www.disneyplus.com",
    "disney plus": "https://www.disneyplus.com", "twitch": "https://www.twitch.tv", "deezer": "https://www.deezer.com",
    "spotify": "https://open.spotify.com", "canal+": "https://www.canalplus.com", "molotov": "https://www.molotov.tv",
    "chatgpt": "https://chatgpt.com", "claude": "https://claude.ai", "instagram": "https://www.instagram.com",
    "facebook": "https://www.facebook.com", "linkedin": "https://www.linkedin.com", "x": "https://x.com",
    "leboncoin": "https://www.leboncoin.fr", "amazon": "https://www.amazon.fr", "google maps": "https://maps.google.com"]
public let RACCOURCIS: [String: String] = [
    "entree": "Return", "valide": "Return", "echap": "Escape", "efface": "BackSpace",
    "copie": "cmd+c", "colle": "cmd+v", "annule": "cmd+z", "tout selectionner": "cmd+a",
    "ferme la fenetre": "cmd+w", "nouvel onglet": "cmd+t", "plein ecran": "ctrl+cmd+f"]
let RESERVES: Set<String> = ["stop", "arrete", "arrete tout", "routine", "mes routines"]
let NOMBRES: [String: String] = ["un": "1", "une": "1", "deux": "2", "trois": "3", "quatre": "4", "cinq": "5", "six": "6",
                                 "sept": "7", "huit": "8", "neuf": "9", "dix": "10"]

let POLITESSE = Motif(#"(?i)^(?:(?:oui|ouais|ok|bon|alors|euh|vas-y|allez|et)[ ,]+)*(?:est-ce que tu peux |est-ce que tu pourrais |tu peux |tu pourrais |"#
    + #"peux-tu |pourrais-tu |je veux que tu |j'aimerais que tu |il faut |merci de )?"#)

/// « Oui, tu peux ouvrir Firefox s'il te plaît » -> « ouvrir Firefox ».
public func nettoyer(_ phrase: String) -> String {
    var p = POLITESSE.remplacer(phrase.trimmingCharacters(in: .whitespacesAndNewlines), par: "")
        .trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
    p = Motif(#"(?i)[ ,]*(?:s'il te pla[iî]t|s’il te pla[iî]t|stp|merci)[ .!?]*$"#).remplacer(p, par: "")
    p = Motif(#"(?i)^(ouvre|lance|ferme|mets|baisse|monte)-moi\b"#).remplacer(p, par: "$1")
    let r = p.trimmingCharacters(in: CharacterSet(charactersIn: " .!?"))
    return r.isEmpty ? phrase : r
}

public let QUESTION_ORALE = Motif(#"\?$|^(?:est-ce|quel|quelle|quels|quelles|combien|qu'est|c'est quoi|quoi|ou |quand|comment|pourquoi|qui )"#
    + #"|\b(?:dis-moi|dis moi|lis-moi|lis moi|explique|raconte|resume|a voix haute)\b"#)

/// La première phrase, coupée proprement : ce qu'on lit d'un coup d'œil.
public func phraseCourte(_ texte: String, limite: Int = 90) -> String {
    var t = texte.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    let g = Motif(#"^(.+?[.!?])(?:\s|$)"#).groupes(t)
    if g.count > 1, let p = g[1], p.count >= 8 { t = p }
    if t.count > limite {
        var coupe = String(t.prefix(limite))
        if let i = coupe.lastIndex(of: " ") { coupe = String(coupe[..<i]) }
        t = coupe.trimmingCharacters(in: CharacterSet(charactersIn: ",;:")) + "…"
    }
    return t
}

/// Réponses instantanées, sans IA, aux phrases de présence et de politesse (texte déjà simplifié).
public func reponseImmediate(_ s0: String) -> String? {
    var s = Motif(#"^(?:orso|euh|alors|bon|dis|dis-moi)[ ,]+"#).remplacer(s0, par: "")
    s = Motif(#"[ ,.!?]+$"#).remplacer(s, par: "").trimmingCharacters(in: .whitespaces)
    if Motif(#"(?:est-ce que )?(?:tu m'entends|tu m'entends bien|m'entends-tu|tu es la|t'es la|es-tu la|t'es la orso|"#
             + #"tu m'ecoutes|tu es reveille|y a quelqu'un|je te parle|je parle|tu me reponds)"#).entier(s) {
        return "Oui, je t'entends. Vas-y."
    }
    if Motif(#"(?:merci|merci beaucoup|merci bien|super merci|parfait merci|c'est parfait|nickel|top)"#).entier(s) { return "Avec plaisir." }
    if Motif(#"(?:salut|coucou|bonjour|bonsoir|hello|yo)"#).entier(s) { return "Salut ! Je fais quoi ?" }
    if Motif(#"(?:ca va|comment ca va|tu vas bien|ca roule)"#).entier(s) { return "Nickel. Et toi, je fais quoi ?" }
    if Motif(#"(?:qui es-tu|t'es qui|tu es qui|c'est quoi ton nom|comment tu t'appelles)"#).entier(s) {
        return "Orso, ton assistant sur ce Mac."
    }
    return nil
}

/// Encodage d'une recherche web (équivalent de `quote_plus`).
func encoderRecherche(_ q: String) -> String {
    var permis = CharacterSet.alphanumerics
    permis.insert(charactersIn: "-_.~")
    permis = permis.intersection(CharacterSet(charactersIn: Unicode.Scalar(0)...Unicode.Scalar(127)))
    return q.split(separator: " ", omittingEmptySubsequences: false)
        .map { $0.addingPercentEncoding(withAllowedCharacters: permis) ?? "" }.joined(separator: "+")
}

/// Traduit une phrase en ordre direct, ou nil (la phrase part alors au cerveau). Aucune commande système libre.
public func comprendre(_ phrase: String, _ ctx: ContexteLocal = ContexteLocal()) -> Ordre? {
    let brut = nettoyer(phrase).replacingOccurrences(of: "\u{2019}", with: "'")
    let ecrit = Motif(#"(?is)^(?:écris|ecris|écrire|ecrire|(?:tape|taper)(?!\s+sur\b))\s+(.+)$"#).groupes(brut)
    if ecrit.count > 1, let v = ecrit[1] { return .texte(v) }
    let t = simplifier(brut)
    if ["", "ecran", "montre", "montre l'ecran", "montre-moi l'ecran", "capture", "capture d'ecran"].contains(t) { return .voir }
    if let r = RACCOURCIS[t] { return .touche(r) }
    if ["descends", "descendre", "monte", "monter"].contains(t) { return .defiler(t.hasPrefix("d") ? "down" : "up") }
    if ["pause", "lecture", "play", "mets pause", "reprends", "remets la musique", "mets la musique", "lance la musique"].contains(t) {
        return .media("play_pause")
    }
    // « suivant » seul : piste suivante seulement si on écoute ou regarde quelque chose (sinon : page, photo, étape…)
    if ["chanson suivante", "morceau suivant", "piste suivante", "musique suivante", "video suivante", "episode suivant"].contains(t)
        || Motif(#"^(?:passe|mets|joue)(?: a)? (?:la |le )?(?:chanson|musique|piste|morceau|titre|video|episode) suivante?$"#).entier(t) {
        return .media("next")
    }
    if ["chanson precedente", "morceau precedent", "piste precedente", "musique precedente", "video precedente"].contains(t) {
        return .media("previous")
    }
    if ["suivant", "suivante", "passe", "next"].contains(t) { return ctx.multimediaDevant ? .media("next") : nil }
    if ["precedent", "precedente"].contains(t) { return ctx.multimediaDevant ? .media("previous") : nil }
    if Motif(#"(?:monte|monter|augmente|augmenter|plus fort|mets plus fort)(?: un peu)?(?: le son| le volume)?(?: un peu)?"#).entier(t) {
        return .volume("+")
    }
    if Motif(#"(?:baisse|baisser|diminue|diminuer|moins fort|mets moins fort)(?: un peu)?(?: le son| le volume)?(?: un peu)?"#).entier(t) {
        return .volume("-")
    }
    if ["ferme l'onglet", "ferme cet onglet", "ferme l'onglet actuel"].contains(t) { return .touche("cmd+w") }
    let q = Motif(#"^(?:ferme|quitte)\s+(?:l'appli(?:cation)? |l')?(?!la fenetre|l'onglet|cette fenetre)([a-z0-9][a-z0-9 .'+-]*)$"#).groupes(t)
    if q.count > 1, let nom = q[1], !["tout", "toi", "la", "le", "ca"].contains(nom) {
        if let a = APPLIS[nom] { return .quitter(a) }
        if !ctx.surMac { return .quitter(nom) }
        if let proche = appliProche(nom, choix: ctx.applis) { return .quitter(proche) }
        return nil              // « ferme le dossier », « ferme ce truc » : le cerveau s'en charge
    }
    if t == "muet" || t == "coupe le son" { return .volume("0") }
    let v = Motif(#"^(?:mets le )?(?:volume|son)(?: a)? (\d{1,3})(?: ?%| pour ?cents?)?$"#).groupes(t)
    if v.count > 1, let n = v[1].flatMap({ Int($0) }) { return .volume(String(min(n, 100))) }
    if Motif(#"(?:montre(?:-moi)? |affiche )?(?:les )?(?:boutons|numeros|elements)"#).entier(t) { return .elements }
    let c = Motif(#"^(?:clique|cliquer|clic|appuie|appuyer|touche|tape|taper)\s+(?:sur )?(?:le bouton |le lien |le numero |le |la |les |l')?(.+)$"#).groupes(t)
    if c.count > 1, let cible = c[1] { return .clic(NOMBRES[cible] ?? cible) }
    let r = Motif(#"(?is)^(?:cherche|recherche)\s+(.+)$"#).groupes(brut)
    if r.count > 1, let quoi = r[1] { return .url("https://www.google.com/search?q=" + encoderRecherche(quoi)) }
    let o = Motif(#"^(?:va sur|aller sur|allez sur|ouvre|ouvrir|lance|lancer)\s+(?:le site |l'appli(?:cation)? |l')?(.+)$"#).groupes(t)
    if o.count > 1, var nom = o[1] {
        nom = nom.replacingOccurrences(of: " point ", with: ".")
        if Motif(#"[a-z0-9 -]+\.[a-z]{2,4}"#).entier(nom) { nom = nom.replacingOccurrences(of: " ", with: "") }
        if Motif(#"(?:https?://)?(?:[a-z0-9-]+\.)+[a-z]{2,}(?:/[\w./-]*)?"#).entier(nom) {
            return .url("https://" + Motif("^https?://").remplacer(nom, par: ""))
        }
        if let site = SITES[nom], !(ctx.surMac && appliProche(nom, choix: ctx.applis) != nil) { return .url(site) }
        if !t.hasPrefix("va ") && !t.hasPrefix("aller ") && !t.hasPrefix("allez ") && Motif(#"[a-z0-9][a-z0-9 .'+-]*"#).entier(nom) {
            if let a = APPLIS[nom] { return .appli(a) }
            if !ctx.surMac { return .appli(nom) }
            // sur le Mac, une appli qui n'existe pas n'est pas un ordre direct : le cerveau s'en charge (site, recherche…)
            return appliProche(nom, choix: ctx.applis).map { .appli($0) }
        }
    }
    return nil
}

/// « a puis b » -> ordres. « écris … » prend tout le reste de la phrase. nil = morceau non compris.
public func decouper(_ phrase: String, _ ctx: ContexteLocal = ContexteLocal()) -> [Ordre?] {
    var p = phrase
    var queue: [String] = []
    let re = try! NSRegularExpression(pattern: #"(?i)(?:^|\bpuis )\s*(?:écris|ecris|écrire|ecrire|(?:tape|taper)(?!\s+sur\b))\s"#)
    if let m = re.firstMatch(in: p, range: NSRange(p.startIndex..., in: p)), let r = Range(m.range, in: p) {
        queue = [Motif(#"(?i)^puis\s+"#).remplacer(String(p[r.lowerBound...]), par: "")]
        p = String(p[..<r.lowerBound])
    }
    let bouts = Motif(#"(?i)\bpuis\b"#).decouper(p).filter { !$0.trimmingCharacters(in: CharacterSet(charactersIn: " ,")).isEmpty } + queue
    let ordres = bouts.map { comprendre($0.trimmingCharacters(in: CharacterSet(charactersIn: " ,")), ctx) }
    return ordres.isEmpty ? [.voir] : ordres
}

extension Motif {
    /// Équivalent de `re.split`.
    func decouper(_ t: String) -> [String] {
        var morceaux: [String] = []
        var debut = t.startIndex
        for m in re.matches(in: t, range: NSRange(t.startIndex..., in: t)) {
            guard let r = Range(m.range, in: t) else { continue }
            morceaux.append(String(t[debut..<r.lowerBound]))
            debut = r.upperBound
        }
        morceaux.append(String(t[debut...]))
        return morceaux
    }
    /// Toutes les correspondances (groupe 0), comme `re.findall` sans groupe.
    func toutes(_ t: String) -> [String] {
        re.matches(in: t, range: NSRange(t.startIndex..., in: t)).compactMap { Range($0.range, in: t).map { String(t[$0]) } }
    }
}

/// Ressemblance de deux textes (même calcul que `difflib.SequenceMatcher.ratio`).
public func ressemblanceTexte(_ a: String, _ b: String) -> Double {
    let x = Array(a), y = Array(b)
    guard !x.isEmpty || !y.isEmpty else { return 1 }
    func communs(_ a0: Int, _ a1: Int, _ b0: Int, _ b1: Int) -> Int {
        guard a0 < a1, b0 < b1 else { return 0 }
        var meilleur = (i: a0, j: b0, n: 0)
        var precedent = [Int](repeating: 0, count: b1 - b0 + 1)
        for i in a0..<a1 {
            var ligne = [Int](repeating: 0, count: b1 - b0 + 1)
            for j in b0..<b1 where x[i] == y[j] {
                let n = precedent[j - b0] + 1
                ligne[j - b0 + 1] = n
                // le plus long, puis le plus tôt dans a, puis le plus tôt dans b (comme difflib)
                if n > meilleur.n || (n == meilleur.n && (i - n + 1 < meilleur.i || (i - n + 1 == meilleur.i && j - n + 1 < meilleur.j))) {
                    meilleur = (i - n + 1, j - n + 1, n)
                }
            }
            precedent = ligne
        }
        guard meilleur.n > 0 else { return 0 }
        return meilleur.n + communs(a0, meilleur.i, b0, meilleur.j) + communs(meilleur.i + meilleur.n, a1, meilleur.j + meilleur.n, b1)
    }
    return 2.0 * Double(communs(0, x.count, 0, y.count)) / Double(x.count + y.count)
}

/// Nom d'appli installée qui se prononce presque pareil, ou nil s'il y a un doute.
public func appliProche(_ nom: String, choix: [String]) -> String? {
    func cle(_ t: String) -> String {
        var c = Motif("[^a-z0-9]").remplacer(simplifier(t), par: "").replacingOccurrences(of: "ph", with: "f")
            .replacingOccurrences(of: "y", with: "i")
        c = Motif("ee+|er$|ez$").remplacer(c, par: "i")
        return Motif(#"(.)\1+"#).remplacer(c, par: "$1")
    }
    var noms: [String: String] = [:]
    for a in choix { noms[a] = a }
    for (k, v) in APPLIS { noms[k] = v }
    let c = cle(nom)
    let notes = noms.map { (ressemblanceTexte(c, cle($0.key)), $0.value) }
        .sorted { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 > $1.1 }
    guard let premier = notes.first, premier.0 >= 0.8 else { return nil }
    if notes.dropFirst().contains(where: { $0.0 > premier.0 - 0.06 && $0.1 != premier.1 }) { return nil }
    return premier.1
}

// MARK: - avis, analyse, suite de conversation (journal réel du 22/12)

/// Une demande d'avis ou d'analyse : réponse complète, aucune modification.
public enum DemandeAvis {
    static let AVIS = Motif(#"\b(?:analyse|analyser|analyses|ton avis|avis sur|qu'est-ce que tu en penses|qu'en penses-tu|tu en penses quoi|"#
        + #"que penses-tu|tu penses quoi|dis-moi ce que|dis-moi si|dis moi ce que|explique(?:-moi)?|evalue|evaluer|critique|juge|"#
        + #"donne-moi ton|c'est bien|ca rend bien|c'est reussi|ca va comme ca|tu trouves|qu'est-ce qui va|qu'est-ce qui ne va pas|"#
        + #"points forts|points faibles|note sur 10)\b"#)
    /// Verbes qui demandent un changement : ce n'est plus seulement un avis (mais chaque modification reste soumise à accord).
    static let CHANGER = Motif(#"\b(?:ameliore|ameliorer|amelioree?s?|change|changer|modifie|modifier|corrige|corriger|reecris|reecrire|refais|refaire|"#
        + #"mets a jour|mettre a jour|remplace|remplacer|ecris|ecrire|redige|rediger|enregistre|publie|envoie|supprime|reordonne|reorganise|"#
        + #"deplace|ajoute|retire)\b"#)
    public static func estAvis(_ s: String) -> Bool { AVIS.trouve(s) && !CHANGER.trouve(s) }
}

/// « et après », « pourquoi » : la suite de la conversation en cours (une question, pas une nouvelle action).
public let SUITE_COURTE = Motif(#"(?:et (?:apres|ensuite|puis|alors|la suite|maintenant|toi|sinon)|pourquoi(?: ca| pas)?|comment ca|c'est a dire|"#
    + #"c'est tout|quoi d'autre|autre chose|et la suite|et du coup|du coup|ah bon|vraiment|tu en penses quoi|continue|vas-y|vas y|go|"#
    + #"et donc|alors|ensuite|la suite|et le reste|et les photos|et la bio)\s*\??"#)
/// …parmi elles, celles qui demandent de poursuivre l'action en cours.
public let SUITE_ACTION = Motif(#"(?:continue|vas-y|vas y|go)\s*\??"#)

/// Découpe un texte en phrases pour la voix (aux . ! ? : suivis d'un blanc), sans hacher : un morceau trop
/// court est rattaché au suivant. Les signes de mise en forme sont retirés.
public func decouperPhrases(_ texte: String) -> [String] {
    let propre = Motif(#"[*_`#>\[\]]"#).remplacer(texte, par: "").split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    var phrases: [String] = []
    var courant = ""
    let car = Array(propre)
    for (i, c) in car.enumerated() {
        courant.append(c)
        let fin = ".!?:…".contains(c) && (i + 1 == car.count || car[i + 1] == " ")
        if fin {
            let p = courant.trimmingCharacters(in: .whitespaces)
            if p.count >= 12 || phrases.isEmpty && i + 1 == car.count { phrases.append(p); courant = "" }
        }
    }
    let reste = courant.trimmingCharacters(in: .whitespaces)
    if !reste.isEmpty {
        if reste.count < 12, let d = phrases.popLast() { phrases.append(d + " " + reste) } else { phrases.append(reste) }
    }
    return phrases
}
