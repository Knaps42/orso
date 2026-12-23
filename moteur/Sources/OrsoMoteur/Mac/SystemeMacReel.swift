#if os(macOS)
import AppKit
import ApplicationServices

/// Le nom `autorisationManquante` est aussi celui d'une méthode de SystemeMac : alias pour l'appeler.
private func autorisationDuMac(_ outil: String) -> String? { autorisationManquante(outil) }

/// L'écran montré à l'iPhone et visé par ses gestes (un seul pour tout Orso). 0 = écran principal.
public final class EcranMontre: @unchecked Sendable {
    public static let partage = EcranMontre()
    private let verrou = NSLock()
    private var index = 0

    /// (identifiant, bornes en points, origine en haut à gauche).
    public func choisi() -> (CGDirectDisplayID, CGRect) {
        let tous = CaptureEcran.ecrans()
        verrou.lock(); defer { verrou.unlock() }
        if index >= tous.count { index = 0 }
        return tous[index]
    }

    public func suivant() {
        let n = max(CaptureEcran.ecrans().count, 1)
        verrou.lock(); index = (index + 1) % n; verrou.unlock()
    }
}

/// Appels système du Mac pour le Pilote (protocole `SystemeMac` d'Agent/Pilote.swift), en réutilisant
/// l'accessibilité, les applis et les événements du pilotage. Aucune commande système libre.
public final class SystemeMacReel: SystemeMac, @unchecked Sendable {
    private let file = DispatchQueue(label: "app.orso.systeme", qos: .userInitiated)
    private let verrou = NSLock()
    private var installees: [String]?

    public init() {}

    private func surFile<T>(_ f: @escaping () -> T) async -> T {
        await withCheckedContinuation { (c: CheckedContinuation<T, Never>) in file.async { c.resume(returning: f()) } }
    }

    public var surMac: Bool { true }

    public func autorisationManquante(outil: String) async -> String? {
        await surFile { autorisationDuMac(outil) }
    }

    public func appliDevant() async -> AppliDevant? {
        await surFile {
            guard let a = appliActive() else { return nil }
            let titre = fenetrePrincipale(a.el).map { AX.nettoyer(AX.texte(AX.lire($0, "AXTitle"))) } ?? ""
            return AppliDevant(nom: a.nom, titre: titre, bundle: a.bundle)
        }
    }

    /// Noms des paquets (« System Settings ») ET noms affichés dans la langue du Mac (« Réglages Système »).
    public func applisInstallees() async -> [String] {
        verrou.lock()
        if let c = installees { verrou.unlock(); return c }
        verrou.unlock()
        let liste: [String] = await surFile {
            var noms = Set(Applis.installees())
            let fm = FileManager.default
            for d in ["/Applications", "/System/Applications", "/System/Applications/Utilities", Applis.maison + "/Applications"] {
                for x in (try? fm.contentsOfDirectory(atPath: d)) ?? [] where x.hasSuffix(".app") {
                    let affiche = fm.displayName(atPath: d + "/" + x)
                    noms.insert(affiche.hasSuffix(".app") ? String(affiche.dropLast(4)) : affiche)
                }
            }
            return noms.sorted()
        }
        verrou.lock(); installees = liste; verrou.unlock()
        return liste
    }

    public func volume(_ v: String) async throws {
        let cmd: String
        if v == "+" || v == "-" { cmd = "set volume output volume ((output volume of (get volume settings)) \(v) 12)" }
        else if let n = Int(v) { cmd = "set volume output volume \(min(max(n, 0), 100))" }
        else { throw ErreurMac.refus("volume : « + », « - » ou un nombre de 0 à 100") }
        let (code, _) = await surFile { Applis.lancer("/usr/bin/osascript", ["-e", cmd], delai: 10) }
        if code != 0 { throw ErreurMac.refus("le volume n'a pas pu être changé") }
    }

    /// play_pause, next, previous (ou media_…, volume_up…) : touche multimédia pour tout le système.
    public func media(_ touche: String) async throws {
        let t = touche.hasPrefix("media_") || touche.hasPrefix("volume_") || touche == "mute" ? touche : "media_" + touche
        guard let code = TOUCHES_MEDIA[t] else { throw ErreurMac.refus("touche multimédia inconnue : \(touche)") }
        await surFile { Evenements.toucheMedia(code) }
    }

    /// Comme cmd+Q : l'appli demande elle-même s'il faut enregistrer. Jamais le Finder ni Orso.
    public func quitter(_ appli: String) async throws {
        let c = simple(appli)
        let ok: Bool = await surFile {
            for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
                let n = simple(app.localizedName ?? ""), bid = app.bundleIdentifier ?? ""
                if !n.isEmpty && (n == c || n.hasPrefix(c)) && bid != "com.apple.finder" && !bid.hasPrefix("app.orso") {
                    return app.terminate()
                }
            }
            return false
        }
        if !ok { throw ErreurMac.refus("\(appli) n'est pas ouvert") }
    }

    public func nomSous(_ p: Point) async -> String {
        await surFile {
            let pt = CGPoint(x: p.x, y: p.y)
            let f = fenetresMac().first { $0.cadre.x <= p.x && p.x < $0.cadre.x + $0.cadre.l && $0.cadre.y <= p.y && p.y < $0.cadre.y + $0.cadre.h }
            return nomSousMac(pt, dans: f.map { AXUIElementCreateApplication($0.pid) })
        }
    }

    public func dialogueOuvert() async -> Bool {
        await surFile { appliActive().map { dialogueMac($0.el) } ?? false }
    }

    public func ecran() async -> Rectangle {
        let b = EcranMontre.partage.choisi().1
        return Rectangle(x: b.minX, y: b.minY, l: b.width, h: b.height)
    }

    public func ecranSuivant() async { EcranMontre.partage.suivant() }

    /// « Éteins-toi » : quitte l'app Orso (proprement, par le fil principal).
    public func eteindreOrso() async {
        await MainActor.run { NSApplication.shared.terminate(nil) }
    }

    /// Audit visuel (Mac/CaptureAudit.swift) : fenêtres d'Orso seules, ou tout l'écran avec elles.
    public func captureAudit(ecranEntier: Bool, dossier: URL) async -> CaptureAudit? {
        if ecranEntier {
            let mots = motsPrives(dossier: dossier)
            return await CaptureOrso.ecranEntier(mots: mots)
        }
        return await CaptureOrso.fenetresOrso()
    }
}
#endif
