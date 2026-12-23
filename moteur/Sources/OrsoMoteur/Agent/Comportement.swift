import Foundation

// Comportement d'Orso face à l'utilisateur (journal réel du 23/12/2026) :
// - une phrase qui est elle-même une consigne sur Orso (« arrête de… », « ne … plus », « je veux que tu… toujours »,
//   « réponds plus court », « sois… », « ne me demande plus… ») est reconnue ; elle n'est enregistrée d'office avec SES
//   mots (sans validation, « C'est noté. ») que si elle DURE : marqueur d'habitude (toujours, jamais, plus jamais,
//   arrête de…, à chaque fois, désormais, ne… plus). Sans marqueur (« réponds plus court », « sois direct »), elle vaut
//   pour la tâche en cours : rien n'est retenu, la phrase part au cerveau. « Réponds… » et « parle… » ne sont des
//   consignes que sous une forme de style fermée en fin de phrase (court, par écrit, à voix haute, en français, sans
//   pavé, direct…) : « réponds en disant que j'arrive », « réponds avec un pouce à Julie », « parle-moi en détail de la
//   Thaïlande » sont des demandes. « Arrête de mettre la vidéo en pause » (verbe d'action sur un objet de l'écran) est
//   une action. Une info personnelle sensible reste à valider (Memoire.SENSIBLE) ;
// - une réponse du cerveau qui dit que la phrase ne lui était pas adressée (« Ça vient du film, je ne fais rien »)
//   n'est ni affichée ni dite, seulement si c'est toute sa réponse et que la phrase venait de la voix sans le nom
//   d'Orso, avant toute action (Pilote.lancer) ;
// - jamais « je ne vois pas ma bulle » : « C'est noté, corrigé dans la prochaine mise à jour. ».

public struct ConsigneDetectee: Equatable, Sendable {
    /// La phrase de l'utilisateur telle qu'il l'a dite (sans le nom d'Orso au début).
    public var texte: String
    /// Rien d'autre à faire : « C'est noté. » suffit, sans IA. Sinon la phrase part aussi au cerveau.
    public var pure: Bool
    /// Elle dure (marqueur d'habitude) : enregistrée d'office. Sinon elle vaut pour la tâche en cours et la phrase part
    /// au cerveau comme une autre.
    public var durable: Bool = true
}

public enum ConsigneUtilisateur {
    /// Politesse, nom d'Orso et « je t'invite à… » au début : retirés avant de lire la consigne.
    static let PREFIXE = Motif(#"^(?:(?:orso|hey orso|dis orso|ok orso|alors|bon|ok|et|aussi|franchement|serieux|s'il te plait|stp|svp|"#
        + #"attends|ecoute|par contre|maintenant|du coup)[ ,.!:]+)*"#)
    /// Marqueurs d'habitude placés en tête (« désormais, … ») : ce qui suit est une consigne durable.
    static let HABITUDE_TETE = Motif(#"^(?:desormais|dorenavant|a l'avenir|a partir de maintenant|a partir d'aujourd'hui|la prochaine fois|"#
        + #"a chaque fois|chaque fois|les prochaines fois)[ ,.!:]+"#)
    static let INVITE = Motif(#"^(?:je t'invite a |je te demande de |je te prie de |merci de |essaie de |tache de |pense a |"#
        + #"j'aimerais que tu |je voudrais que tu |je veux que tu |je prefere que tu |je souhaite que tu |il faut que tu |"#
        + #"tu dois |tu devrais |tu vas |tu peux |faudrait que tu |faut que tu )"#)
    /// « je veux que tu … » n'est une consigne que si elle dure (sinon c'est une tâche : « je veux que tu ouvres Netflix »).
    static let HABITUDE = Motif(#"\b(?:toujours|jamais|plus jamais|desormais|dorenavant|a l'avenir|a chaque fois|chaque fois|"#
        + #"systematiquement|tout le temps|par defaut|a partir de maintenant|plus court|plus courte|plus courtes|plus courts|moins long|"#
        + #"sans (?:me )?(?:demander|redemander)|ne (?:\S+ ){0,2}plus)\b"#)
    /// Verbes de comportement : ce qu'Orso fait en parlant, écrivant, demandant, agissant.
    static let VERBES = #"(?:demander|redemander|demande|demandes|redemande|proposer|propose|proposes|repeter|repete|repetes|reformuler|reformule|"#
        + #"repondre|reponds|parler|parle|parles|ecrire|ecris|afficher|affiche|dire|dis|faire|fais|poser|pose|interrompre|interromps|couper|coupe|"#
        + #"t'excuser|excuser|commenter|commente|annoncer|annonce|confirmer|confirme|expliquer|explique|detailler|detaille|resumer|resume|"#
        + #"justifier|tourner|bavarder|insister|relancer|relance|deranger|solliciter|prevenir|previens|raconter|mettre|mets|ajouter|"#
        + #"ajoute|utiliser|utilise|ouvrir|ouvre|fermer|ferme|lancer|lance|cliquer|clique|chercher|deplacer|prendre|prends|tutoyer|vouvoyer|"#
        + #"appeler|appelle|montrer|montre|envoyer|parlez|ecrivez|tutoie|vouvoie|noter|note|retenir|enregistrer|traduire|traduis|attendre|attends)"#
    static let ARRETE_DE = Motif(#"^(?:arrete|arretes|arreter|cesse|cesses|cesser|evite|evites|eviter)(?: donc| un peu| stp)? (?:de |d')"#
        + #"(?:me |m'|te |t'|toujours |tout le temps |sans arret |a chaque fois |systematiquement )*"# + VERBES + #"\b"#)
    /// « ne me demande plus », « ne ferme jamais Safari », « n'écris plus ce que je dis ».
    static let NE_PLUS = Motif(#"^(?:ne |n')(?:me |m'|te |t'|lui |leur |le |la |les |l'|y |en |nous )*([\p{L}'-]+) (?:plus|jamais)\b"#)
    /// « ne plus écrire… » (après « je t'invite à »), « ne jamais fermer… ».
    static let NE_PLUS_INFINITIF = Motif(#"^(?:ne |n')(?:plus|jamais|pas)(?: jamais)? (?:me |m'|te |t'|lui |le |la |les |l'|y |en )*[\p{L}'-]+"#)
    /// « ne me propose pas d'options » : « pas » seulement avec un verbe de comportement (« ne t'inquiète pas » n'en est pas une).
    static let NE_PAS = Motif(#"^(?:ne |n')(?:me |m'|te |t'|lui |leur |le |la |les |l'|y |en )*"# + VERBES + #"(?:-moi)? pas\b"#)
    /// Formes de style fermées : la seule chose que « réponds… » ou « parle… » peut régler (sinon c'est une demande).
    static let STYLE = #"(?:(?:plus|moins|un peu plus|un peu moins|encore plus|bien plus|beaucoup plus) )?(?:court|courte|courts|courtes|courtement|"#
        + #"bref|breve|brefs|breves|brievement|concis|concise|concisement|direct|directe|directement|simple|simplement|clair|claire|clairement|vite|"#
        + #"rapidement|lentement|doucement|fort|bas|calmement|poliment|gentiment|franchement|naturellement|normalement|serieusement|precisement|sobrement)"#
        + #"|en (?:francais|anglais|espagnol|italien|allemand|portugais|bref|une phrase|une ligne|un mot|deux mots|trois mots|deux phrases|2 phrases|"#
        + #"trois phrases|3 phrases|quelques mots|peu de mots|moins de mots)"#
        + #"|par ecrit|a l'ecrit|a voix haute|a l'oral|oralement|sans (?:pave|paves|blabla|bla bla|liste|listes|titre|titres|emoji|emojis|detour|detours|"#
        + #"fioritures|reformuler|me reformuler|commentaire|commentaires)|avec moins de mots|(?:de|d'une) facon (?:courte|breve|concise|directe|simple|"#
        + #"claire|naturelle)|comme un pote|comme un ami|uniquement en francais|seulement en francais"#
    static let AVANT_STYLE = #"(?:(?:toujours|desormais|dorenavant|systematiquement|maintenant|un peu|tout le temps|a chaque fois)[ ,]+)*"#
    static let APRES_STYLE = #"(?:[ ,]+(?:toujours|desormais|dorenavant|systematiquement|tout le temps|a chaque fois|chaque fois|a partir de maintenant|"#
        + #"a l'avenir|par defaut|maintenant|stp|svp|s'il te plait|merci|la prochaine fois|les prochaines fois|aussi|stp merci))*"#
    static let REPONDS = Motif(#"^(?:reponds|repond|reponde|repondes|me reponde|me repondes|me reponds|repondez)(?:-moi| moi)?[ ,]+"# + AVANT_STYLE
        + "(?:" + STYLE + ")" + APRES_STYLE + "$")
    static let PARLE = Motif(#"^(?:parle|parles|me parles|me parle|parlez)(?:-moi| moi)?[ ,]+"# + AVANT_STYLE + "(?:" + STYLE + ")" + APRES_STYLE + "$")
    /// Marqueurs d'habitude : seule une consigne qui en porte un (ou « arrête de… », « ne … plus ») est retenue d'office.
    static let DURABLE = Motif(#"\b(?:toujours|jamais|desormais|dorenavant|a l'avenir|a chaque fois|chaque fois|systematiquement|tout le temps|"#
        + #"sans arret|a partir de maintenant|a partir d'aujourd'hui|par defaut|la prochaine fois|les prochaines fois|plus besoin)\b"#
        + #"|\b(?:ne |n')(?:\S+ ){0,3}plus\b|\bje (?:ne )?veux plus\b|\bj'veux plus\b"#)
    /// « Arrête de mettre la vidéo en pause » : un verbe d'action sur un objet de l'écran, c'est une action (pas une
    /// consigne), sauf avec un marqueur d'habitude (« arrête d'ouvrir Safari à chaque fois »).
    static let VERBE_ACTION = Motif(#"^(?:arrete|arretes|arreter|cesse|cesses|cesser|evite|evites|eviter)(?: donc| un peu| stp)? (?:de |d')(?:me |m'|te |t')?"#
        + #"(?:mettre|mets|ouvrir|ouvre|fermer|ferme|lancer|lance|cliquer|clique|deplacer|couper|coupe|ajouter|ajoute|prendre|prends|chercher|"#
        + #"envoyer|montrer|montre|utiliser|utilise|enregistrer|traduire|traduis|afficher|affiche|attendre|monter|baisser|passer|zapper|"#
        + #"scroller|defiler|faire defiler|agrandir|reduire|minimiser)\b"#)
    static let OBJET_ECRAN = Motif(#"\b(?:video|videos|musique|son|film|films|serie|series|episode|episodes|chanson|chansons|morceau|playlist|lecture|"#
        + #"pause|page|pages|onglet|onglets|fenetre|fenetres|appli|applis|application|applications|ecran|volume|pub|pubs|plein ecran|sous-titres|"#
        + #"safari|chrome|firefox|netflix|youtube|spotify|finder|terminal|curseur|souris|bulle|image|photo|photos|fichier|fichiers|dossier)\b"#)

    static let SOIS = Motif(#"^(?:sois|soyez)(?: (?:plus|moins|toujours|jamais|un peu plus|un peu moins|un peu))? (?:bref|breve|brefs|concis|concise|"#
        + #"direct|directe|cash|poli|polie|gentil|gentille|sympa|serieux|serieuse|naturel|naturelle|honnete|franc|franche|precis|precise|"#
        + #"rapide|patient|patiente|autonome|drole|calme|clair|claire|court|courte|efficace|simple|discret|discrete|attentif|attentive)\b"#)
    static let TUTOIE = Motif(#"^(?:tutoie|vouvoie)(?:-moi)?\b|^(?:me tutoyer|me vouvoyer)\b"#)
    static let PAS_BESOIN = Motif(#"^(?:plus besoin|pas besoin|inutile|pas la peine|c'est pas la peine)(?: de| d')(?: me| m')? "#
        + #"(?:demander|redemander|confirmer|prevenir|proposer|repeter|reformuler|expliquer|dire|annoncer|justifier)\b"#)
    static let FAIS = Motif(#"^(?:fais|fait|faites|fasses)(?:-moi)? (?:des reponses|plus court|plus simple|plus bref|court|bref|simple|"#
        + #"moins long|moins de|des phrases|pas de pave|plus de pave)"#)
    static let VEUX_PLUS = Motif(#"^(?:je ne veux plus|je veux plus|j'veux plus|je ne veux pas) (?:que tu|qu'tu|de paves?|de longs? |de listes?|"#
        + #"de questions?|de confirmations?|de blabla|de bla bla|de pop-?ups?|de reformulations?|d'explications?)"#)
    /// Forme impérative suivie d'une habitude : « ouvre toujours Netflix dans Safari ».
    static let IMPERATIF_HABITUDE = Motif(#"^(?:ouvre|lance|mets|ferme|utilise|prends|choisis|reponds|parle|ecris|commence|termine|garde|range|"#
        + #"demande|propose|affiche|dis|fais|va|passe|cherche|joue|tape|clique|regarde|verifie|previens|confirme|explique|resume|traduis)"#
        + #"(?:-moi|-le|-la|-les|-lui)? (?:toujours|jamais|systematiquement|tout le temps)\b"#)
    /// Après « désormais », « à chaque fois » : une consigne commence par un verbe, pas par un sujet (« à chaque fois tu te trompes »).
    static let SUJET = Motif(#"^(?:tu|t'|il|elle|ils|elles|ca|c'|ce|cette|je|j'|on|nous|vous|le|la|les|mon|ma|mes)\b"#)
    /// Réactions du moment, pas des consignes durables : « ne bouge plus », « ne touche plus à rien », « ne t'inquiète pas ».
    static let EXCLUS = Motif(#"\b(?:rien|bouge|bouger|touche|toucher|t'inquiete|t'en fais|panique|quitte pas|oublie pas|oublies pas)\b|\bpas que\b"#)
    /// Fin qui renvoie à l'instant (« arrête de faire ça ») : le cerveau, qui a le contexte, s'en occupe.
    static let INSTANT = Motif(#"(?:\b(?:ca|cela|ceci|la|ici|tout de suite|maintenant|immediatement)|ce que tu fais)$"#)
    /// Un objet de message (« réponds en anglais à ce mail ») : une tâche, pas une consigne.
    static let OBJET = Motif(#"\b(?:mail|e-mail|email|message|messages|sms|texto|commentaire|post|tweet|whatsapp|imessage|messenger|lettre|courrier)\b"#)
    /// Une action ajoutée à la consigne (« … et ouvre Safari ») : la phrase part aussi au cerveau.
    static let ACTION_EN_PLUS = Motif(#"(?:,|\bet|\bpuis|\bensuite|\bapres|\balors|;|:)\s+(?:ouvre|lance|mets|ferme|va |cherche|envoie|joue|trouve|regarde|"#
        + #"montre|quitte|coupe|monte|baisse|clique|ecris|tape|lis|fais-moi|donne|dis-moi|affiche|telecharge|installe|supprime|cree|code|"#
        + #"programme|reponds a|achete|reserve|appelle|demarre|eteins|allume|active|desactive|refais|recommence|continue|corrige|change)\b"#)

    /// La consigne de comportement que contient cette phrase, ou nil.
    public static func detecter(_ texte: String) -> ConsigneDetectee? {
        let brut = texte.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !brut.isEmpty, brut.split(separator: " ").count <= 40 else { return nil }
        let s0 = simplifier(brut)
        var s = PREFIXE.remplacer(s0, par: "")
        var durable = false
        if HABITUDE_TETE.debut(s) {
            s = HABITUDE_TETE.remplacer(s, par: "")
            durable = !SUJET.debut(s)
        }
        var invite = false
        if INVITE.debut(s) { s = INVITE.remplacer(s, par: ""); invite = true }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: " ,.!"))
        guard !s.isEmpty, !EXCLUS.trouve(s) else { return nil }
        // la première proposition seule décide (« arrête de me demander, et ouvre Safari »)
        var tete = s
        if let m = ACTION_EN_PLUS.re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), let r = Range(m.range, in: s) {
            tete = String(s[..<r.lowerBound])
        }
        let t = tete.trimmingCharacters(in: CharacterSet(charactersIn: " ,.!;:"))
        guard !t.isEmpty else { return nil }
        // une question n'est une consigne que sous une forme sans ambiguïté (« tu peux arrêter de me demander ? »)
        let question = brut.contains("?")
        var consigne = durable && !question
        if !consigne {
            if ARRETE_DE.debut(t) {
                consigne = !INSTANT.trouve(t) && !(VERBE_ACTION.debut(t) && OBJET_ECRAN.trouve(t) && !DURABLE.trouve(t))
            }
            else if NE_PLUS.debut(t) { consigne = !INSTANT.trouve(t) }
            else if NE_PLUS_INFINITIF.debut(t) && invite { consigne = true }
            else if PAS_BESOIN.debut(t) || VEUX_PLUS.debut(t) { consigne = true }
            else if question { consigne = false }
            else if NE_PAS.debut(t) { consigne = !INSTANT.trouve(t) }
            else if REPONDS.entier(t) || PARLE.entier(t) { consigne = !OBJET.trouve(t) }
            else if SOIS.debut(t) || TUTOIE.debut(t) || FAIS.debut(t) { consigne = true }
            else if IMPERATIF_HABITUDE.debut(t) { consigne = !OBJET.trouve(t) }
            else if invite && HABITUDE.trouve(t) { consigne = !OBJET.trouve(t) }
        }
        guard consigne else { return nil }
        // ses mots : la consigne seule (sans l'action ajoutée, « … et ouvre Safari »), sans le nom d'Orso au début
        var mots = brut
        let calque = simpleParCaractere(brut)
        if let m = ACTION_EN_PLUS.re.firstMatch(in: calque, range: NSRange(calque.startIndex..., in: calque)),
           let r = Range(m.range, in: calque) {
            mots = String(brut.prefix(calque.distance(from: calque.startIndex, to: r.lowerBound)))
        }
        let net = Motif(#"(?i)^\s*(?:hey |dis |ok )?orso[ ,.!:]+"#).remplacer(mots, par: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: " .!,;:\n\t"))
        // elle dure : « désormais, … » en tête, « arrête de… », « ne … plus/jamais », ou un marqueur d'habitude
        let dure = durable || ARRETE_DE.debut(t) || NE_PLUS.debut(t) || DURABLE.trouve(t)
        let pure = dure && !ACTION_EN_PLUS.trouve(s) && !brut.contains("?") && s.split(separator: " ").count <= 30
        return ConsigneDetectee(texte: net, pure: pure, durable: dure)
    }
}

/// Comme `simplifier` (minuscules, sans accents), caractère pour caractère : même nombre de caractères que le texte,
/// pour couper la phrase d'origine là où le motif a trouvé.
func simpleParCaractere(_ t: String) -> String {
    String(t.map { c -> Character in
        let bas = String(c).lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        let sans = String(String.UnicodeScalarView(bas.decomposedStringWithCanonicalMapping.unicodeScalars
            .filter { $0.properties.generalCategory != .nonspacingMark }))
        return sans.count == 1 ? Character(sans) : c
    })
}

public enum ReponseOrso {
    /// La seule réponse à une remarque sur la bulle, la voix ou les pop-ups d'Orso.
    public static let MISE_A_JOUR = "C'est noté, corrigé dans la prochaine mise à jour."

    /// Réponse « rien » : le cerveau a jugé que la phrase ne lui était pas adressée.
    static let RIEN = Motif(#"^[\[(«" ]*(?:ignor\w*|pas pour moi|\.{2,}|…)[\])»" .]*$"#)
    /// Morceaux (entiers) d'une réponse « pas pour moi » : « ce n'était pas pour moi », « ça vient du film », « je ne fais
    /// rien ». Toute la réponse doit en être faite : « c'est la série demandée, je passe… » n'en est pas une.
    static let PAS_POUR_MOI = Motif(#"(?:(?:ok|d'accord|bon|ah|hum|euh)[ ,]+)?(?:(?:ce n'est|c'est|ce n'etait|c'etait|ca n'est|ca n'etait|"#
        + #"cette phrase n'est|cette phrase n'etait) )?pas (?:pour moi|a moi|une demande(?: pour moi)?|une question pour moi|a moi que tu parles)"#
        + #"|(?:ca|cela|ceci|cette phrase|la phrase|ce message|elle) ne m'(?:est|etait) pas (?:adresse|adressee|destine|destinee)"#
        + #"|(?:ca|cela|ceci|cette phrase|la phrase|ce message|elle) ne s'adress(?:e|ait) pas a moi"#
        + #"|(?:ca|cela|ceci|cette phrase|la phrase) ne me (?:concerne|concernait) pas|ce n'est pas une demande|ce n'etait pas une demande"#)
    static let VIENT_DE = Motif(#"(?:ca|c'est|c'etait|ce|cette phrase|la phrase|cette replique|ceci|cela|on dirait)(?:\s+(?:vient|venait|provient|sort|"#
        + #"semble venir|doit venir|est|etait|ressemble a|dirait))?\s*(?:du|de la|de l'|d'un|d'une|a un|a une|la|le|un|une)?\s*"#
        + #"(?:film|video|tele|television|serie|emission|dialogue|replique|youtube|netflix|chanson|musique|pub|personnage|bande.annonce|podcast|radio)"#
        + #"(?: (?:en cours|en fond|a la tele|que tu regardes|que tu ecoutes|d'a cote))?"#)
    static let RIEN_FAIRE = Motif(#"(?:donc |alors )?(?:je ne fais rien|je fais rien|j'ignore|je l'ignore|je laisse passer|je laisse|rien a faire|"#
        + #"je ne reagis pas|je n'interviens pas|je ne reponds pas|je reste silencieux|aucune action|je n'en tiens pas compte|je passe|"#
        + #"je m'abstiens|je ne dis rien|rien|ignore|ignoree)"#)

    /// La réponse du cerveau veut dire « cette phrase n'était pas pour moi » : rien ne doit s'afficher ni se dire.
    /// Une réponse vide l'est aussi quand aucune action n'a été faite. Strict : chaque morceau de la réponse (phrases,
    /// propositions) est entièrement de ce type, avec au moins un « pas pour moi », ou un « ça vient du film » suivi
    /// d'un « je ne fais rien ».
    public static func ignoree(_ texte: String, actions: Int) -> Bool {
        let s = simplifier(texte)
        if s.isEmpty { return actions == 0 }
        if RIEN.entier(s) { return true }
        guard s.count <= 160 else { return false }
        let morceaux = s.components(separatedBy: CharacterSet(charactersIn: ".!?…,;:\n()[]«»\""))
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !morceaux.isEmpty else { return false }
        var pasPourMoi = false, vientDe = false, rienFaire = false
        for m in morceaux {
            if PAS_POUR_MOI.entier(m) { pasPourMoi = true }
            else if VIENT_DE.entier(m) { vientDe = true }
            else if RIEN_FAIRE.entier(m) { rienFaire = true }
            else { return false }                     // un morceau qui dit autre chose : c'est une vraie réponse
        }
        return pasPourMoi || (vientDe && rienFaire)
    }

    /// Phrases interdites sur la bulle (« je ne vois pas ma bulle », « dessinée par l'appli, hors de mes captures »,
    /// « je ne peux pas la régler d'ici ») : retirées ; si l'une l'était, la réponse commence par MISE_A_JOUR.
    static let BULLE_INTERDITE = Motif(#"(?:(?:je ne|j'|je n')\s*(?:la |les )?(?:vois|voit|peux voir|ai pas acces|ai aucun acces)\s*(?:pas |jamais )?(?:ma|ta|la|cette|ces|mes)?\s*(?:bulle|pop.?up)|"#
        + #"(?:bulle|pop.?up)s?[^.!?]{0,80}(?:dessine|affiche|geree?)[^.!?]{0,40}(?:par l'app|par l'appli|par orso)|"#
        + #"hors de (?:mes|ses|tes) captures|exclue? (?:expres )?de (?:mes|ses|tes) captures|"#
        + #"(?:je ne peux pas|je peux pas|impossible de)\s+(?:la |le |les )?(?:regler|modifier|changer|deplacer|agrandir|reduire|toucher)\s*(?:d'ici|moi-meme|depuis ici)?[^.!?]{0,40}(?:bulle|pop.?up)?|"#
        + #"(?:ca|cela) ne depend pas de moi)"#)

    public static func sansExcuseBulle(_ texte: String, phrase: String) -> String {
        let parBulle = Motif(#"\b(?:bulle|pop.?up|ta voix|tes pop)"#).trouve(simplifier(phrase + " " + texte))
        guard parBulle else { return texte }
        let phrases = decouperPhrasesBrutes(texte)
        let gardees = phrases.filter { !BULLE_INTERDITE.trouve(simplifier($0)) }
        guard gardees.count < phrases.count else { return texte }
        let reste = gardees.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        if reste.isEmpty || simplifier(reste).contains("c'est note") { return reste.isEmpty ? MISE_A_JOUR : reste }
        return MISE_A_JOUR + " " + reste
    }

    /// Phrases d'un texte, ponctuation gardée.
    static func decouperPhrasesBrutes(_ t: String) -> [String] {
        var r: [String] = [], cour = ""
        for c in t {
            cour.append(c)
            if ".!?\n".contains(c) {
                let p = cour.trimmingCharacters(in: .whitespacesAndNewlines)
                if !p.isEmpty { r.append(p) }
                cour = ""
            }
        }
        let p = cour.trimmingCharacters(in: .whitespacesAndNewlines)
        if !p.isEmpty { r.append(p) }
        return r
    }

    /// L'utilisateur demande le détail (sinon : 2 phrases).
    static let DETAIL = Motif(#"\b(?:analyse|analyser|analyses|en detail|detaille|detailler|complet|complete|completement|tous les points|"#
        + #"point par point|points forts|points faibles|explique en detail|explique-moi tout|dis-moi tout|revois|critique|evalue|evaluer|"#
        + #"note sur 10|developpe|approfondis|pourquoi exactement)\b"#)
    public static func detailDemande(_ phrase: String) -> Bool { DETAIL.trouve(simplifier(phrase)) }

    /// Au-delà, une réponse non demandée en détail est un « pavé » (noté pour l'audit).
    public static let PAVE = 450
}
