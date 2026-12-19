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
    var minuterie: Timer?
    var voixDemandee = false
    var relancerApp: (() -> Void)?
    var revenir: (() -> Void)?          // ramène la fenêtre devant dès qu'une étape est faite

    var ecranDemande = false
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

    func rafraichir() {
        let avant = (micro, accessibilite)
        micro = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized && Ecoute.autorisee
        accessibilite = AXIsProcessTrusted()
        if (micro && !avant.0) || (accessibilite && !avant.1) { revenir?() }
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
        if ecran && !ecranAvant { revenir?() }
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
        if micro && !voix && voixAvance == nil && !voixDemandee {
            voixDemandee = true
            agir("voix")
        }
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
        if st == .authorized && !Ecoute.autorisee && SFSpeechRecognizer.authorizationStatus() == .notDetermined {
            Ecoute.demanderAutorisation { _ in self.rafraichir() }
            return
        }
        if st == .denied || st == .restricted || SFSpeechRecognizer.authorizationStatus() == .denied {     // refusé une fois : macOS ne redemande plus, on ouvre le bon réglage
            let volet = st == .authorized ? "Privacy_SpeechRecognition" : "Privacy_Microphone"
            if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(volet)") {
                NSWorkspace.shared.open(u)
            }
            return
        }
        AVCaptureDevice.requestAccess(for: .audio) { _ in
            DispatchQueue.main.async {
                Ecoute.demanderAutorisation { _ in self.rafraichir() }     // 2e pop-up : la dictée, sur le Mac
            }
        }
    }

    func demanderAccessibilite() {
        let cle = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([cle: true] as CFDictionary)
    }

    func demanderEcran() {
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

struct Etape: View {
    let fait: Bool
    let titre: String
    let detail: String
    var bouton: String?
    var action: () -> Void = {}

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: fait ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 22))
                .foregroundColor(fait ? .green : .secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text(titre).font(.headline)
                Text(detail).font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if !fait, let b = bouton {
                Button(b, action: action).buttonStyle(.borderedProminent).controlSize(.large)
            }
        }
        .padding(.vertical, 6)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Salut, moi c'est Orso.").font(.title2).bold()
                    Text(etat.essentiel ? "Tout est prêt. Dis « Orso, … » et je m'en occupe."
                                        : "Quelques clics et on y va. Chaque étape se coche toute seule.")
                        .foregroundColor(.secondary)
                }
            }
            .padding(.bottom, 14)
            Group {
            if !etat.moteur {
                HStack { ProgressView().controlSize(.small); Text("Je démarre…").foregroundColor(.secondary) }
                    .padding(.bottom, 8)
            }
            Divider()
            Etape(fait: etat.micro, titre: "T'entendre",
                  detail: "Deux petites fenêtres de macOS : clique « Autoriser » (le micro, puis la dictée). Ta voix est transcrite sur ce Mac et n'en sort pas.",
                  bouton: "Autoriser", action: etat.demanderMicro)
            Divider()
            Etape(fait: etat.accessibilite, titre: "Cliquer et taper pour toi",
                  detail: "Les Réglages s'ouvrent à côté : active l'interrupteur d'Orso, c'est tout. Cette fenêtre reste là et se coche toute seule. (Apple impose ce geste à toutes les apps de ce genre.)",
                  bouton: "Autoriser", action: etat.demanderAccessibilite)
            Divider()
            Etape(fait: etat.ecran, titre: "Voir l'écran (pour le suivre en direct sur l'iPhone)",
                  detail: etat.relancer ? "Reçu. Je me relance tout seul…"
                                        : "Même principe : active l'interrupteur d'Orso. Je me relance tout seul ensuite.",
                  bouton: "Autoriser", action: etat.demanderEcran)
            Divider()
            }
            Group {
            Etape(fait: etat.claudeConnecte, titre: "Mon cerveau : ton compte Claude",
                  detail: etat.claudeAvance ?? (etat.claudeInstalle
                      ? "Connecte-toi avec ton propre compte Claude dans la page officielle d'Anthropic."
                      : "J'installe Claude Code, l'outil officiel d'Anthropic, puis tu te connectes avec ton compte."),
                  bouton: etat.claudeAvance == nil ? (etat.claudeInstalle ? "Se connecter" : "Installer") : nil,
                  action: { etat.agir("claude") })
            Divider()
            Etape(fait: etat.voix, titre: "Reconnaissance vocale",
                  detail: etat.voixAvance ?? (etat.micro ? "Téléchargement…" : "Se télécharge toute seule dès que le micro est autorisé (520 Mo, une fois)."))
            Divider()
            if etat.lien != nil || etat.connexion != nil || !etat.souci.isEmpty {
                Etape(fait: etat.telephones > 0, titre: "Ton iPhone (facultatif)",
                      detail: etat.connexion != nil
                          ? "Connecte Orso à ton compte Tailscale, le même que dans l'app Tailscale de l'iPhone."
                          : (etat.lien != nil ? "Scanne ce code avec l'appareil photo de l'iPhone." : etat.souci),
                      bouton: etat.connexion != nil ? "Se connecter" : (etat.lien == nil && etat.souci.contains("HTTPS") ? "Ouvrir le réglage" : nil),
                      action: { etat.agir(etat.connexion != nil ? "tailscale" : "https") })
                if let l = etat.lien, etat.telephones == 0, let img = codeQR(l) {
                    HStack { Spacer(); Image(nsImage: img).interpolation(.none).resizable().frame(width: 170, height: 170); Spacer() }
                        .padding(.bottom, 6)
                }
            }
            }
            Spacer(minLength: 10)
            HStack {
                Text("« Orso, apprends ma voix » : il n'obéira plus qu'à toi.").font(.footnote).foregroundColor(.secondary)
                Spacer()
                Button(etat.essentiel ? "C'est parti" : "Plus tard", action: fermer).keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
    }
}

final class FenetreBienvenue: NSObject, NSWindowDelegate {
    let etat = EtatOrso()
    var fenetre: NSWindow?

    func montrer() {
        if fenetre == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 600),
                             styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.title = "Orso"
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
