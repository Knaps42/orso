// Ce qu'Orso montre à l'écran, dessiné par l'app : de petites cartes qui s'empilent comme des notifications,
// une par information (ce que tu as dit, ce qu'il fait, sa réponse), qui apparaissent puis s'effacent seules.
// Une seule carte « vivante » en haut montre l'état du moment (il écoute, il réfléchit, il attend ton feu vert),
// avec une orbe qui bat au rythme de ta voix. La pile se déplace à la souris (position gardée) ; double-clic = retour.
// Le moteur (dans l'app) lui passe directement les messages de l'ancien voyant.py (VoyantBulle, moteur_swift.swift) :
//   {"etat": "repos|ecoute|reflechit|agit|accord", "texte": "…"}   {"bulle": "…", "qui": "claude|systeme|toi"}
// Rien de tout cela n'apparaît dans les captures d'écran d'Orso : le moteur lit donc ce que montre la bulle
// (`resume`, donné au cerveau à chaque demande) pour qu'Orso ne dise jamais « je ne vois pas de bulle ».
// Une réponse prend la taille de son texte (70 % de la hauteur de l'écran au plus, partagés entre les cartes
// affichées ; au-delà elle défile, fin visible), s'efface seule (4 s + 60 ms par caractère, 45 s au plus) SAUF
// tant qu'elle défile (elle reste jusqu'au clic ou à la demande suivante), disparaît en fondu dès qu'une vidéo
// ou une appli passe en plein écran ou qu'on dit « cache la bulle ». Un clic la garde ; un second clic la ferme.
import AppKit
import QuartzCore
import SwiftUI

enum Sorte { case toi, action, reponse, systeme }

struct Carte: Identifiable, Equatable {
    let id = UUID()
    let sorte: Sorte
    let texte: String
    let depuis = Date()
}

final class EtatBulle: ObservableObject {
    @Published var etat = "repos"
    @Published var vivant = ""             // texte de la carte d'état (vide = carte cachée)
    @Published var cartes: [Carte] = []
    @Published var niveau: CGFloat = 0
    /// Il écoute (conversation ouverte) : seule l'orbe s'affiche, sans texte.
    @Published var orbe = false
    /// Un clic a gardé les réponses à l'écran : elles ne s'effacent plus seules.
    @Published var gardee = false
    /// Hauteur au-delà de laquelle le texte d'une carte SEULE défile (70 % de l'écran, moins la marge).
    @Published var hauteurMax: CGFloat = 520
    /// La souris est sur la bulle : rien ne s'efface pendant qu'on lit.
    var survol = false
    var visible: Bool { orbe || !vivant.isEmpty || !cartes.isEmpty }
    /// Hauteur au-delà de laquelle le texte de CHAQUE carte défile : `hauteurMax` réparti entre toutes les cartes
    /// affichées (carte d'état comprise ; l'orbe seule prend sa place), pour que la pile tienne dans l'écran.
    var hauteurCarte: CGFloat {
        let n = cartes.count + (vivant.isEmpty ? 0 : 1)
        let reserve: Double = orbe && vivant.isEmpty ? 46 : 0          // orbe de 40 points + espacement
        return CGFloat(BulleAffichee.hauteurParCarte(total: Double(hauteurMax), cartes: n, reserve: reserve))
    }
    /// Le texte de cette carte dépasse sa hauteur : elle défile.
    func defile(_ c: Carte) -> Bool {
        VueCarte<EmptyView>.hauteur(c.texte, taille: c.sorte == .reponse ? 14 : 13, semigras: false,
                                    largeur: VueCarte<EmptyView>.largeur(c.texte)) > hauteurCarte
    }
}

private let teintes: [String: Color] = [
    "repos": Color(red: 0.55, green: 0.55, blue: 1), "ecoute": Color(red: 0.25, green: 0.82, blue: 1),
    "reflechit": Color(red: 0.70, green: 0.48, blue: 1), "agit": Color(red: 1, green: 0.58, blue: 0.30),
    "accord": Color(red: 1, green: 0.78, blue: 0.25),
]

private let irise: [Color] = [.orange, .pink, .purple, .blue, .cyan, .orange]

/// Orbe irisée (comme le logo) : elle tourne doucement, et grossit avec ta voix.
struct Orbe: View {
    let teinte: Color
    let niveau: CGFloat
    @State private var tour = false
    var body: some View {
        ZStack {
            Circle()
                .fill(AngularGradient(colors: irise, center: .center))
                .blur(radius: 6)
                .opacity(0.55 + Double(niveau) * 0.45)
                .scaleEffect(0.9 + niveau * 0.6)
            Circle()
                .strokeBorder(AngularGradient(colors: irise, center: .center), lineWidth: 3)
                .rotationEffect(.degrees(tour ? 360 : 0))
            Circle().fill(teinte.opacity(0.9)).frame(width: 6, height: 6)
        }
        .frame(width: 22, height: 22)
        .animation(.easeOut(duration: 0.12), value: niveau)
        .onAppear { withAnimation(.linear(duration: 4).repeatForever(autoreverses: false)) { tour = true } }
    }
}

/// Une carte : verre sombre, coins continus, une icône discrète et une ou plusieurs lignes de texte.
struct VueCarte<Icone: View>: View {
    let icone: Icone
    let texte: String
    var taille: CGFloat = 13
    var poids: Font.Weight = .regular
    var couleur: Color = .white
    var hauteurMax: CGFloat = 520
    var gardee = false

    /// Largeur adaptée au texte : étroite pour une phrase, plus large pour une longue réponse (moins de lignes).
    static func largeur(_ texte: String) -> CGFloat {
        switch texte.count {
        case ..<160: return 380
        case ..<600: return 440
        default: return 520
        }
    }

    /// Hauteur réelle du texte à cette largeur (même police que l'affichage), pour savoir s'il faut défiler.
    static func hauteur(_ texte: String, taille: CGFloat, semigras: Bool, largeur: CGFloat) -> CGFloat {
        var police = NSFont.systemFont(ofSize: taille, weight: semigras ? .semibold : .regular)
        if let d = police.fontDescriptor.withDesign(.rounded), let p = NSFont(descriptor: d, size: taille) { police = p }
        let r = (texte as NSString).boundingRect(with: NSSize(width: largeur, height: .greatestFiniteMagnitude),
                                                 options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                 attributes: [.font: police])
        return ceil(r.height) + 4
    }

    var body: some View {
        let largeur = VueCarte.largeur(texte)
        let defile = VueCarte.hauteur(texte, taille: taille, semigras: poids == .semibold, largeur: largeur) > hauteurMax
        HStack(alignment: defile ? .top : .center, spacing: 10) {
            icone.frame(width: 22, height: 22)
            if defile {
                // plus haut que 70 % de l'écran : tout le texte, qui défile, la fin visible
                ScrollViewReader { lecteur in
                    ScrollView(.vertical, showsIndicators: true) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(texte)
                                .font(.system(size: taille, weight: poids, design: .rounded))
                                .foregroundColor(couleur)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(width: largeur, alignment: .leading)
                                .textSelection(.enabled)
                            Color.clear.frame(width: 1, height: 1).id("fin")
                        }
                    }
                    .frame(width: largeur + 8, height: hauteurMax)
                    .onAppear { DispatchQueue.main.async { lecteur.scrollTo("fin", anchor: .bottom) } }
                    .onChange(of: texte) { _ in DispatchQueue.main.async { lecteur.scrollTo("fin", anchor: .bottom) } }
                }
            } else {
                // pile la taille du texte : rien n'est coupé
                Text(texte)
                    .font(.system(size: taille, weight: poids, design: .rounded))
                    .foregroundColor(couleur)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: largeur, alignment: .leading)
            }
            if gardee {
                Image(systemName: "pin.fill").font(.system(size: 9, weight: .semibold)).foregroundColor(.white.opacity(0.45))
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.black.opacity(0.35)))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 1))
                .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
        )
        .environment(\.colorScheme, .dark)
    }
}

struct IconeCarte: View {
    let sorte: Sorte
    var body: some View {
        let nom: String
        let teinte: Color
        switch sorte {
        case .toi: nom = "person.wave.2.fill"; teinte = .white.opacity(0.7)
        case .action: nom = "cursorarrow.click.2"; teinte = Color(red: 1, green: 0.62, blue: 0.35)
        case .reponse: nom = "sparkle"; teinte = Color(red: 0.75, green: 0.6, blue: 1)
        case .systeme: nom = "info.circle.fill"; teinte = Color(red: 1, green: 0.82, blue: 0.4)
        }
        return Image(systemName: nom).font(.system(size: 13, weight: .semibold)).foregroundColor(teinte)
    }
}

struct VueBulle: View {
    @ObservedObject var e: EtatBulle

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if e.orbe && e.vivant.isEmpty {       // il t'écoute : l'orbe seule, sans un mot
                Orbe(teinte: teintes[e.etat] ?? .white, niveau: e.niveau)
                    .scaleEffect(1.6)
                    .frame(width: 40, height: 40)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
            if !e.vivant.isEmpty {
                VueCarte(icone: Orbe(teinte: teintes[e.etat] ?? .white, niveau: e.niveau), texte: e.vivant,
                         poids: .semibold, hauteurMax: e.hauteurCarte)
                    .transition(.asymmetric(insertion: .scale(scale: 0.9).combined(with: .opacity), removal: .opacity))
            }
            ForEach(e.cartes) { c in
                VueCarte(icone: IconeCarte(sorte: c.sorte), texte: c.texte,
                         taille: c.sorte == .reponse ? 14 : 13,
                         couleur: c.sorte == .toi ? .white.opacity(0.75) : .white,
                         hauteurMax: e.hauteurCarte,
                         gardee: e.gardee && (c.sorte == .reponse || c.sorte == .systeme))
                    .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity),
                                            removal: .opacity.combined(with: .scale(scale: 0.95))))
            }
        }
        .padding(14)          // marge pour les ombres
        .fixedSize(horizontal: true, vertical: true)
        .onHover { dedans in e.survol = dedans }
        .animation(.spring(response: 0.38, dampingFraction: 0.82), value: e.cartes)
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: e.vivant)
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: e.orbe)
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
    /// La vue SwiftUI a changé de taille (texte plus long, carte ajoutée ou retirée) : la fenêtre suit.
    var auChangementDeTaille: (() -> Void)?
    private var depart = NSPoint.zero
    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        auChangementDeTaille?()
    }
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
    private var panneau: PanneauBulle!
    private var hote: HoteBulle!
    private var liseré: NSPanel?
    private var fondu: DispatchWorkItem?
    private var minuterie: Timer?
    private var derniere = ""
    private var ajustementPrevu = false
    private var pleinEcranAvant = false
    private var tic = 0
    private var observateurs: [NSObjectProtocol] = []
    var niveauMicro: () -> CGFloat = { 0 }

    /// Ce que montre la bulle, lu par le moteur (fil quelconque) : protégé par un verrou.
    private let verrou = NSLock()
    private var _resume = BulleAffichee()
    var resume: BulleAffichee { verrou.withLock { _resume } }

    private func publier() {
        let r = BulleAffichee(textes: e.cartes.map { ($0.sorte == .toi ? "ta phrase : " : "") + $0.texte },
                              depuis: e.cartes.map(\.depuis).min(), gardee: e.gardee)
        verrou.withLock { _resume = r }
    }

    func demarrer() {
        hote = HoteBulle(rootView: VueBulle(e: e))
        panneau = PanneauBulle(contentRect: NSRect(x: 0, y: 0, width: 200, height: 60),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panneau.isOpaque = false
        panneau.backgroundColor = .clear
        panneau.hasShadow = false
        panneau.level = .statusBar
        panneau.sharingType = .none
        panneau.hidesOnDeactivate = false
        panneau.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        panneau.contentView = hote
        hote.auDoubleClic = { [weak self] in
            UserDefaults.standard.removeObject(forKey: "bulle.position")
            self?.ajuster(replacer: true)
        }
        hote.apresDeplacement = { [weak self] in self?.deplacee() }
        hote.auClic = { [weak self] in
            guard let s = self else { return }
            let reponses = s.e.cartes.contains { $0.sorte == .reponse || $0.sorte == .systeme }
            if reponses && !s.e.gardee {
                s.e.gardee = true            // premier clic : la réponse reste affichée
                s.publier()
            } else {
                s.cacher()                   // second clic (ou rien à garder) : fermée
            }
        }
        hote.auChangementDeTaille = { [weak self] in self?.ajusterBientot() }
        minuterie = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            guard let s = self, s.panneau.isVisible else { return }
            s.tic += 1
            if s.tic % 10 == 0 { s.surveillerPleinEcran() }         // deux fois par seconde
            guard s.e.orbe || !s.e.vivant.isEmpty else { return }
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
        e.cartes.removeAll()
        e.gardee = false
        e.survol = false
        derniere = ""
        ajuster(delai: 0)
    }

    /// Une vidéo ou une appli vient de passer en plein écran : la bulle s'efface (elle ne reste pas sur le film).
    private func surveillerPleinEcran() {
        let plein = Bulle.pleinEcranDevant()
        defer { pleinEcranAvant = plein }
        if plein && !pleinEcranAvant && !e.cartes.isEmpty { cacher() }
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

    /// Même nettoyage que le moteur (il reconnaît ainsi les réponses de chaque cerveau dans `resume`).
    private static func propre(_ t: String) -> String { BulleAffichee.propre(t) }

    func recevoir(_ m: [String: Any]) {
        if let etat = m["etat"] as? String {
            let nouvel = teintes[etat] != nil ? etat : "repos"
            let texte = Bulle.propre((m["texte"] as? String) ?? "")
            let sorte = (m["sorte"] as? String) ?? ""
            e.etat = nouvel
            switch nouvel {
            case "repos":
                e.vivant = ""
                e.orbe = false
            case "ecoute":
                // il t'écoute : l'orbe seule (pas de « J'écoute » écrit)
                e.vivant = ""
                e.orbe = true
            case "reflechit":
                // ta phrase devient une carte à part ; l'orbe (violette) montre qu'il travaille
                e.orbe = true
                if sorte == "toi" && !texte.isEmpty { ajouter(.toi, texte) }
                e.vivant = sorte == "pense" && !texte.isEmpty ? texte : ""
            case "agit":
                e.orbe = true
                e.vivant = ""
                if !texte.isEmpty { ajouter(.action, texte) }
            case "accord":
                e.orbe = true
                e.vivant = texte.isEmpty ? "J'attends ton feu vert" : texte
            default:
                break
            }
            montrerLiseré(nouvel == "agit" || nouvel == "reflechit" || nouvel == "accord")
        }
        if let texte = m["bulle"] as? String {
            let t = Bulle.propre(texte)
            let qui = (m["qui"] as? String) ?? "claude"
            if !t.isEmpty { ajouter(qui == "systeme" ? .systeme : qui == "toi" ? .toi : .reponse, t) }
        }
        ajuster()
    }

    /// Une carte par information : ta phrase (brève), ce qu'il fait (une seule carte, mise à jour sur place),
    /// sa réponse (en entier, effacée seule après un temps proportionnel à sa longueur, sauf si un clic la garde).
    private func ajouter(_ sorte: Sorte, _ texte: String) {
        guard texte != derniere else { return }         // pas deux fois la même carte d'affilée
        derniere = texte
        if sorte == .toi {                              // nouvelle demande : on range
            e.cartes.removeAll { $0.sorte == .reponse || $0.sorte == .systeme }
            e.gardee = false
        }
        if sorte == .action { e.cartes.removeAll { $0.sorte == .action } }                       // action remplacée sur place
        if e.cartes.isEmpty { pleinEcranAvant = Bulle.pleinEcranDevant() }   // réponse demandée en plein écran : montrée
        let c = Carte(sorte: sorte, texte: texte)
        e.cartes.append(c)
        if e.cartes.count > 3 { e.cartes.removeFirst(e.cartes.count - 3) }
        let duree: Double
        switch sorte {
        case .toi: duree = 4
        case .action: duree = 6
        case .systeme, .reponse: duree = BulleAffichee.duree(caracteres: texte.count)    // 4 s + 60 ms/caractère, 45 s au plus
        }
        expirer(c, dans: duree)
    }

    private func expirer(_ c: Carte, dans duree: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + duree) { [weak self] in
            guard let s = self, s.e.cartes.contains(where: { $0.id == c.id }) else { return }
            if c.sorte == .reponse || c.sorte == .systeme {
                if s.e.gardee { return }                                    // gardée par un clic : reste jusqu'au second
                // elle défile (plus longue que sa carte) : pas d'effacement automatique tant que c'est le cas
                if BulleAffichee.duree(caracteres: c.texte.count, defile: s.e.defile(c)) == nil { return s.expirer(c, dans: 3) }
                // on la lit, souris dessus : un peu plus (2 min au plus, au cas où la sortie de la souris n'arrive jamais)
                if s.e.survol && Date().timeIntervalSince(c.depuis) < 120 { return s.expirer(c, dans: 3) }
            }
            s.e.cartes.removeAll { $0.id == c.id }
            if s.derniere == c.texte { s.derniere = "" }
            s.ajuster()
        }
    }

    // MARK: taille et place

    /// La vue a changé de taille : la fenêtre suit, une fois par tour de boucle (plusieurs changements regroupés).
    private func ajusterBientot() {
        guard !ajustementPrevu else { return }
        ajustementPrevu = true
        DispatchQueue.main.async { [weak self] in
            guard let s = self else { return }
            s.ajustementPrevu = false
            if s.e.visible { s.ajuster() }
        }
    }

    /// La fenêtre prend la taille de la pile ; son coin haut-gauche reste où tu l'as mis.
    /// `delai` : attente avant le fondu quand plus rien n'est affiché (0 : tout de suite).
    private func ajuster(replacer: Bool = false, delai: Double = 0.6) {
        fondu?.cancel()
        publier()
        let ecranVisible = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        let hMax = max(160, (ecranVisible.height * 0.70).rounded(.down) - 46)       // 70 % de l'écran, moins marges et padding
        if abs(e.hauteurMax - hMax) > 1 { e.hauteurMax = hMax }
        if !e.visible {
            let t = DispatchWorkItem { [weak self] in
                guard let s = self, !s.e.visible else { return }
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.3
                    s.panneau.animator().alphaValue = 0
                }, completionHandler: {
                    if !s.e.visible { s.panneau.orderOut(nil); s.e.survol = false }
                    s.panneau.alphaValue = 1
                })
            }
            fondu = t
            DispatchQueue.main.asyncAfter(deadline: .now() + delai, execute: t)
            return
        }
        // après la mise à jour de SwiftUI (sinon fittingSize donne encore l'ancienne taille et le texte est coupé) ;
        // le changement de taille qui suit est rattrapé par `auChangementDeTaille`
        DispatchQueue.main.async { [self] in
            guard e.visible else { return }
            hote.layoutSubtreeIfNeeded()
            let taille = hote.fittingSize
            let ecran = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
            let haut: NSPoint
            if !replacer, panneau.isVisible {
                haut = NSPoint(x: panneau.frame.minX, y: panneau.frame.maxY)
            } else if let p = UserDefaults.standard.array(forKey: "bulle.position") as? [Double], p.count == 2 {
                haut = NSPoint(x: p[0], y: p[1])
            } else {
                haut = NSPoint(x: ecran.maxX - taille.width - 8, y: ecran.maxY - 4)     // en haut à droite, comme les notifications
            }
            let h = min(taille.height, ecran.height)
            var cadre = NSRect(x: haut.x, y: haut.y - h, width: min(taille.width, ecran.width), height: h)
            cadre.origin.x = min(max(cadre.minX, ecran.minX), ecran.maxX - cadre.width)
            cadre.origin.y = min(max(cadre.minY, ecran.minY), ecran.maxY - cadre.height)
            if panneau.frame.integral != cadre.integral { panneau.setFrame(cadre, display: true) }
            if !panneau.isVisible {
                panneau.alphaValue = 0
                panneau.orderFrontRegardless()
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.22
                    panneau.animator().alphaValue = 1
                }
            }
        }
    }

    private func deplacee() {
        UserDefaults.standard.set([Double(panneau.frame.minX), Double(panneau.frame.maxY)], forKey: "bulle.position")
    }

    // MARK: liseré autour de l'écran quand Orso a la main

    private func montrerLiseré(_ oui: Bool) {
        guard oui else { liseré?.orderOut(nil); return }
        if liseré == nil {
            let ecran = (NSScreen.main ?? NSScreen.screens[0]).frame
            let p = NSPanel(contentRect: ecran, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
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
