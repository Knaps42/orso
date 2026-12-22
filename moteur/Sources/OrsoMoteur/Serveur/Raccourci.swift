import Foundation

/// Raccourci iPhone « Orso » tout prêt : demande « Oui ? », envoie la phrase à /siri?voix=1 avec le
/// jeton, lit la clé « dire » et l'affiche (Siri la lit). Portage à l'identique de `fabriquer_raccourci`.
public enum Raccourci {
    /// Liste de propriétés du raccourci (non signée).
    public static func dictionnaire(adresse: String, jeton: String, uuids: [String]? = nil) -> [String: Any] {
        let u = uuids ?? (0..<3).map { _ in UUID().uuidString.uppercased() }
        let (u1, u2, u3) = (u[0], u[1], u[2])

        func jetonTexte(_ uid: String, _ nom: String) -> [String: Any] {
            ["Value": ["string": "\u{FFFC}", "attachmentsByRange": ["{0, 1}": ["OutputUUID": uid, "Type": "ActionOutput", "OutputName": nom]]],
             "WFSerializationType": "WFTextTokenString"]
        }
        func texte(_ t: String) -> [String: Any] {
            ["Value": ["string": t, "attachmentsByRange": [String: Any]()], "WFSerializationType": "WFTextTokenString"]
        }
        func champ(_ cle: String, _ valeur: [String: Any]) -> [String: Any] {
            ["WFItemType": 0, "WFKey": texte(cle), "WFValue": valeur]
        }
        var base = adresse
        while base.hasSuffix("/") { base.removeLast() }
        let actions: [[String: Any]] = [
            ["WFWorkflowActionIdentifier": "is.workflow.actions.ask",
             "WFWorkflowActionParameters": ["UUID": u1, "WFAskActionPrompt": "Oui ?", "WFInputType": "Text"]],
            ["WFWorkflowActionIdentifier": "is.workflow.actions.downloadurl",
             "WFWorkflowActionParameters": [
                "UUID": u2, "WFURL": base + "/siri?voix=1", "WFHTTPMethod": "POST", "ShowHeaders": true,
                "WFHTTPBodyType": "JSON",
                "WFHTTPHeaders": ["Value": ["WFDictionaryFieldValueItems": [champ("Authorization", texte("Bearer " + jeton))]],
                                  "WFSerializationType": "WFDictionaryFieldValue"],
                "WFJSONValues": ["Value": ["WFDictionaryFieldValueItems": [champ("texte", jetonTexte(u1, "Texte demandé"))]],
                                 "WFSerializationType": "WFDictionaryFieldValue"]] as [String: Any]],
            ["WFWorkflowActionIdentifier": "is.workflow.actions.getvalueforkey",
             "WFWorkflowActionParameters": ["UUID": u3, "WFDictionaryKey": "dire", "WFInput": [
                "Value": ["OutputUUID": u2, "Type": "ActionOutput", "OutputName": "Contenu de l'URL"],
                "WFSerializationType": "WFTextTokenAttachment"]] as [String: Any]],
            ["WFWorkflowActionIdentifier": "is.workflow.actions.showresult",
             "WFWorkflowActionParameters": ["Text": jetonTexte(u3, "Valeur du dictionnaire")]],
        ]
        return ["WFWorkflowClientVersion": "2302.0.4", "WFWorkflowMinimumClientVersion": 900,
                "WFWorkflowMinimumClientVersionString": "900", "WFWorkflowHasShortcutInputVariables": false,
                "WFWorkflowIcon": ["WFWorkflowIconStartColor": 463140863, "WFWorkflowIconGlyphNumber": 59511],
                "WFWorkflowImportQuestions": [Any](), "WFWorkflowInputContentItemClasses": [Any](), "WFWorkflowTypes": [Any](),
                "WFWorkflowOutputContentItemClasses": [Any](), "WFQuickActionSurfaces": [Any](), "WFWorkflowActions": actions]
    }

    /// Liste de propriétés binaire (comme `plistlib.dumps(…, fmt=FMT_BINARY)`).
    public static func plist(adresse: String, jeton: String, uuids: [String]? = nil) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: dictionnaire(adresse: adresse, jeton: jeton, uuids: uuids),
                                           format: .binary, options: 0)
    }

    /// Raccourci signé par le Mac (outil `shortcuts` d'Apple, il faut être connecté à iCloud) ; nil si la signature échoue.
    public static func fabriquer(adresse: String, jeton: String) -> Data? {
        #if os(macOS)
        guard let brut = try? plist(adresse: adresse, jeton: jeton) else { return nil }
        let dossier = FileManager.default.temporaryDirectory.appendingPathComponent("orso-raccourci-" + UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: dossier, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            return nil
        }
        defer { try? FileManager.default.removeItem(at: dossier) }      // le fichier contient le jeton
        let entree = dossier.appendingPathComponent("Orso.shortcut"), sortie = dossier.appendingPathComponent("Orso-signe.shortcut")
        guard (try? brut.write(to: entree, options: .atomic)) != nil else { return nil }
        for mode in ["anyone", "people-who-know-me"] {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
            p.arguments = ["sign", "--mode", mode, "--input", entree.path, "--output", sortie.path]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice       // rien au journal : la sortie peut contenir des chemins
            do {
                try p.run()
            } catch {
                continue
            }
            let fin = Date().addingTimeInterval(90)
            while p.isRunning && Date() < fin { Thread.sleep(forTimeInterval: 0.1) }
            if p.isRunning { p.terminate(); continue }
            if p.terminationStatus == 0, let d = try? Data(contentsOf: sortie), !d.isEmpty { return d }
        }
        return nil
        #else
        return nil
        #endif
    }
}
