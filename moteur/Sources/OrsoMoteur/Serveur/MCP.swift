import Foundation

// Serveur MCP minimal (HTTP, JSON-RPC 2.0), réservé à l'agent lancé par Orso (Bearer secret).
// Portage de `mcp()` (app/cerveau.py) : initialize, ping, tools/list, tools/call (réponse en flux
// d'événements avec battement, pour attendre longtemps un accord), notifications (202).

/// Outils encore en cours après l'attente maximale : l'agent rappelle le même outil avec les mêmes
/// arguments et se rebranche sur la même tâche (au lieu d'en relancer une).
actor TachesMCP {
    private var enCours: [String: Task<[Bloc], Error>] = [:]
    func prendre(_ cle: String) -> Task<[Bloc], Error>? { enCours.removeValue(forKey: cle) }
    func garder(_ cle: String, _ t: Task<[Bloc], Error>) { enCours[cle] = t }
    var nombre: Int { enCours.count }
}

extension ServeurOrso {
    func routeMCP(_ q: RequeteHTTP) async -> ReponseHTTP {
        // pas de navigateur (Origin) : seul l'agent lancé par Orso, avec son secret
        guard let secret = moteur.secretMCP, !secret.isEmpty,
              Securite.egaux(Securite.porteur(q.entetes["Authorization"], retirerEspaces: false), secret),
              q.entetes["Origin"] == nil else {
            return .erreur(401)
        }
        guard q.methode == "POST" else { return .erreur(405, entetes: [("Allow", "POST")]) }
        guard let d = q.json else {
            return .json(["jsonrpc": "2.0", "id": .nul, "error": ["code": -32700, "message": "JSON invalide"]], statut: 400)
        }
        guard let id = d["id"] else { return ReponseHTTP(statut: 202) }       // notification : rien à répondre
        let methode = d["method"]?.texte
        let p = d["params"].flatMap { vrai($0) ? $0 : nil } ?? .objet([:])
        @Sendable func rep(_ k: [String: ValeurJSON]) -> ValeurJSON {
            var o: [String: ValeurJSON] = ["jsonrpc": "2.0", "id": id]
            for (a, b) in k { o[a] = b }
            return .objet(o)
        }
        switch methode {
        case "initialize":
            return .json(rep(["result": ["protocolVersion": p["protocolVersion"] ?? "2025-06-18", "capabilities": ["tools": [:]],
                                         "serverInfo": ["name": "mac", "version": "3"]]]))
        case "ping":
            return .json(rep(["result": [:]]))
        case "tools/list":
            let outils = moteur.outilsMCP?.definitions ?? []
            return .json(rep(["result": ["tools": .tableau(outils.map(ServeurOrso.definitionMCP))]]))
        case "tools/call":
            break
        default:
            return .json(rep(["error": ["code": -32601, "message": "méthode inconnue"]]))
        }
        guard let outils = moteur.outilsMCP else {
            return .json(rep(["result": ["content": [["type": "text", "text": "Erreur : outils indisponibles"]], "isError": true]]))
        }
        let nom = p["name"] ?? .nul
        let args = p["arguments"].flatMap { vrai($0) ? $0 : nil } ?? .objet([:])
        let cle = ValeurJSON.tableau([nom, args]).serialiser(trie: true)
        let attente = attenteMCP, battement = battementMCP, taches = mcp, moteur = self.moteur
        // Réponse en flux : un battement toutes les 10 s permet d'attendre un accord longtemps
        var e = EntetesHTTP()
        e["Content-Type"] = "text/event-stream"
        e["Cache-Control"] = "no-store"
        return ReponseHTTP(statut: 200, entetes: e, corps: .flux { sortie in
            let tache: Task<[Bloc], Error>
            if let t = await taches.prendre(cle) {
                tache = t
            } else {
                let nomTexte = nom.texte ?? nom.enTexte, argsJSON = args.serialiser(trie: true)
                tache = Task { try await outils.appeler(nomTexte, argumentsJSON: argsJSON) }
            }
            func message(_ contenu: [ValeurJSON], erreur: Bool) -> Data {
                Data("event: message\ndata: ".utf8) + rep(["result": ["content": .tableau(contenu), "isError": .booleen(erreur)]]).donnees() + Data("\n\n".utf8)
            }
            do {
                let limite = Date().addingTimeInterval(attente)
                while await course(delai: min(battement, attente), { _ = await tache.result; return true }) == nil {
                    try await sortie.ecrire(Data(": attente\n\n".utf8))
                    if Date() > limite {        // la question reste affichée ; l'IA va se rebrancher dessus
                        await taches.garder(cle, tache)
                        try await sortie.ecrire(message([["type": "text", "text": "EN ATTENTE de l'utilisateur. Rappelle ce même outil avec les mêmes arguments."]], erreur: false))
                        return
                    }
                }
                var contenu: [ValeurJSON]
                var erreur = false
                switch await tache.result {
                case .success(let blocs):
                    contenu = blocs.map(ServeurOrso.blocMCP)
                case .failure(let e) where e is CancellationError:
                    contenu = [["type": "text", "text": "Arrêté par l'utilisateur."]]
                    erreur = true
                case .failure(let e):
                    contenu = [["type": "text", "text": .texte("Erreur : \(e)")]]
                    erreur = true
                }
                let code = moteur.codeConsignes
                for t in await moteur.prendreConsignes() {
                    contenu.append(["type": "text", "text": .texte("[UTILISATEUR \(code)] \(t)")])
                }
                try await sortie.ecrire(message(contenu, erreur: erreur))
            } catch {
                tache.cancel()      // l'agent vient d'être arrêté
                throw error
            }
        })
    }

    static func definitionMCP(_ d: DefinitionOutil) -> ValeurJSON {
        let schema = (try? ValeurJSON.analyser(d.schemaJSON)) ?? ["type": "object", "properties": [:], "required": []]
        return ["name": .texte(d.nom), "description": .texte(d.description), "inputSchema": schema]
    }

    static func blocMCP(_ b: Bloc) -> ValeurJSON {
        switch b {
        case .texte(let t): return ["type": "text", "text": .texte(t)]
        case .image(let jpeg): return ["type": "image", "mimeType": "image/jpeg", "data": .texte(jpeg.base64EncodedString())]
        }
    }
}
