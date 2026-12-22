import Foundation

private func dataURL(_ d: Data) -> String { "data:image/jpeg;base64," + d.base64EncodedString() }

private func texteDesBlocs(_ blocs: [Bloc]) -> String {
    blocs.compactMap { if case .texte(let t) = $0 { return t }; return nil }.joined(separator: "\n")
}
private func imagesDesBlocs(_ blocs: [Bloc]) -> [Data] {
    blocs.compactMap { if case .image(let d) = $0 { return d }; return nil }
}

private func entetesJSON(_ autres: [String: String] = [:]) -> [String: String] {
    var e = ["Content-Type": "application/json", "Accept": "text/event-stream, application/json"]
    autres.forEach { e[$0] = $1 }
    return e
}

// MARK: - compatible OpenAI (chat completions, tools / tool_calls, SSE)

/// OpenAI, Mistral, xAI Grok, DeepSeek, Groq, OpenRouter, Ollama, LM Studio, llama.cpp.
struct FormatOpenAI: FormatAPI {
    func messages(_ systeme: String, _ h: [MessageNeutre]) -> [JSON] {
        var m: [JSON] = systeme.isEmpty ? [] : [["role": "system", "content": .texte(systeme)]]
        for msg in h {
            switch msg.role {
            case .assistant:
                var o: [String: JSON] = ["role": "assistant"]
                let t = msg.parties.compactMap { if case .texte(let s) = $0 { return s }; return nil }.joined()
                o["content"] = t.isEmpty ? .null : .texte(t)
                let appels: [JSON] = msg.parties.compactMap {
                    guard case .appel(let id, let nom, let args) = $0 else { return nil }
                    return ["id": .texte(id), "type": "function", "function": ["name": .texte(nom), "arguments": .texte(args.isEmpty ? "{}" : args)]]
                }
                if !appels.isEmpty { o["tool_calls"] = .tableau(appels) }
                m.append(.objet(o))
            case .utilisateur:
                var contenu: [JSON] = []
                var imagesOutils: [JSON] = []
                for p in msg.parties {
                    switch p {
                    case .resultat(let id, let nom, let blocs, _):
                        let t = texteDesBlocs(blocs)
                        m.append(["role": "tool", "tool_call_id": .texte(id), "content": .texte(t.isEmpty ? "(rien)" : t)])
                        for d in imagesDesBlocs(blocs) {
                            imagesOutils.append(["type": "text", "text": .texte("Image renvoyée par l'outil \(nom) :")])
                            imagesOutils.append(["type": "image_url", "image_url": ["url": .texte(dataURL(d))]])
                        }
                    case .texte(let t): contenu.append(["type": "text", "text": .texte(t)])
                    case .image(let d): contenu.append(["type": "image_url", "image_url": ["url": .texte(dataURL(d))]])
                    case .appel: break
                    }
                }
                contenu = imagesOutils + contenu
                if contenu.isEmpty { continue }
                // texte seul : chaîne simple (certains serveurs locaux n'acceptent pas les tableaux)
                if contenu.allSatisfy({ $0["type"]?.chaine == "text" }) {
                    m.append(["role": "user", "content": .texte(contenu.compactMap { $0["text"]?.chaine }.joined(separator: "\n"))])
                } else {
                    m.append(["role": "user", "content": .tableau(contenu)])
                }
            }
        }
        return m
    }

    func requete(_ p: ProfilAPI, systeme: String, historique: [MessageNeutre], outils: [DefinitionOutil], cle: String?) throws -> RequeteAPI {
        var corps: [String: JSON] = ["model": .texte(p.modele), "messages": .tableau(messages(systeme, historique)), "stream": true]
        if p.usageDansFlux { corps["stream_options"] = ["include_usage": true] }
        if !outils.isEmpty {
            corps["tools"] = .tableau(outils.map {
                ["type": "function", "function": ["name": .texte($0.nom), "description": .texte($0.description), "parameters": schema($0)]]
            })
        }
        var e = entetesJSON()
        if let k = cle { e["Authorization"] = "Bearer " + k }
        return RequeteAPI(url: p.base.appendingPathComponent("chat/completions"), entetes: e, corps: JSON.objet(corps).donnees)
    }

    func lire(_ flux: FluxHTTP) async throws -> ReponseModele {
        var r = ReponseModele()
        var appels: [Int: (id: String, nom: String, args: String)] = [:]
        var horsSSE = ""
        func traiter(_ j: JSON) throws {
            if let e = j["error"] { throw ErreurCerveau(.fournisseur, "Erreur du fournisseur : " + (e["message"]?.chaine ?? e.chaine ?? "inconnue")) }
            if let u = j["usage"], u != .null {
                r.entree = u["prompt_tokens"]?.entier ?? r.entree
                r.sortie = u["completion_tokens"]?.entier ?? r.sortie
            }
            guard let c = j["choices"]?[0] else { return }
            let d = c["delta"] ?? c["message"]           // flux, ou réponse d'un bloc si le serveur ignore stream
            if let t = d?["content"]?.chaine { r.texte += t }
            for (n, tc) in (d?["tool_calls"]?.liste ?? []).enumerated() {
                let i = tc["index"]?.entier ?? n
                var a = appels[i] ?? ("", "", "")
                if let id = tc["id"]?.chaine, !id.isEmpty { a.id = id }
                if let nom = tc["function"]?["name"]?.chaine { a.nom += nom }
                if let args = tc["function"]?["arguments"]?.chaine { a.args += args }
                appels[i] = a
            }
        }
        for try await l in flux.lignes {
            if l.hasPrefix("data:") {
                let d = l.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if d == "[DONE]" { break }
                if let j = try? JSON.lire(d) { try traiter(j) }
            } else if !l.hasPrefix(":") && !l.hasPrefix("event:") {
                horsSSE += l
            }
        }
        if r.texte.isEmpty && appels.isEmpty, !horsSSE.isEmpty, let j = try? JSON.lire(horsSSE) { try traiter(j) }
        r.appels = appels.keys.sorted().map { i in
            let a = appels[i]!
            return AppelModele(id: a.id.isEmpty ? "appel_\(i)" : a.id, nom: a.nom, arguments: a.args)
        }
        return r
    }
}

// MARK: - Anthropic Messages API (tool_use / tool_result, SSE)

struct FormatAnthropic: FormatAPI {
    static let VERSION = "2023-06-01"

    func messages(_ h: [MessageNeutre]) -> [JSON] {
        var m: [(role: String, contenu: [JSON])] = []
        for msg in h {
            let role = msg.role == .assistant ? "assistant" : "user"
            var c: [JSON] = []
            for p in msg.parties {
                switch p {
                case .texte(let t): if !t.isEmpty { c.append(["type": "text", "text": .texte(t)]) }
                case .image(let d): c.append(image(d))
                case .appel(let id, let nom, let args):
                    c.append(["type": "tool_use", "id": .texte(id), "name": .texte(nom),
                              "input": (try? JSON.lire(args.isEmpty ? "{}" : args)) ?? .objet([:])])
                case .resultat(let id, _, let blocs, let erreur):
                    var contenu: [JSON] = blocs.map {
                        switch $0 {
                        case .texte(let t): return ["type": "text", "text": .texte(t)]
                        case .image(let d): return image(d)
                        }
                    }
                    if contenu.isEmpty { contenu = [["type": "text", "text": "(rien)"]] }
                    c.append(["type": "tool_result", "tool_use_id": .texte(id), "content": .tableau(contenu), "is_error": .bool(erreur)])
                }
            }
            if c.isEmpty { continue }
            if let i = m.indices.last, m[i].role == role { m[i].contenu += c } else { m.append((role, c)) }
        }
        return m.map { ["role": .texte($0.role), "content": .tableau($0.contenu)] }
    }

    func image(_ d: Data) -> JSON {
        ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": .texte(d.base64EncodedString())]]
    }

    func requete(_ p: ProfilAPI, systeme: String, historique: [MessageNeutre], outils: [DefinitionOutil], cle: String?) throws -> RequeteAPI {
        var corps: [String: JSON] = ["model": .texte(p.modele), "max_tokens": .nombre(Double(p.maxSortie)),
                                     "messages": .tableau(messages(historique)), "stream": true]
        if !systeme.isEmpty { corps["system"] = .texte(systeme) }
        if !outils.isEmpty {
            corps["tools"] = .tableau(outils.map { ["name": .texte($0.nom), "description": .texte($0.description), "input_schema": schema($0)] })
        }
        var e = entetesJSON(["anthropic-version": Self.VERSION])
        if let k = cle { e["x-api-key"] = k }
        return RequeteAPI(url: p.base.appendingPathComponent("messages"), entetes: e, corps: JSON.objet(corps).donnees)
    }

    func lire(_ flux: FluxHTTP) async throws -> ReponseModele {
        var r = ReponseModele()
        var blocs: [Int: (type: String, id: String, nom: String, texte: String)] = [:]
        for try await ev in evenementsSSE(flux.lignes) {
            guard let j = try? JSON.lire(ev.donnees) else { continue }
            switch j["type"]?.chaine ?? ev.evenement {
            case "message_start":
                r.entree = j["message"]?["usage"]?["input_tokens"]?.entier ?? 0
                r.sortie = j["message"]?["usage"]?["output_tokens"]?.entier ?? 0
            case "content_block_start":
                let i = j["index"]?.entier ?? blocs.count
                let b = j["content_block"]
                blocs[i] = (b?["type"]?.chaine ?? "", b?["id"]?.chaine ?? "", b?["name"]?.chaine ?? "", b?["text"]?.chaine ?? "")
            case "content_block_delta":
                let i = j["index"]?.entier ?? 0
                guard var b = blocs[i] else { continue }
                let d = j["delta"]
                if d?["type"]?.chaine == "text_delta" { b.texte += d?["text"]?.chaine ?? "" }
                if d?["type"]?.chaine == "input_json_delta" { b.texte += d?["partial_json"]?.chaine ?? "" }
                blocs[i] = b
            case "message_delta":
                if let s = j["usage"]?["output_tokens"]?.entier { r.sortie = s }
                if let e = j["usage"]?["input_tokens"]?.entier, e > 0 { r.entree = e }
            case "error":
                throw ErreurCerveau(.fournisseur, "Erreur d'Anthropic : " + (j["error"]?["message"]?.chaine ?? "inconnue"))
            default: break
            }
        }
        for i in blocs.keys.sorted() {
            let b = blocs[i]!
            if b.type == "text" { r.texte += b.texte }
            if b.type == "tool_use" { r.appels.append(AppelModele(id: b.id, nom: b.nom, arguments: b.texte.isEmpty ? "{}" : b.texte)) }
        }
        return r
    }
}

// MARK: - Gemini API (generateContent, function calling, SSE)

struct FormatGemini: FormatAPI {
    /// Sous-ensemble de schéma accepté par `functionDeclarations.parameters`.
    static let CLES = Set(["type", "description", "properties", "required", "items", "enum", "minItems", "maxItems",
                           "nullable", "format", "minimum", "maximum"])

    static func nettoyer(_ s: JSON) -> JSON {
        switch s {
        case .objet(let o):
            var r: [String: JSON] = [:]
            for (k, v) in o where CLES.contains(k) {
                if k == "properties", case .objet(let props) = v { r[k] = .objet(props.mapValues(nettoyer)) }
                else if k == "items" { r[k] = nettoyer(v) }
                else { r[k] = v }
            }
            return .objet(r)
        default: return s
        }
    }

    func contenus(_ h: [MessageNeutre]) -> [JSON] {
        var m: [(role: String, parts: [JSON])] = []
        for msg in h {
            let role = msg.role == .assistant ? "model" : "user"
            var parts: [JSON] = []
            if msg.role == .assistant, let b = msg.brut?.liste {
                parts = b                     // renvoyé tel quel (signatures de pensée exigées par Gemini)
            } else {
                var images: [JSON] = []
                for p in msg.parties {
                    switch p {
                    case .texte(let t): if !t.isEmpty { parts.append(["text": .texte(t)]) }
                    case .image(let d): parts.append(["inlineData": ["mimeType": "image/jpeg", "data": .texte(d.base64EncodedString())]])
                    case .appel(_, let nom, let args):
                        parts.append(["functionCall": ["name": .texte(nom), "args": (try? JSON.lire(args.isEmpty ? "{}" : args)) ?? .objet([:])]])
                    case .resultat(let id, let nom, let blocs, let erreur):
                        var fr: [String: JSON] = ["name": .texte(nom),
                                                  "response": .objet([erreur ? "error" : "result": .texte(texteDesBlocs(blocs))])]
                        if !id.hasPrefix("gen_") { fr["id"] = .texte(id) }
                        parts.append(["functionResponse": .objet(fr)])
                        images += imagesDesBlocs(blocs).map { ["inlineData": ["mimeType": "image/jpeg", "data": .texte($0.base64EncodedString())]] }
                    }
                }
                parts += images
            }
            if parts.isEmpty { continue }
            if let i = m.indices.last, m[i].role == role { m[i].parts += parts } else { m.append((role, parts)) }
        }
        return m.map { ["role": .texte($0.role), "parts": .tableau($0.parts)] }
    }

    func requete(_ p: ProfilAPI, systeme: String, historique: [MessageNeutre], outils: [DefinitionOutil], cle: String?) throws -> RequeteAPI {
        var corps: [String: JSON] = ["contents": .tableau(contenus(historique)),
                                     "generationConfig": ["maxOutputTokens": .nombre(Double(p.maxSortie))]]
        if !systeme.isEmpty { corps["systemInstruction"] = ["parts": [["text": .texte(systeme)]]] }
        if !outils.isEmpty {
            corps["tools"] = [["functionDeclarations": .tableau(outils.map {
                ["name": .texte($0.nom), "description": .texte($0.description), "parameters": Self.nettoyer(schema($0))]
            })]]
        }
        var e = entetesJSON()
        if let k = cle { e["x-goog-api-key"] = k }       // en-tête, jamais `?key=` dans l'URL
        var u = URLComponents(url: p.base.appendingPathComponent("models/\(p.modele):streamGenerateContent"), resolvingAgainstBaseURL: false)!
        u.queryItems = [URLQueryItem(name: "alt", value: "sse")]
        return RequeteAPI(url: u.url!, entetes: e, corps: JSON.objet(corps).donnees)
    }

    func lire(_ flux: FluxHTTP) async throws -> ReponseModele {
        var r = ReponseModele()
        var bruts: [JSON] = []
        var n = 0
        for try await ev in evenementsSSE(flux.lignes) {
            guard let j = try? JSON.lire(ev.donnees) else { continue }
            if let e = j["error"] { throw ErreurCerveau(.fournisseur, "Erreur de Gemini : " + (e["message"]?.chaine ?? "inconnue")) }
            if let b = j["promptFeedback"]?["blockReason"]?.chaine { throw ErreurCerveau(.fournisseur, "Gemini a bloqué la demande (\(b)).") }
            if let u = j["usageMetadata"] {
                r.entree = u["promptTokenCount"]?.entier ?? r.entree
                r.sortie = (u["candidatesTokenCount"]?.entier ?? 0) + (u["thoughtsTokenCount"]?.entier ?? 0)
            }
            for part in j["candidates"]?[0]?["content"]?["parts"]?.liste ?? [] {
                bruts.append(part)
                if let t = part["text"]?.chaine, part["thought"]?.booleen != true { r.texte += t }
                if let f = part["functionCall"] {
                    let id = f["id"]?.chaine ?? "gen_\(n)"
                    n += 1
                    r.appels.append(AppelModele(id: id, nom: f["name"]?.chaine ?? "", arguments: (f["args"] ?? .objet([:])).texteJSON))
                }
            }
        }
        r.brut = .tableau(bruts)
        return r
    }
}
