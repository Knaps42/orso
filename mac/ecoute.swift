// Autorisations d'écoute vues par l'app. Le micro lui-même est capté par le moteur, dans l'app
// (moteur/Sources/OrsoMoteur/Mac/MicroMac.swift : traitement vocal d'Apple, 16 kHz, rien ne sort du Mac) ;
// l'ancienne écoute de l'app, qui envoyait le son au moteur Python par /micro_app, n'existe plus.
import AVFoundation
import Foundation
import Speech

enum Ecoute {
    private static let dossier = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".pilote-mac")

    static var autorisee: Bool { SFSpeechRecognizer.authorizationStatus() == .authorized }

    /// La dictée d'Apple ne sert que si on l'a choisie (~/.pilote-mac/ecoute_mode = « apple ») et qu'elle reste sur
    /// le Mac ; sinon on n'a besoin que du micro, et Orso ne demande donc pas cette autorisation.
    static var dicteeLocaleApple: Bool {
        let mode = (try? String(contentsOf: dossier.appendingPathComponent("ecoute_mode"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return mode == "apple" && SFSpeechRecognizer(locale: Locale(identifier: "fr-FR"))?.supportsOnDeviceRecognition == true
    }

    static func demanderAutorisation(_ fini: @escaping (Bool) -> Void) {
        SFSpeechRecognizer.requestAuthorization { st in
            DispatchQueue.main.async { fini(st == .authorized) }
        }
    }
}
