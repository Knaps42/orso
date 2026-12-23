// Ce qu'Orso montre à l'écran, dessiné par l'app : son orbe (ronde, sans aucun cadre) quand il t'écoute ou
// travaille, et de petites cartes empilées comme des notifications (ce qu'il fait, sa réponse, une info), qui
// apparaissent puis s'effacent seules. Ta phrase n'est JAMAIS recopiée dans une carte (remarque de
// l'utilisateur, 0.91) : l'orbe suffit à montrer qu'il t'a entendu.
// La pile tient par son coin haut-droit (comme les notifications) ou haut-gauche si tu l'as posée à gauche :
// d'une réponse à l'autre son bord extérieur ne bouge plus. Elle se déplace à la souris ; double-clic = retour.
// Le moteur (dans l'app) lui passe directement les messages de l'ancien voyant.py (VoyantBulle, moteur_swift.swift) :
//   {"etat": "repos|ecoute|reflechit|agit|accord", "texte": "…", "sorte": "toi|pense"}   {"bulle": "…", "qui": "claude|systeme"}
// Logique (quelles cartes, quelles tailles, quel coin) : moteur/Sources/OrsoMoteur/Mac/AffichageLogique.swift,
// testée sous Linux. La taille de la fenêtre est CALCULÉE avec les mêmes mesures que le dessin (GabaritBulle) :
// la fenêtre fait toujours la taille de la pile, marges des ombres comprises, rien n'est rogné.
// Rien de tout cela n'apparaît dans les captures d'écran d'Orso : le moteur lit donc ce que montre la bulle
// (`resume`, donné au cerveau à chaque demande) pour qu'Orso ne dise jamais « je ne vois pas de bulle ».
// Une réponse s'efface seule (4 s + 60 ms par caractère, 45 s au plus) SAUF tant qu'elle défile (elle reste
// jusqu'au clic ou à la demande suivante), disparaît en fondu dès qu'une vidéo ou une appli passe en plein écran
// ou qu'on dit « cache la bulle ». Un clic la garde ; un second clic la ferme.
// Audit visuel : `Orso --rendu-ui <dossier>` (mac/rendu_ui.swift) dessine ces mêmes vues dans tous leurs états.
import AppKit
import QuartzCore
import SwiftUI

/// Une ligne de la pile : la carte d'état (le texte du moment) ou une carte, avec sa place calculée.
struct LigneBulle: Identifiable, Equatable {
    enum Genre: Equatable {
        case etat
        case carte(SorteCarte)
    }
    let id: String
    let genre: Genre
    let texte: String
    let bloc: GabaritBulle.Bloc
    let epingle: Bool

    var taille: CGFloat { LigneBulle.taille(genre) }
    var semigras: Bool { genre == .etat }
    static func taille(_ g: Genre) -> CGFloat { g == .carte(.reponse) ? 14 : 13 }
}

/// Ce que la vue dessine, calculé d'un bloc avec la taille de la fenêtre : les deux ont toujours les mêmes nombres.
struct ImageBulle: Equatable {
    var lignes: [LigneBulle] = []
    var disposition = GabaritBulle.Disposition.vide
    var aDroite = true
}

final class EtatBulle: ObservableObject {
    @Published var etat = "repos"
    @Published var niveau: CGFloat = 0
    @Published var image = ImageBulle()
    /// La souris est sur la bulle : rien ne s'efface pendant qu'on lit.
    var survol = false
}

let teintes: [String: Color] = [
    "repos": Color(red: 0.55, green: 0.55, blue: 1), "ecoute": Color(red: 0.25, green: 0.82, blue: 1),
    "reflechit": Color(red: 0.70, green: 0.48, blue: 1), "agit": Color(red: 1, green: 0.58, blue: 0.30),
    "accord": Color(red: 1, green: 0.78, blue: 0.25),
]

private let irise: [Color] = [.orange, .pink, .purple, .blue, .cyan, .orange]

/// Orbe irisée (comme le logo), parfaitement ronde : un anneau qui tourne doucement, un disque sombre, et un
/// halo en dégradé radial qui s'éteint AVANT le bord de son cercle (pas de flou qui déborde : rien n'est rogné
/// en carré par la fenêtre). Le halo grossit avec ta voix, toujours dans son cadre (GabaritBulle.halo).
struct Orbe: View {
    let teinte: Color
    let niveau: CGFloat
    @State private var tour = false

    var body: some View {
        let d = CGFloat(GabaritBulle.orbe)
        let halo = CGFloat(GabaritBulle.halo(niveau: Double(niveau)))
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [teinte.opacity(0.50 + 0.35 * Double(niveau)), teinte.opacity(0)],
                                     center: .center, startRadius: d * 0.30, endRadius: halo / 2))
                .frame(width: halo, height: halo)
            Circle()
                .fill(Color(red: 0.07, green: 0.07, blue: 0.10).opacity(0.72))
                .frame(width: d - 2, height: d - 2)
            Circle()
                .strokeBorder(AngularGradient(colors: irise, center: .center), lineWidth: 3.5)
                .frame(width: d, height: d)
                .rotationEffect(.degrees(tour ? 360 : 0))
            Circle()
                .fill(teinte)
                .frame(width: d * 0.26, height: d * 0.26)
                .scaleEffect(1 + niveau * 0.5)
        }
        .frame(width: CGFloat(GabaritBulle.cadreOrbe), height: CGFloat(GabaritBulle.cadreOrbe))
        .animation(.easeOut(duration: 0.12), value: niveau)
        .onAppear { withAnimation(.linear(duration: 4).repeatForever(autoreverses: false)) { tour = true } }
    }
}

/// Une carte : verre sombre aux coins continus, une icône discrète, le texte à sa taille exacte (ou qui défile,
/// début visible), marges intérieures constantes. Son ombre est celle de sa forme arrondie, jamais un rectangle.
struct VueCarte: View {
    let ligne: LigneBulle
    let etat: String
    let largeurTexte: CGFloat
    let largeurCarte: CGFloat
    /// Rendu hors écran (ImageRenderer, audit) : ni matériau ni défilement (vues d'AppKit qu'il ne dessine pas).
    var pourImage = false

    private var icone: (String, Color) {
        switch ligne.genre {
        case .etat:
            switch etat {
            case "accord": return ("hand.raised.fill", Color(red: 1, green: 0.78, blue: 0.25))
            case "ecoute": return ("waveform", Color(red: 0.25, green: 0.82, blue: 1))
            default: return ("ellipsis", Color(red: 0.75, green: 0.6, blue: 1))
            }
        case .carte(.action): return ("cursorarrow.click.2", Color(red: 1, green: 0.62, blue: 0.35))
        case .carte(.reponse): return ("sparkle", Color(red: 0.75, green: 0.6, blue: 1))
        case .carte(.systeme): return ("info.circle.fill", Color(red: 1, green: 0.82, blue: 0.4))
        }
    }

    private var police: Font {
        let poids: Font.Weight = ligne.semigras ? .semibold : .regular
        return Font.system(size: ligne.taille, weight: poids, design: .rounded)
    }

    /// Le texte : à sa taille exacte, ou qui défile (début visible, fondu en bas, barre à part).
    @ViewBuilder private var texte: some View {
        let g = GabaritBulle.self
        let bloc = ligne.bloc
        if bloc.defile && !pourImage {
            ScrollView(.vertical, showsIndicators: true) {
                // largeur SOUPLE : avec des barres de défilement « classiques » (souris branchée), la zone visible est
                // plus étroite que prévu ; un texte à largeur fixe débordait alors et SwiftUI le centrait, ce qui
                // rognait le début et la fin de chaque ligne (vu dans le rendu d'audit du 23/12).
                Text(ligne.texte)
                    .font(police)
                    .foregroundColor(.white)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(.bottom, 16)                       // la dernière ligne remonte au-dessus du fondu
                    .padding(.trailing, CGFloat(g.barre))       // la barre de défilement ne couvre jamais le texte
            }
            .frame(width: largeurTexte + CGFloat(g.barre), height: CGFloat(bloc.hauteurTexte))
            .mask {
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom).frame(height: 16)
                }
            }
        } else if bloc.defile {
            // rendu hors écran d'un texte qui défile : son début (ce que l'on voit à l'ouverture), coupé en bas
            Text(ligne.texte)
                .font(police)
                .foregroundColor(.white)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: largeurTexte, alignment: .topLeading)
                .frame(height: CGFloat(bloc.hauteurTexte), alignment: .top)
                .clipped()
                .padding(.trailing, CGFloat(g.barre))
        } else {
            // pile la taille du texte (mesurée avec la même police, plus un jeu de 4 points) : rien n'est coupé
            Text(ligne.texte)
                .font(police)
                .foregroundColor(.white)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: largeurTexte, alignment: .topLeading)
                .frame(height: CGFloat(bloc.hauteurTexte), alignment: .center)
        }
    }

    /// Le verre : l'ombre est portée par une forme pleine, sous le matériau : elle suit les coins arrondis.
    @ViewBuilder private var fond: some View {
        let forme = RoundedRectangle(cornerRadius: CGFloat(GabaritBulle.rayon), style: .continuous)
        ZStack {
            forme.fill(Color.black.opacity(0.30))
                .shadow(color: .black.opacity(0.30), radius: CGFloat(GabaritBulle.ombre), x: 0, y: CGFloat(GabaritBulle.ombreY))
            if pourImage {
                forme.fill(Color(red: 0.16, green: 0.16, blue: 0.19).opacity(0.80))
            } else {
                forme.fill(.ultraThinMaterial)
            }
            forme.fill(Color.black.opacity(0.38))
            forme.strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
        }
    }

    var body: some View {
        let g = GabaritBulle.self
        let hauteurLigne = Bulle.hauteurLigne(ligne.taille, semigras: ligne.semigras)
        let hauteurIcone = max(CGFloat(g.icone), min(hauteurLigne + CGFloat(g.jeu), CGFloat(ligne.bloc.hauteurTexte)))
        HStack(alignment: .top, spacing: CGFloat(g.espaceIcone)) {
            Image(systemName: icone.0)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(icone.1)
                .frame(width: CGFloat(g.icone), height: hauteurIcone)
            texte
            if ligne.epingle {
                Image(systemName: "pin.fill")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(.white.opacity(0.45))
                    .frame(width: CGFloat(g.epingle) - CGFloat(g.espaceIcone), height: hauteurIcone)
            }
        }
        .padding(.horizontal, CGFloat(g.interieurH))
        .padding(.vertical, CGFloat(g.interieurV))
        .frame(width: largeurCarte, height: CGFloat(ligne.bloc.hauteur), alignment: .leading)
        .background { fond }
        .environment(\.colorScheme, .dark)
    }
}

struct VueBulle: View {
    @ObservedObject var e: EtatBulle
    var pourImage = false

    var body: some View {
        let im = e.image
        let d = im.disposition
        let cote: HorizontalAlignment = im.aDroite ? .trailing : .leading
        VStack(alignment: cote, spacing: CGFloat(GabaritBulle.espacement)) {
            if d.orbe {            // il t'écoute ou travaille : l'orbe, seule, sans un mot
                Orbe(teinte: teintes[e.etat] ?? .white, niveau: e.niveau)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
            ForEach(im.lignes) { l in
                VueCarte(ligne: l, etat: e.etat, largeurTexte: CGFloat(d.largeurTexte), largeurCarte: CGFloat(d.largeurCarte),
                         pourImage: pourImage)
                    .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.97, anchor: .top)),
                                            removal: .opacity))
            }
        }
        .padding(CGFloat(GabaritBulle.marge))          // marge pour les ombres : jamais rognées par la fenêtre
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: Alignment(horizontal: cote, vertical: .top))
        .onHover { dedans in e.survol = dedans }
        .animation(.spring(response: 0.34, dampingFraction: 0.86), value: im)
    }
}

/// Panneau sans bord qui ne prend jamais le clavier.
final class PanneauBulle: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// La pile se déplace à la souris (glisser) ; double-clic = retour à sa place d'origine.
final class HoteBulle: NSHostingView<VueBulle> {
    var auDoubleClic: (() -> Void)?
    var apresDeplacement: (() -> Void)?
    var auClic: (() -> Void)?
    private var depart = NSPoint.zero
    private var bouge = false
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { auDoubleClic?(); return }
        depart = event.locationInWindow
        bouge = false
    }
    override func mouseDragged(with event: NSEvent) {
        guard let w = window else { return }
        let p = NSEvent.mouseLocation
        bouge = true
        w.setFrameOrigin(NSPoint(x: p.x - depart.x, y: p.y - depart.y))
    }
    override func mouseUp(with event: NSEvent) {
        if event.clickCount < 2 { bouge ? apresDeplacement?() : auClic?() }   // un clic garde la réponse, un second la ferme
    }
}

final class Bulle: NSObject {
    let e = EtatBulle()
    /// Les cartes et l'état (logique testée sous Linux : PileBulle).
    private(set) var pile = PileBulle()
    private var panneau: PanneauBulle!
    private var hote: HoteBulle!
    private var liseré: NSPanel?
    private var fondu: DispatchWorkItem?
    private var reduction: DispatchWorkItem?
    private var minuterie: Timer?
    private var pleinEcranAvant = false
    private var tic = 0
    private var observateurs: [NSObjectProtocol] = []
    private var ancrage: AncrageBulle?
    var niveauMicro: () -> CGFloat = { 0 }
    /// Faux pour `Orso --rendu-ui` : place par défaut, jamais celle mémorisée (rendus reproductibles).
    var memoriserPlace = true

    /// Ce que montre la bulle, lu par le moteur (fil quelconque) : protégé par un verrou.
    private let verrou = NSLock()
    private var _resume = BulleAffichee()
    var resume: BulleAffichee { verrou.withLock { _resume } }

    private func publier() {
        let r = pile.resume
        verrou.withLock { _resume = r }
    }

    /// Le panneau de la bulle (audit visuel).
    var fenetre: NSWindow? { panneau }

    func demarrer() {
        hote = HoteBulle(rootView: VueBulle(e: e))
        hote.sizingOptions = []          // la taille de la fenêtre est la nôtre (calculée), jamais imposée par SwiftUI
        panneau = PanneauBulle(contentRect: NSRect(x: 0, y: 0, width: 200, height: 60),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panneau.isOpaque = false
        panneau.backgroundColor = .clear
        panneau.hasShadow = false        // aucune ombre de fenêtre (rectangulaire) : seules les formes ont la leur
        panneau.level = .statusBar
        panneau.sharingType = .none
        panneau.hidesOnDeactivate = false
        panneau.animationBehavior = .none
        panneau.identifier = NSUserInterfaceItemIdentifier("orso.bulle")
        panneau.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        panneau.contentView = hote
        hote.wantsLayer = true
        hote.layer?.backgroundColor = NSColor.clear.cgColor
        hote.auDoubleClic = { [weak self] in
            UserDefaults.standard.removeObject(forKey: "bulle.ancrage")
            UserDefaults.standard.removeObject(forKey: "bulle.position")      // ancienne clé (avant la 0.92)
            self?.ancrage = nil
            self?.ajuster()
        }
        hote.apresDeplacement = { [weak self] in self?.deplacee() }
        hote.auClic = { [weak self] in
            guard let s = self else { return }
            if s.pile.aDesReponses && !s.pile.gardee {
                s.pile.gardee = true         // premier clic : la réponse reste affichée
                s.ajuster()
            } else {
                s.cacher()                   // second clic (ou rien à garder) : fermée
            }
        }
        MainActor.assumeIsolated {
            // rendu de secours pour les captures d'audit (si macOS refuse de composer la fenêtre)
            CaptureOrso.rendeurs["orso.bulle"] = { [weak self] k in self?.imageVue(echelle: k) }
        }
        minuterie = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            guard let s = self, s.panneau.isVisible else { return }
            s.tic += 1
            if s.tic % 10 == 0 { s.surveillerPleinEcran() }         // deux fois par seconde
            guard s.pile.orbe else { return }
            let n = min(1, s.niveauMicro() * 3)
            if abs(n - s.e.niveau) > 0.02 { s.e.niveau = n }
        }
        let centre = NSWorkspace.shared.notificationCenter
        for nom in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification] {
            observateurs.append(centre.addObserver(forName: nom, object: nil, queue: .main) { [weak self] _ in
                // l'animation du passage en plein écran dure ~0,7 s : on regarde juste après, puis encore un peu plus tard
                for d in [0.2, 0.9] { DispatchQueue.main.asyncAfter(deadline: .now() + d) { self?.surveillerPleinEcran() } }
            })
        }
    }

    /// « Cache la bulle », second clic, passage en plein écran : les cartes s'effacent tout de suite, en fondu.
    func cacher() {
        pile.viderCartes()
        e.survol = false
        ajuster(delai: 0)
    }

    /// Une vidéo ou une appli vient de passer en plein écran : la bulle s'efface (elle ne reste pas sur le film).
    private func surveillerPleinEcran() {
        let plein = Bulle.pleinEcranDevant()
        defer { pleinEcranAvant = plein }
        if plein && !pleinEcranAvant && !pile.cartes.isEmpty { cacher() }
    }

    /// L'appli au premier plan (pas Orso) a une fenêtre de la taille exacte d'un écran : plein écran (vidéo, jeu, appli).
    /// La liste des fenêtres donne leurs dimensions sans autorisation d'enregistrement de l'écran.
    static func pleinEcranDevant() -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              let infos = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return false }
        let ecrans = NSScreen.screens.map(\.frame.size)
        for w in infos {
            guard (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == app.processIdentifier,
                  (w[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  let d = w[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: d as CFDictionary) else { continue }
            if ecrans.contains(where: { abs($0.width - r.width) < 1 && abs($0.height - r.height) < 1 }) { return true }
        }
        return false
    }

    func arreter() {
        observateurs.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observateurs.removeAll()
        minuterie?.invalidate()
        panneau?.orderOut(nil)
        liseré?.orderOut(nil)
    }

    // MARK: messages du moteur

    func recevoir(_ m: [String: Any]) {
        let videAvant = pile.cartes.isEmpty
        let nouvelles = pile.recevoir(m)
        if !nouvelles.isEmpty && videAvant { pleinEcranAvant = Bulle.pleinEcranDevant() }   // réponse demandée en plein écran : montrée
        e.etat = pile.etat
        for c in nouvelles { expirer(c, dans: PileBulle.duree(c)) }
        if m["etat"] is String { montrerLiseré(["agit", "reflechit", "accord"].contains(pile.etat)) }
        ajuster()
    }

    /// Effacement seul : une réponse qui défile, gardée par un clic ou sous la souris reste.
    private func expirer(_ c: CarteBulle, dans duree: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + duree) { [weak self] in
            guard let s = self, s.pile.cartes.contains(where: { $0.id == c.id }) else { return }
            if c.sorte == .reponse || c.sorte == .systeme {
                if s.pile.gardee { return }                                 // gardée par un clic : reste jusqu'au second
                // elle défile (plus longue que sa carte) : pas d'effacement automatique tant que c'est le cas
                if BulleAffichee.duree(caracteres: c.texte.count, defile: s.defile(c)) == nil { return s.expirer(c, dans: 3) }
                // on la lit, souris dessus : un peu plus (2 min au plus, au cas où la sortie de la souris n'arrive jamais)
                if s.e.survol && Date().timeIntervalSince(c.depuis) < 120 { return s.expirer(c, dans: 3) }
            }
            s.pile.retirer(c.id)
            s.ajuster()
        }
    }

    private func defile(_ c: CarteBulle) -> Bool {
        e.image.lignes.first(where: { $0.id == c.id.uuidString })?.bloc.defile ?? false
    }

    // MARK: mesures (mêmes polices que le dessin)

    /// Police arrondie de la bulle, la même que `.system(size:weight:design: .rounded)` de SwiftUI.
    static func police(_ taille: CGFloat, semigras: Bool) -> NSFont {
        let p = NSFont.systemFont(ofSize: taille, weight: semigras ? .semibold : .regular)
        if let d = p.fontDescriptor.withDesign(.rounded), let r = NSFont(descriptor: d, size: taille) { return r }
        return p
    }

    static func hauteurLigne(_ taille: CGFloat, semigras: Bool) -> CGFloat {
        let p = police(taille, semigras: semigras)
        return ceil(p.ascender - p.descender + p.leading)
    }

    /// Hauteur du texte à cette largeur et largeur sur une seule ligne (plus le jeu de GabaritBulle).
    static func mesurer(_ texte: String, taille: CGFloat, semigras: Bool, largeur: CGFloat) -> GabaritBulle.Mesure {
        let attrs: [NSAttributedString.Key: Any] = [.font: police(taille, semigras: semigras)]
        let s = texte as NSString
        let r = s.boundingRect(with: NSSize(width: largeur, height: .greatestFiniteMagnitude),
                               options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attrs)
        let ligne = s.size(withAttributes: attrs)
        return GabaritBulle.Mesure(hauteur: Double(ceil(r.height)) + GabaritBulle.jeu,
                                   largeurLigne: Double(ceil(ligne.width)) + GabaritBulle.jeu)
    }

    // MARK: taille et place

    private func ecranCourant() -> NSScreen? {
        if let a = ancrage {
            let p = NSPoint(x: a.aDroite ? a.x - 1 : a.x + 1, y: a.haut - 1)
            if let s = NSScreen.screens.first(where: { NSInsetRect($0.frame, -12, -12).contains(p) }) { return s }
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private func ancrageCourant() -> AncrageBulle {
        if let a = ancrage { return a }
        if memoriserPlace, let t = UserDefaults.standard.array(forKey: "bulle.ancrage") as? [Double],
           let a = AncrageBulle.depuis(tableau: t) {
            ancrage = a
            return a
        }
        let v = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 875)
        return AncrageBulle.parDefaut(maxX: Double(v.maxX), maxY: Double(v.maxY))     // en haut à droite, comme les notifications
    }

    /// Recalcule d'un bloc ce que la vue dessine (lignes, tailles, coin) : la fenêtre prendra exactement cette taille.
    private func recomposer() {
        let visible = ecranCourant()?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 875)
        let hMax = GabaritBulle.hauteurTexteMax(ecran: Double(visible.height))
        var brutes: [(id: String, genre: LigneBulle.Genre, texte: String)] = []
        if !pile.vivant.isEmpty { brutes.append((id: "etat", genre: .etat, texte: pile.vivant)) }
        for c in pile.cartes { brutes.append((id: c.id.uuidString, genre: .carte(c.sorte), texte: c.texte)) }
        let largeur = brutes.map { GabaritBulle.largeurTexte(caracteres: $0.texte.count) }.max() ?? 0
        let mesures = brutes.map { b in
            Bulle.mesurer(b.texte, taille: LigneBulle.taille(b.genre), semigras: b.genre == .etat, largeur: CGFloat(largeur))
        }
        let epingle = pile.gardee && pile.aDesReponses
        let d = GabaritBulle.disposer(mesures, largeurTexte: largeur, orbe: pile.orbe, hauteurMax: hMax, epingle: epingle)
        var lignes: [LigneBulle] = []
        for (b, bloc) in zip(brutes, d.blocs) {
            let reponse = b.genre == .carte(.reponse) || b.genre == .carte(.systeme)
            lignes.append(LigneBulle(id: b.id, genre: b.genre, texte: b.texte, bloc: bloc, epingle: epingle && reponse))
        }
        let nouvelle = ImageBulle(lignes: lignes, disposition: d, aDroite: ancrageCourant().aDroite)
        if nouvelle != e.image { e.image = nouvelle }
    }

    /// Cadre de la fenêtre pour la pile calculée : le coin d'ancrage ne bouge pas.
    private func cadreCible() -> NSRect {
        let d = e.image.disposition
        let v = ecranCourant()?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 875)
        let c = ancrageCourant().cadre(d.largeur, d.hauteur, ecran: (x: Double(v.minX), y: Double(v.minY), l: Double(v.width), h: Double(v.height)))
        return NSRect(x: c.x, y: c.y, width: c.l, height: c.h).integral
    }

    /// La fenêtre prend la taille de la pile, calculée en même temps que le dessin (jamais en retard d'un tour).
    /// Elle grandit tout de suite et ne rétrécit qu'après l'animation : le contenu n'en déborde jamais.
    /// `delai` : attente avant le fondu quand plus rien n'est affiché (0 : tout de suite).
    private func ajuster(delai: Double = 0.6) {
        fondu?.cancel()
        publier()
        recomposer()
        guard pile.visible else {
            reduction?.cancel()
            let t = DispatchWorkItem { [weak self] in
                guard let s = self, !s.pile.visible else { return }
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.3
                    s.panneau.animator().alphaValue = 0
                }, completionHandler: {
                    if !s.pile.visible { s.panneau.orderOut(nil); s.e.survol = false }
                    s.panneau.alphaValue = 1
                })
            }
            fondu = t
            DispatchQueue.main.asyncAfter(deadline: .now() + delai, execute: t)
            return
        }
        let cible = cadreCible()
        if panneau.isVisible && panneau.alphaValue > 0 {
            let tout = panneau.frame.union(cible).integral
            if panneau.frame.integral != tout { panneau.setFrame(tout, display: true) }
            reduction?.cancel()
            if tout != cible {
                let t = DispatchWorkItem { [weak self] in
                    guard let s = self, s.pile.visible else { return }
                    let c = s.cadreCible()
                    if s.panneau.frame.integral != c { s.panneau.setFrame(c, display: true) }
                }
                reduction = t
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: t)
            }
        } else {
            reduction?.cancel()
            panneau.setFrame(cible, display: true)
            panneau.alphaValue = 0
            panneau.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                panneau.animator().alphaValue = 1
            }
        }
    }

    /// Posée à la main : elle tient désormais par le coin le plus proche du bord (droit ou gauche).
    private func deplacee() {
        let f = panneau.frame
        let v = (NSScreen.screens.first(where: { $0.frame.intersects(f) }) ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? f
        let a = AncrageBulle.depuis(cadre: Double(f.minX), Double(f.minY), Double(f.width), Double(f.height),
                                    ecranMinX: Double(v.minX), ecranMaxX: Double(v.maxX))
        ancrage = a
        if memoriserPlace { UserDefaults.standard.set(a.tableau, forKey: "bulle.ancrage") }
        recomposer()
    }

    // MARK: audit visuel

    /// La pile dessinée hors écran par SwiftUI (ImageRenderer), à la taille de la fenêtre, fond transparent.
    @MainActor func imageVue(echelle: CGFloat) -> CGImage? {
        // machine sans vrai GPU (CI) : ImageRenderer passe par Metal et plante (« Target device architecture is nil »)
        if ProcessInfo.processInfo.environment["ORSO_SANS_GPU"] != nil { return nil }
        guard let p = panneau, p.frame.width > 1, p.frame.height > 1 else { return nil }
        let vue = VueBulle(e: e, pourImage: true).frame(width: p.frame.width, height: p.frame.height)
        let r = ImageRenderer(content: vue)
        r.scale = echelle
        return r.cgImage
    }

    /// Pour `Orso --rendu-ui` : niveau de voix fixé, et place par défaut.
    func reglerPourRendu(niveau: CGFloat) {
        niveauMicro = { niveau / 3 }
        e.niveau = niveau
    }

    /// Hauteur que SwiftUI donne vraiment à ce texte à cette largeur (même police que la carte).
    @MainActor static func hauteurSwiftUI(_ texte: String, taille: CGFloat, semigras: Bool, largeur: CGFloat) -> CGFloat {
        let poids: Font.Weight = semigras ? .semibold : .regular
        let vue = Text(texte)
            .font(Font.system(size: taille, weight: poids, design: .rounded))
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: largeur, alignment: .leading)
        return NSHostingView(rootView: vue).fittingSize.height
    }

    /// Ce qui est dessiné, pour etats.json (Orso --rendu-ui) : tailles calculées et réelles, texte coupé ou non.
    @MainActor func etatRendu() -> [String: Any] {
        let d = e.image.disposition
        let f = panneau?.frame ?? .zero
        var lignes: [[String: Any]] = []
        var tronque = false
        for l in e.image.lignes {
            let mesure = Bulle.mesurer(l.texte, taille: l.taille, semigras: l.semigras, largeur: CGFloat(d.largeurTexte))
            let reelle = Bulle.hauteurSwiftUI(l.texte, taille: l.taille, semigras: l.semigras, largeur: CGFloat(d.largeurTexte))
            let genre: String
            switch l.genre {
            case .etat: genre = "etat"
            case .carte(let s): genre = s.rawValue
            }
            // tronqué = une partie du texte n'est ni visible ni atteignable (sans défilement, plus haut que sa place)
            let coupe = !l.bloc.defile && Double(reelle) > l.bloc.hauteurTexte + 0.5
            tronque = tronque || coupe
            lignes.append([
                "sorte": genre, "caracteres": l.texte.count, "debut": String(l.texte.prefix(40)),
                "hauteur_carte": l.bloc.hauteur, "hauteur_texte_visible": l.bloc.hauteurTexte,
                "hauteur_texte_mesuree": mesure.hauteur, "hauteur_texte_swiftui": Double(reelle),
                "defile": l.bloc.defile, "tronque": coupe,
            ])
        }
        // la fenêtre est plus petite que la pile calculée : quelque chose serait rogné
        let petite = f.width + 0.5 < CGFloat(d.largeur) || f.height + 0.5 < CGFloat(d.hauteur)
        return [
            "fenetre": ["x": Double(f.minX), "y": Double(f.minY), "l": Double(f.width), "h": Double(f.height)],
            "calcule": ["l": d.largeur, "h": d.hauteur],
            "fenetre_trop_petite": petite, "texte_tronque": tronque,
            "orbe": d.orbe, "a_droite": e.image.aDroite, "largeur_carte": d.largeurCarte, "largeur_texte": d.largeurTexte,
            "cartes": lignes, "visible": pile.visible, "etat": pile.etat,
        ]
    }

    // MARK: liseré autour de l'écran quand Orso a la main

    private func montrerLiseré(_ oui: Bool) {
        guard oui else { liseré?.orderOut(nil); return }
        if liseré == nil {
            let ecran = (NSScreen.main ?? NSScreen.screens.first)?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let p = NSPanel(contentRect: ecran, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.ignoresMouseEvents = true
            p.level = .statusBar
            p.sharingType = .none
            p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
            let v = NSView(frame: NSRect(origin: .zero, size: ecran.size))
            v.wantsLayer = true
            v.layer?.borderWidth = 2
            v.layer?.cornerRadius = 10
            v.layer?.shadowOpacity = 1
            v.layer?.shadowRadius = 14
            p.contentView = v
            liseré = p
        }
        let c = NSColor(teintes[e.etat] ?? .orange)
        liseré?.contentView?.layer?.borderColor = c.withAlphaComponent(0.7).cgColor
        liseré?.contentView?.layer?.shadowColor = c.cgColor
        liseré?.orderFrontRegardless()
    }
}
