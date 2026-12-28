// Fenêtre de bienvenue d'Orso : chaque autorisation passe par la pop-up classique de macOS,
// et chaque étape se coche toute seule dès qu'elle est faite. Aucune page web.
import AppKit
import ApplicationServices
import AVFoundation
import CoreImage
import Speech
import SwiftUI

final class EtatOrso: ObservableObject {
    @Published var micro = false
    @Published var accessibilite = false
    @Published var ecran = false
    @Published var relancer = false
    @Published var moteur = false
    @Published var claudeInstalle = false
    @Published var claudeConnecte = false
    @Published var claudeAvance: String?
    @Published var voix = false
    @Published var voixAvance: String?
    @Published var connexion: String?
    @Published var reseauPret = false
    @Published var souci = ""
    @Published var lien: String?
    @Published var telephones = 0
    /// « Aider à améliorer Orso » : décochée par défaut, crée ou supprime ~/.pilote-mac/remontee_ok (Agent/Remontee.swift).
    @Published var remontee = Remontee.consentie(EtatOrso.dossier)
    static let dossier = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".pilote-mac")
    var minuterie: Timer?
    var voixDemandee = false
    var relancerApp: (() -> Void)?
    var revenir: (() -> Void)?          // ramène la fenêtre devant dès qu'une étape est faite

    var ecranDemande = false
    var reglagesOuvertsLe: Date?       // Réglages Système ouverts par Orso : refermés dès que l'autorisation arrive
    var quandPret: (() -> Void)?       // tout l'essentiel est là : la fenêtre se referme seule
    private var etaitPret = false
    var essentiel: Bool { moteur && micro && accessibilite && claudeConnecte && voix }      // l'écran est un plus

    func demarrer() {
        rafraichir()
        minuterie?.invalidate()
        minuterie = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in self?.rafraichir() }
    }

    func arreter() {
        minuterie?.invalidate()
        minuterie = nil
    }

    static func jeton() -> String? {
        let f = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".pilote-mac/jeton")
        return (try? String(contentsOf: f, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func reglerRemontee(_ oui: Bool) {
        Remontee.reglerConsentement(oui, dossier: EtatOrso.dossier)
        remontee = Remontee.consentie(EtatOrso.dossier)
    }

    func rafraichir() {
        let consenti = Remontee.consentie(EtatOrso.dossier)      // la case du menu a pu changer entre-temps
        if consenti != remontee { remontee = consenti }
        let avant = (micro, accessibilite)
        // la dictée d'Apple n'est demandée que si elle reste sur ce Mac (Apple silicon) ; sinon le micro suffit
        micro = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized && (Ecoute.autorisee || !Ecoute.dicteeLocaleApple)
        accessibilite = AXIsProcessTrusted()
        if (micro && !avant.0) || (accessibilite && !avant.1) { fermerReglages(); revenir?() }
        guard let j = EtatOrso.jeton(), let url = URL(string: "http://127.0.0.1:8765/mac/etat") else { appliquer(nil); return }
        var r = URLRequest(url: url, timeoutInterval: 5)
        r.setValue("Bearer \(j)", forHTTPHeaderField: "Authorization")
        URLSession.shared.dataTask(with: r) { [weak self] data, _, _ in
            let e = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            DispatchQueue.main.async { self?.appliquer(e) }
        }.resume()
    }

    func appliquer(_ e: [String: Any]?) {
        guard let e = e else {
            moteur = false; ecran = false; voix = false; claudeConnecte = false
            return
        }
        moteur = true
        let ecranAvant = ecran
        ecran = e["ecran"] as? Bool ?? false
        if ecran && !ecranAvant { fermerReglages(); revenir?() }
        relancer = e["relancer"] as? Bool ?? false
        claudeInstalle = e["claude_installe"] as? Bool ?? false
        claudeConnecte = e["claude_connecte"] as? Bool ?? false
        claudeAvance = e["claude_avance"] as? String
        voix = e["voix"] as? Bool ?? false
        voixAvance = e["voix_avance"] as? String
        connexion = e["connexion"] as? String
        reseauPret = e["tailscale"] as? Bool ?? false
        souci = e["souci"] as? String ?? ""
        lien = e["lien_iphone"] as? String
        telephones = e["telephones"] as? Int ?? 0
        // la reconnaissance vocale se télécharge seule, dès que le micro est autorisé
        if micro && !voix && voixAvance == nil && !voixDemandee && !moteur {
            voixDemandee = true
            agir("voix")
        }
        let complet = essentiel && ecran
        if complet && !etaitPret { quandPret?() }
        etaitPret = complet
        // macOS n'applique l'autorisation d'écran qu'après une relance : on la fait pour toi
        if relancer && ecran {
            relancer = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.relancerApp?() }
        }
    }

    func agir(_ quoi: String) {
        guard let j = EtatOrso.jeton(), let url = URL(string: "http://127.0.0.1:8765/mac/action") else { return }
        var r = URLRequest(url: url, timeoutInterval: 30)
        r.httpMethod = "POST"
        r.setValue("Bearer \(j)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try? JSONSerialization.data(withJSONObject: ["quoi": quoi])
        URLSession.shared.dataTask(with: r) { [weak self] _, rep, err in
            let ok = err == nil && (rep as? HTTPURLResponse)?.statusCode == 200
            DispatchQueue.main.async {
                if !ok && quoi == "voix" { self?.voixDemandee = false }     // on retentera
                self?.rafraichir()
            }
        }.resume()
    }

    func demanderMicro() {
        let st = AVCaptureDevice.authorizationStatus(for: .audio)
        if st == .authorized && Ecoute.dicteeLocaleApple && !Ecoute.autorisee && SFSpeechRecognizer.authorizationStatus() == .notDetermined {
            Ecoute.demanderAutorisation { _ in self.rafraichir() }
            return
        }
        if st == .denied || st == .restricted || (Ecoute.dicteeLocaleApple && SFSpeechRecognizer.authorizationStatus() == .denied) {     // refusé une fois : macOS ne redemande plus, on ouvre le bon réglage
            let volet = st == .authorized ? "Privacy_SpeechRecognition" : "Privacy_Microphone"
            reglagesOuvertsLe = Date()
            if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(volet)") {
                NSWorkspace.shared.open(u)
            }
            return
        }
        AVCaptureDevice.requestAccess(for: .audio) { _ in
            DispatchQueue.main.async {
                if Ecoute.dicteeLocaleApple { Ecoute.demanderAutorisation { _ in self.rafraichir() } } else { self.rafraichir() }
            }
        }
    }

    /// Referme Réglages Système si c'est Orso qui l'a ouvert (dans le quart d'heure) : tu n'as rien à fermer.
    func fermerReglages() {
        guard let d = reglagesOuvertsLe, Date().timeIntervalSince(d) < 900 else { return }
        reglagesOuvertsLe = nil
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences") {
            app.terminate()
        }
    }

    func demanderAccessibilite() {
        reglagesOuvertsLe = Date()
        let cle = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([cle: true] as CFDictionary)
    }

    func demanderEcran() {
        reglagesOuvertsLe = Date()
        if !ecranDemande {
            ecranDemande = true
            _ = CGRequestScreenCaptureAccess()      // pop-up de macOS
            return
        }
        do {
            // pop-up déjà vue : on ouvre directement le bon réglage
            if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                NSWorkspace.shared.open(u)
            }
        }
    }
}

/// Fond en verre dépoli de macOS derrière la fenêtre.
struct Verre: NSViewRepresentable {
    var materiau: NSVisualEffectView.Material = .hudWindow
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = materiau
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

/// Bouton en capsule dégradée, comme la bulle d'Orso.
struct BoutonOrso: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold, design: .rounded))
            .foregroundColor(.white)
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(Capsule().fill(LinearGradient(colors: [Color(red: 0.45, green: 0.36, blue: 1),
                                                               Color(red: 0.16, green: 0.68, blue: 1)],
                                                      startPoint: .leading, endPoint: .trailing)))
            .shadow(color: Color(red: 0.4, green: 0.4, blue: 1).opacity(0.45), radius: 8, y: 2)
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

struct EtapeInstallation: View {
    let fait: Bool
    let titre: String
    let detail: String
    var bouton: String?
    var action: () -> Void = {}

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                Circle().fill(fait ? Color.green.opacity(0.22) : Color.white.opacity(0.08)).frame(width: 30, height: 30)
                Image(systemName: fait ? "checkmark" : "circle.dotted")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(fait ? .green : .white.opacity(0.55))
            }
            .animation(.spring(response: 0.4, dampingFraction: 0.6), value: fait)
            VStack(alignment: .leading, spacing: 3) {
                Text(titre).font(.system(size: 14, weight: .semibold, design: .rounded)).foregroundColor(.white)
                Text(detail).font(.system(size: 12)).foregroundColor(.white.opacity(0.62))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if !fait, let b = bouton {
                Button(b, action: action).buttonStyle(BoutonOrso())
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(Color.white.opacity(fait ? 0.035 : 0.07))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)))
        .opacity(fait ? 0.75 : 1)
        .animation(.easeInOut(duration: 0.3), value: fait)
    }
}

func codeQR(_ texte: String) -> NSImage? {
    guard let f = CIFilter(name: "CIQRCodeGenerator") else { return nil }
    f.setValue(Data(texte.utf8), forKey: "inputMessage")
    f.setValue("M", forKey: "inputCorrectionLevel")
    guard let img = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
    let rep = NSCIImageRep(ciImage: img)
    let n = NSImage(size: rep.size)
    n.addRepresentation(rep)
    return n
}

struct Bienvenue: View {
    @ObservedObject var etat: EtatOrso
    var fermer: () -> Void

    struct Pas { let titre: String; let detail: String; let bouton: String?; let action: () -> Void }

    /// La seule étape à faire maintenant (les autres n'encombrent pas l'écran).
    var prochaine: Pas? {
        if !etat.micro {
            return Pas(titre: "T'entendre", detail: "Clique « OK » dans la fenêtre de macOS. Ta voix reste sur ce Mac.",
                       bouton: "Autoriser le micro", action: etat.demanderMicro)
        }
        if !etat.accessibilite {
            return Pas(titre: "Agir pour toi",
                       detail: "Active l'interrupteur d'Orso dans la fenêtre de macOS. Elle se referme toute seule ensuite.",
                       bouton: "Autoriser", action: etat.demanderAccessibilite)
        }
        if !etat.claudeConnecte {
            return Pas(titre: "Ton compte Claude",
                       detail: etat.claudeAvance ?? (etat.claudeInstalle ? "Connecte-toi sur la page officielle d'Anthropic."
                                                                        : "J'installe l'outil officiel d'Anthropic, puis tu te connectes."),
                       bouton: etat.claudeAvance == nil ? (etat.claudeInstalle ? "Se connecter" : "Installer") : nil,
                       action: { etat.agir("claude") })
        }
        if !etat.ecran {
            return Pas(titre: "Voir l'écran", detail: etat.relancer ? "Reçu, je me relance…"
                       : "Active l'interrupteur d'Orso : il pourra voir ce qu'il fait. La fenêtre se referme toute seule.",
                       bouton: "Autoriser", action: etat.demanderEcran)
        }
        return nil
    }

    var faites: Int { [etat.micro, etat.accessibilite, etat.claudeConnecte, etat.ecran].filter { $0 }.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(prochaine == nil ? "Orso est prêt" : "Installer Orso")
                        .font(.system(size: 17, weight: .bold, design: .rounded)).foregroundColor(.white)
                    Text(prochaine == nil ? "Apprends ma voix une fois, puis parle-moi naturellement sans répéter mon nom." : "Étape \(min(faites + 1, 4)) sur 4")
                        .font(.system(size: 12)).foregroundColor(.white.opacity(0.6))
                }
                Spacer()
                HStack(spacing: 5) {
                    ForEach(0..<4, id: \.self) { i in
                        Capsule().fill(i < faites ? AnyShapeStyle(LinearGradient(colors: [.purple, .cyan], startPoint: .leading, endPoint: .trailing))
                                                  : AnyShapeStyle(Color.white.opacity(0.15)))
                            .frame(width: i == faites ? 18 : 8, height: 6)
                    }
                }
                .animation(.spring(response: 0.4, dampingFraction: 0.75), value: faites)
            }
            if !etat.moteur {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Je démarre…").foregroundColor(.white.opacity(0.6)) }
            } else if let p = prochaine {
                VStack(alignment: .leading, spacing: 10) {
                    Text(p.titre).font(.system(size: 15, weight: .semibold, design: .rounded)).foregroundColor(.white)
                    Text(p.detail).font(.system(size: 13)).foregroundColor(.white.opacity(0.7))
                        .fixedSize(horizontal: false, vertical: true)
                    if let b = p.bouton {
                        HStack { Spacer(); Button(b, action: p.action).buttonStyle(BoutonOrso()) }
                    }
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.07)))
                .id(p.titre)
                .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                        removal: .move(edge: .leading).combined(with: .opacity)))
            } else if let l = etat.lien, etat.telephones == 0, let img = codeQR(l) {
                HStack(spacing: 14) {
                    Image(nsImage: img).interpolation(.none).resizable().frame(width: 120, height: 120)
                        .padding(8).background(RoundedRectangle(cornerRadius: 12).fill(Color.white))
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Ton iPhone (facultatif)").font(.system(size: 14, weight: .semibold)).foregroundColor(.white)
                        Text("Scanne ce code avec l'appareil photo de l'iPhone pour piloter ce Mac à distance.")
                            .font(.system(size: 12)).foregroundColor(.white.opacity(0.7)).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Toggle(isOn: Binding(get: { etat.remontee }, set: { etat.reglerRemontee($0) })) {
                Text("Aider à améliorer Orso (remontée anonyme des problèmes, aucun texte ni capture)")
                    .font(.system(size: 12)).foregroundColor(.white.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .toggleStyle(.checkbox)
            HStack {
                Spacer()
                Button(prochaine == nil ? "Fermer" : "Plus tard", action: fermer)
                    .buttonStyle(.plain).foregroundColor(.white.opacity(0.55)).font(.system(size: 12))
            }
        }
        .padding(.horizontal, 20).padding(.top, 30).padding(.bottom, 14)
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
        .animation(.spring(response: 0.45, dampingFraction: 0.85), value: prochaine?.titre)
        .background(ZStack {
            Verre()
            LinearGradient(colors: [Color(red: 0.27, green: 0.18, blue: 0.62).opacity(0.30), .clear,
                                    Color(red: 0.05, green: 0.45, blue: 0.7).opacity(0.22)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
    }
}

final class FenetreBienvenue: NSObject, NSWindowDelegate {
    let etat = EtatOrso()
    var fenetre: NSWindow?

    func montrer() {
        if fenetre == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 260),
                             styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            w.title = "Orso"
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
            w.isOpaque = false
            w.backgroundColor = .clear
            w.appearance = NSAppearance(named: .darkAqua)
            w.isReleasedWhenClosed = false
            w.delegate = self
            let h = NSHostingView(rootView: Bienvenue(etat: etat, fermer: { [weak w] in w?.close() }))
            w.contentView = h
            w.setContentSize(h.fittingSize)
            w.level = .floating             // reste visible pendant que les Réglages sont ouverts
            if let ecran = NSScreen.main?.visibleFrame {      // à droite, pour laisser la place aux Réglages
                w.setFrameOrigin(NSPoint(x: ecran.maxX - w.frame.width - 24, y: ecran.maxY - w.frame.height - 24))
            } else {
                w.center()
            }
            fenetre = w
            // tout est autorisé : « Orso est prêt » s'affiche un instant, puis la fenêtre s'efface toute seule
            etat.quandPret = { [weak self] in
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    guard let w = self?.fenetre, w.isVisible else { return }
                    NSAnimationContext.runAnimationGroup({ ctx in
                        ctx.duration = 0.35
                        w.animator().alphaValue = 0
                    }, completionHandler: { w.close(); w.alphaValue = 1 })
                }
            }
            etat.revenir = { [weak self] in
                NSSound(named: "Glass")?.play()
                NSApp.activate(ignoringOtherApps: true)
                self?.fenetre?.makeKeyAndOrderFront(nil)
            }
        }
        etat.demarrer()
        NSApp.activate(ignoringOtherApps: true)
        fenetre?.makeKeyAndOrderFront(nil)
    }

    func windowDidUpdate(_ notification: Notification) {
        if etat.essentiel { fenetre?.level = .normal }      // tout est prêt : elle redevient une fenêtre normale
    }

    func windowWillClose(_ notification: Notification) {
        etat.arreter()
    }
}
