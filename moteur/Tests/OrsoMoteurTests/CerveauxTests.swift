import XCTest
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import OrsoMoteur

// MARK: - faux

/// Faux fournisseur HTTP : URLProtocol enregistré dans la configuration d'URLSession. Compte les requêtes
/// réellement émises (preuve « aucune requête » pour la confidentialité et le budget).
final class ProtocoleFactice: URLProtocol {
    struct Reponse { var statut: Int; var morceaux: [String] }
    nonisolated(unsafe) static var repondre: (URLRequest, Data) -> Reponse = { _, _ in Reponse(statut: 500, morceaux: []) }
    nonisolated(unsafe) static var requetes: [(URLRequest, Data)] = []
    static let verrou = NSLock()
    static func remettre(_ f: @escaping (URLRequest, Data) -> Reponse) {
        verrou.lock(); repondre = f; requetes = []; verrou.unlock()
    }
    static var compteur: Int { verrou.withLock { requetes.count } }
    static func corps(_ i: Int) -> JSON? { verrou.lock(); defer { verrou.unlock() }; return try? JSON.lire(requetes[i].1) }
    static func requete(_ i: Int) -> URLRequest { verrou.lock(); defer { verrou.unlock() }; return requetes[i].0 }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var corps = request.httpBody ?? Data()
        if corps.isEmpty, let s = request.httpBodyStream {
            s.open()
            var tampon = [UInt8](repeating: 0, count: 65536)
            while s.hasBytesAvailable { let n = s.read(&tampon, maxLength: tampon.count); if n <= 0 { break }; corps.append(tampon, count: n) }
            s.close()
        }
        Self.verrou.lock()
        Self.requetes.append((request, corps))
        let f = Self.repondre
        Self.verrou.unlock()
        let r = f(request, corps)
        let rep = HTTPURLResponse(url: request.url!, statusCode: r.statut, httpVersion: "HTTP/1.1",
                                  headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: rep, cacheStoragePolicy: .notAllowed)
        for m in r.morceaux { client?.urlProtocol(self, didLoad: Data(m.utf8)) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

func transportFactice() -> TransportURLSession {
    let c = URLSessionConfiguration.ephemeral
    c.protocolClasses = [ProtocoleFactice.self]
    return TransportURLSession(configuration: c, delai: 10)
}

func sse(_ objets: [JSON], fin: Bool = true) -> [String] {
    objets.map { "data: \($0.texteJSON)\n\n" } + (fin ? ["data: [DONE]\n\n"] : [])
}

final class FauxOutilsCerveaux: Outils, @unchecked Sendable {
    let verrou = NSLock()
    var appels: [(String, String)] = []
    var reponse: [Bloc] = [.texte("Fenêtre : Safari, [1] bouton OK")]
    let definitions = [DefinitionOutil(nom: "regarder", description: "Lit la fenêtre active.",
                                       schemaJSON: #"{"type":"object","properties":{"filtre":{"type":"string"}},"required":[],"additionalProperties":false}"#)]
    func appeler(_ nom: String, argumentsJSON: String) async throws -> [Bloc] {
        verrou.withLock { appels.append((nom, argumentsJSON)) }
        return reponse
    }
}

struct FaussePolitique: PolitiqueDonnees {
    var decisions: [String: DecisionDonnees]
    func decider(_ d: DemandeDonnees) async -> DecisionDonnees {
        guard let f = d.fournisseur else { return .autoriser }
        if d.niveaux.contains(.secret) { return .refuser("secret") }
        if d.niveaux.contains(.d3), case .autoriser = decisions[f] ?? .refuser("") { return decisions[f + "+d3"] ?? .confirmer("capture : accord requis") }
        return decisions[f] ?? .refuser("\(f) n'est pas activé")
    }
}

actor FauxCerveauRouteur: Cerveau {
    nonisolated let identifiant: String
    nonisolated let nomAffiche: String
    nonisolated let fournisseurDistant: String?
    nonisolated let prend_images: Bool
    var dispo: Bool
    var tours = 0, sondages = 0
    init(_ id: String, distant: String? = nil, dispo: Bool = true, images: Bool = false) {
        identifiant = id; nomAffiche = id; fournisseurDistant = distant; self.dispo = dispo; prend_images = images
    }
    func disponible() async -> Bool { sondages += 1; return dispo }
    func tour(_ message: [Bloc], outils: Outils, surTexte: @escaping @Sendable (String) -> Void) async throws -> String { tours += 1; return "ok \(identifiant)" }
    func preciser(_ texte: String) async {}
    func interrompre() async {}
    func fermer() async {}
}

/// Faux processus : lignes de sortie poussées par le test ou par un script réagissant à l'entrée.
final class ProcessusFactice: ProcessusVivant, @unchecked Sendable {
    let lignes: AsyncStream<String>
    private let cont: AsyncStream<String>.Continuation
    let verrou = NSLock()
    var ecrit: [String] = []
    var vivant = true
    var signaux: [String] = []
    var surEcriture: ((String, ProcessusFactice) -> Void)?
    var surFinEntree: ((ProcessusFactice) -> Void)?
    private var code: Int32?
    private var attentes: [CheckedContinuation<Int32, Never>] = []
    init() { var c: AsyncStream<String>.Continuation!; lignes = AsyncStream { c = $0 }; cont = c }
    func emettre(_ j: JSON) { cont.yield(j.texteJSON) }
    func finir(_ c: Int32 = 0) {
        verrou.lock(); vivant = false; code = c; let a = attentes; attentes = []; verrou.unlock()
        cont.finish(); a.forEach { $0.resume(returning: c) }
    }
    func ecrire(_ ligne: String) throws { verrou.lock(); ecrit.append(ligne); let f = surEcriture; verrou.unlock(); f?(ligne, self) }
    func fermerEntree() { surFinEntree?(self) }
    func interrompre() { signaux.append("INT"); finir(130) }
    func terminer() { signaux.append("TERM"); finir(143) }
    var enVie: Bool { verrou.lock(); defer { verrou.unlock() }; return vivant }
    var erreurs: String { "" }
    func attendre() async -> Int32 {
        await withCheckedContinuation { c in
            verrou.lock()
            if let k = code { verrou.unlock(); c.resume(returning: k) } else { attentes.append(c); verrou.unlock() }
        }
    }
}

final class LanceurFactice: Lanceur, @unchecked Sendable {
    let verrou = NSLock()
    var commandes: [CommandeLancee] = []
    var processus: [ProcessusFactice] = []
    let fabrique: (CommandeLancee) -> ProcessusFactice
    init(_ f: @escaping (CommandeLancee) -> ProcessusFactice) { fabrique = f }
    func lancer(_ c: CommandeLancee) throws -> ProcessusVivant {
        let p = fabrique(c)
        verrou.lock(); commandes.append(c); processus.append(p); verrou.unlock()
        return p
    }
}

let CLE = "sk-test-SECRETE-0123456789abcdef"
let JETON = "jeton-mcp-local-tres-secret-42"

func configAgent(_ lanceur: Lanceur, executable: String = "/bin/sh", env: [String: String]? = nil) -> ConfigAgent {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("orso-cerveaux-\(UUID().uuidString)")
    return ConfigAgent(mcpURL: "http://127.0.0.1:8765/mcp", mcpJeton: JETON, dossier: d, consignes: "Tu es Orso.",
                       executable: executable, lanceur: lanceur,
                       environnement: env ?? ["HOME": "/tmp", "PATH": "/usr/bin:/bin", "ANTHROPIC_API_KEY": "sk-ant-fuite-0000000000",
                                              "OPENAI_API_KEY": "sk-fuite-1111111111", "GEMINI_API_KEY": "AIzaFuite00000000000000000", "LANG": "fr_FR.UTF-8"])
}

// MARK: - tests

final class CerveauxTests: XCTestCase {

    // JSON et secrets

    func testJSONAllerRetour() throws {
        let j: JSON = ["a": true, "b": 1, "c": 2.5, "d": "é\"\n\u{01}", "e": [nil, false], "f": ["g": 0]]
        XCTAssertEqual(try JSON.lire(j.texteJSON), j)
        XCTAssertEqual(try JSON.lire(#"{"x":1,"y":true}"#)["y"], .bool(true))
        XCTAssertEqual(try JSON.lire(#"{"x":1,"y":true}"#)["x"], .nombre(1))
        XCTAssertEqual(JSON.objet(["b": 1, "a": "z"]).texteJSON, #"{"a":"z","b":1}"#)
    }

    func testMasquageDesSecrets() {
        let t = "clé \(CLE) et Bearer abcdefghijklmnop, x-api-key: zzz123456 AIzaSyA1234567890123456789012 /Users/paul/Documents"
        let m = masquerSecrets(t, secrets: [CLE])
        XCTAssertFalse(m.contains(CLE)); XCTAssertFalse(m.contains("abcdefghijklmnop")); XCTAssertFalse(m.contains("zzz123456"))
        XCTAssertFalse(m.contains("AIzaSy")); XCTAssertFalse(m.contains("paul"))
        XCTAssertFalse(ErreurCerveau(.fournisseur, "écho : \(CLE)").message.contains(CLE))
    }

    func testCoffreMemoire() throws {
        let c = CoffreMemoire()
        try c.ecrire("v", pour: "openai"); XCTAssertEqual(c.lire("openai"), "v")
        try c.effacer("openai"); XCTAssertNil(c.lire("openai"))
    }

    // Compatible OpenAI

    func profilOpenAI(images: Bool = false) -> ProfilAPI {
        var p = ProfilAPI.openAI("gpt-test")
        p.active = true; p.tarif = Tarif(entree: 1, sortie: 2); p.images = images
        return p
    }

    func testOpenAIBoucleOutilsEnFlux() async throws {
        ProtocoleFactice.remettre { _, _ in
            if ProtocoleFactice.compteur == 1 {
                return .init(statut: 200, morceaux: sse([
                    ["choices": [["delta": ["content": "Je regarde."]]]],
                    ["choices": [["delta": ["tool_calls": [["index": 0, "id": "call_1", "function": ["name": "regarder", "arguments": "{\"fil"]]]]]]],
                    ["choices": [["delta": ["tool_calls": [["index": 0, "function": ["arguments": "tre\":\"OK\"}"]]]]]]],
                    ["choices": [], "usage": ["prompt_tokens": 1000, "completion_tokens": 500]],
                ]).map { $0 } )
            }
            // deuxième requête : découpée au milieu d'une ligne pour éprouver le découpage
            let s = sse([["choices": [["delta": ["content": "Bouton "]]]], ["choices": [["delta": ["content": "vu."]]]],
                         ["choices": [], "usage": ["prompt_tokens": 2000, "completion_tokens": 10]]]).joined()
            let i = s.index(s.startIndex, offsetBy: 17)
            return .init(statut: 200, morceaux: [String(s[..<i]), String(s[i...])])
        }
        let outils = FauxOutilsCerveaux()
        let c = CerveauAPI(profil: profilOpenAI(), transport: transportFactice(), coffre: CoffreMemoire(["openai": CLE]),
                           budget: Budget(plafondUSD: 1), consignes: "Tu es Orso.")
        let intermediaires = BoiteCerveaux<[String]>([])
        let r = try await c.tour([.texte("Que vois-tu ?")], outils: outils, surTexte: { t in intermediaires.modifier { $0.append(t) } })
        XCTAssertEqual(r, "Bouton vu.")
        XCTAssertEqual(intermediaires.valeur, ["Je regarde."])
        XCTAssertEqual(outils.appels.first?.0, "regarder")
        XCTAssertEqual(try JSON.lire(outils.appels.first!.1)["filtre"], "OK")
        XCTAssertEqual(ProtocoleFactice.compteur, 2)
        let q = ProtocoleFactice.requete(0)
        XCTAssertEqual(q.url?.absoluteString, "https://api.openai.com/v1/chat/completions")
        XCTAssertFalse(q.url!.absoluteString.contains(CLE))
        XCTAssertEqual(q.value(forHTTPHeaderField: "Authorization"), "Bearer " + CLE)
        let b0 = ProtocoleFactice.corps(0)!
        XCTAssertEqual(b0["stream"], true)
        XCTAssertEqual(b0["tools"]?[0]?["function"]?["name"], "regarder")
        XCTAssertEqual(b0["messages"]?[0]?["role"], "system")
        let m1 = ProtocoleFactice.corps(1)!["messages"]!.liste!
        XCTAssertEqual(m1[2]["tool_calls"]?[0]?["id"], "call_1")
        XCTAssertEqual(m1[3]["role"], "tool"); XCTAssertEqual(m1[3]["tool_call_id"], "call_1")
        let depense = await c.depense
        let attendu: Double = 4020.0 / 1_000_000
        XCTAssertEqual(depense, attendu, accuracy: 1e-12)
    }

    func testOpenAIErreurSansCle() async {
        ProtocoleFactice.remettre { _, _ in .init(statut: 401, morceaux: [#"{"error":{"message":"Incorrect API key provided: \#(CLE)"}}"#]) }
        let c = CerveauAPI(profil: profilOpenAI(), transport: transportFactice(), coffre: CoffreMemoire(["openai": CLE]), budget: Budget(plafondUSD: 1))
        do {
            _ = try await c.tour([.texte("x")], outils: FauxOutilsCerveaux(), surTexte: { _ in })
            XCTFail("erreur attendue")
        } catch let e as ErreurCerveau {
            XCTAssertEqual(e.sorte, .nonConnecte)
            XCTAssertFalse(e.message.contains(CLE)); XCTAssertFalse(String(describing: e).contains(CLE))
        } catch { XCTFail("\(error)") }
        ProtocoleFactice.remettre { _, _ in .init(statut: 500, morceaux: [#"{"error":{"message":"boom \#(CLE)"}}"#]) }
        do { _ = try await c.tour([.texte("x")], outils: FauxOutilsCerveaux(), surTexte: { _ in }); XCTFail() }
        catch { XCTAssertFalse("\(error)".contains(CLE)); XCTAssertTrue("\(error)".contains("500")) }
    }

    func testAPIPayanteDesactiveeParDefautEtPlafond() async throws {
        XCTAssertFalse(ProfilAPI.openAI("m").active)
        XCTAssertFalse(ProfilAPI.anthropic("m").active)
        XCTAssertFalse(ProfilAPI.gemini("m").active)
        ProtocoleFactice.remettre { _, _ in .init(statut: 200, morceaux: sse([["choices": [["delta": ["content": "x"]]]]])) }
        let desactive = CerveauAPI(profil: .openAI("m"), transport: transportFactice(), coffre: CoffreMemoire(["openai": CLE]))
        let dispo = await desactive.disponible()
        XCTAssertFalse(dispo)
        do { _ = try await desactive.tour([.texte("x")], outils: FauxOutilsCerveaux(), surTexte: { _ in }); XCTFail() } catch {}
        var sansTarif = profilOpenAI(); sansTarif.tarif = nil
        let s = await CerveauAPI(profil: sansTarif, transport: transportFactice(), coffre: CoffreMemoire(["openai": CLE])).disponible()
        XCTAssertFalse(s, "tarif inconnu : le plafond ne peut pas être tenu")
        let plafond = CerveauAPI(profil: profilOpenAI(), transport: transportFactice(), coffre: CoffreMemoire(["openai": CLE]), budget: Budget(plafondUSD: 0))
        do { _ = try await plafond.tour([.texte("x")], outils: FauxOutilsCerveaux(), surTexte: { _ in }); XCTFail() }
        catch let e as ErreurCerveau { XCTAssertEqual(e.sorte, .budget) }
        XCTAssertEqual(ProtocoleFactice.compteur, 0, "aucune requête émise")
    }

    func testImagesSeulementSiLeModeleLesAccepte() async throws {
        ProtocoleFactice.remettre { _, _ in .init(statut: 200, morceaux: sse([["choices": [["delta": ["content": "ok"]]]]])) }
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0x01])
        let sans = CerveauAPI(profil: profilOpenAI(images: false), transport: transportFactice(), coffre: CoffreMemoire(["openai": CLE]), budget: Budget(plafondUSD: 1))
        _ = try await sans.tour([.texte("vois"), .image(jpeg: jpeg)], outils: FauxOutilsCerveaux(), surTexte: { _ in })
        XCTAssertFalse(ProtocoleFactice.corps(0)!.texteJSON.contains(jpeg.base64EncodedString()))
        let avec = CerveauAPI(profil: profilOpenAI(images: true), transport: transportFactice(), coffre: CoffreMemoire(["openai": CLE]), budget: Budget(plafondUSD: 1))
        _ = try await avec.tour([.texte("vois"), .image(jpeg: jpeg)], outils: FauxOutilsCerveaux(), surTexte: { _ in })
        XCTAssertTrue(ProtocoleFactice.corps(1)!.texteJSON.contains("data:image/jpeg;base64," + jpeg.base64EncodedString()))
    }

    func testLocauxSansCleEtReponseNonDiffusee() async throws {
        ProtocoleFactice.remettre { q, _ in
            if q.httpMethod == "GET" { return .init(statut: 200, morceaux: [#"{"data":[]}"#]) }
            return .init(statut: 200, morceaux: [#"{"choices":[{"message":{"content":"local ok"}}],"usage":{"prompt_tokens":3,"completion_tokens":2}}"#])
        }
        let c = CerveauAPI(profil: .ollama("qwen2.5:7b"), transport: transportFactice(), coffre: CoffreMemoire())
        XCTAssertNil(c.fournisseurDistant)
        let d = await c.disponible()
        XCTAssertTrue(d)
        XCTAssertEqual(ProtocoleFactice.requete(0).url?.absoluteString, "http://127.0.0.1:11434/v1/models")
        let r = try await c.tour([.texte("salut")], outils: FauxOutilsCerveaux(), surTexte: { _ in })
        XCTAssertEqual(r, "local ok")
        XCTAssertNil(ProtocoleFactice.requete(1).value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(ProfilAPI.lmStudio("m").base.absoluteString, "http://127.0.0.1:1234/v1")
        // un profil « local » qui pointe hors du Mac n'est jamais traité comme local
        var faux = ProfilAPI.ollama("m"); faux.base = URL(string: "http://192.168.1.20:11434/v1")!
        XCTAssertEqual(faux.destinataire, "192.168.1.20"); XCTAssertTrue(faux.payant)
        let routeur = RouteurCerveaux([EntreeRouteur(CerveauAPI(profil: faux, transport: transportFactice(), coffre: CoffreMemoire()), cout: .gratuit)])
        let avant = ProtocoleFactice.compteur
        do { _ = try await routeur.choisir(BesoinTache()); XCTFail() } catch {}
        XCTAssertEqual(ProtocoleFactice.compteur, avant, "refusé en Local strict sans aucune requête")
    }

    // Anthropic

    func testAnthropicToolUse() async throws {
        ProtocoleFactice.remettre { _, _ in
            if ProtocoleFactice.compteur == 1 {
                return .init(statut: 200, morceaux: [
                    "event: message_start\ndata: {\"type\":\"message_start\",\"message\":{\"usage\":{\"input_tokens\":100,\"output_tokens\":1}}}\n\n",
                    "event: content_block_start\ndata: {\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"tool_use\",\"id\":\"toolu_1\",\"name\":\"regarder\",\"input\":{}}}\n\n",
                    "event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"input_json_delta\",\"partial_json\":\"{\\\"filtre\\\":\"}}\n\n",
                    "event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"input_json_delta\",\"partial_json\":\"\\\"Mail\\\"}\"}}\n\n",
                    "event: message_delta\ndata: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"tool_use\"},\"usage\":{\"output_tokens\":20}}\n\n",
                    "event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n"])
            }
            return .init(statut: 200, morceaux: [
                "event: content_block_start\ndata: {\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"text\",\"text\":\"\"}}\n\n",
                "event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"Mail ouvert.\"}}\n\n",
                "event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n"])
        }
        var p = ProfilAPI.anthropic("claude-sonnet-5-5"); p.active = true; p.tarif = Tarif(entree: 3, sortie: 15)
        let outils = FauxOutilsCerveaux()
        outils.reponse = [.texte("vu"), .image(jpeg: Data([1, 2, 3]))]
        let c = CerveauAPI(profil: p, transport: transportFactice(), coffre: CoffreMemoire(["anthropic": CLE]), budget: Budget(plafondUSD: 1))
        let r = try await c.tour([.texte("ouvre Mail")], outils: outils, surTexte: { _ in })
        XCTAssertEqual(r, "Mail ouvert.")
        XCTAssertEqual(try JSON.lire(outils.appels[0].1)["filtre"], "Mail")
        let q = ProtocoleFactice.requete(0)
        XCTAssertEqual(q.url?.absoluteString, "https://api.anthropic.com/v1/messages")
        XCTAssertEqual(q.value(forHTTPHeaderField: "x-api-key"), CLE)
        XCTAssertEqual(q.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")
        XCTAssertEqual(ProtocoleFactice.corps(0)?["tools"]?[0]?["input_schema"]?["type"], "object")
        let m = ProtocoleFactice.corps(1)!["messages"]!.liste!
        XCTAssertEqual(m[1]["content"]?[0]?["type"], "tool_use")
        XCTAssertEqual(m[2]["content"]?[0]?["type"], "tool_result")
        XCTAssertEqual(m[2]["content"]?[0]?["tool_use_id"], "toolu_1")
        XCTAssertEqual(m[2]["content"]?[0]?["content"]?[1]?["type"], "image")
    }

    // Gemini

    func testGeminiFunctionCalling() async throws {
        ProtocoleFactice.remettre { _, _ in
            if ProtocoleFactice.compteur == 1 {
                return .init(statut: 200, morceaux: sse([
                    ["candidates": [["content": ["role": "model", "parts": [["functionCall": ["name": "regarder", "args": ["filtre": "Notes"]], "thoughtSignature": "SIG"]]]]],
                     "usageMetadata": ["promptTokenCount": 50, "candidatesTokenCount": 5]]], fin: false))
            }
            return .init(statut: 200, morceaux: sse([["candidates": [["content": ["parts": [["text": "Notes vues."]]]]]]], fin: false))
        }
        var p = ProfilAPI.gemini("gemini-test"); p.active = true; p.tarif = Tarif(entree: 1, sortie: 1)
        let outils = FauxOutilsCerveaux()
        let c = CerveauAPI(profil: p, transport: transportFactice(), coffre: CoffreMemoire(["gemini": CLE]), budget: Budget(plafondUSD: 1))
        let r = try await c.tour([.texte("regarde")], outils: outils, surTexte: { _ in })
        XCTAssertEqual(r, "Notes vues.")
        XCTAssertEqual(try JSON.lire(outils.appels[0].1)["filtre"], "Notes")
        let q = ProtocoleFactice.requete(0)
        XCTAssertEqual(q.url?.absoluteString, "https://generativelanguage.googleapis.com/v1beta/models/gemini-test:streamGenerateContent?alt=sse")
        XCTAssertFalse(q.url!.absoluteString.contains(CLE))
        XCTAssertEqual(q.value(forHTTPHeaderField: "x-goog-api-key"), CLE)
        let decl = ProtocoleFactice.corps(0)!["tools"]?[0]?["functionDeclarations"]?[0]
        XCTAssertEqual(decl?["name"], "regarder")
        XCTAssertNil(decl?["parameters"]?["additionalProperties"], "clé non acceptée par Gemini retirée")
        let contenus = ProtocoleFactice.corps(1)!["contents"]!.liste!
        XCTAssertEqual(contenus[1]["role"], "model")
        XCTAssertEqual(contenus[1]["parts"]?[0]?["thoughtSignature"], "SIG", "signature renvoyée telle quelle")
        XCTAssertEqual(contenus[2]["parts"]?[0]?["functionResponse"]?["name"], "regarder")
    }

    // Routeur et confidentialité

    func testLocalStrictAucuneRequeteNiProcessus() async throws {
        ProtocoleFactice.remettre { _, _ in .init(statut: 200, morceaux: sse([["choices": [["delta": ["content": "x"]]]]])) }
        let api = CerveauAPI(profil: profilOpenAI(), transport: transportFactice(), coffre: CoffreMemoire(["openai": CLE]), budget: Budget(plafondUSD: 1))
        let lanceur = LanceurFactice { _ in ProcessusFactice() }
        let claude = CerveauClaudeCode(config: configAgent(lanceur))
        let local = FauxCerveauRouteur("ollama:test", dispo: false)
        let routeur = RouteurCerveaux([EntreeRouteur(api, cout: .payant), EntreeRouteur(claude, cout: .abonnement), EntreeRouteur(local, cout: .gratuit)],
                                      ordre: ["openai:gpt-test", "claude-code"])
        do { _ = try await routeur.choisir(BesoinTache()); XCTFail("aucun cerveau attendu") }
        catch let e as ErreurCerveau { XCTAssertEqual(e.sorte, .indisponible); XCTAssertTrue(e.message.contains("Local strict")) }
        XCTAssertEqual(ProtocoleFactice.compteur, 0)
        XCTAssertEqual(lanceur.commandes.count, 0, "Claude Code n'est même pas sondé")
        // garde direct : refus avant émission
        let garde = CerveauGarde(api, politique: PolitiqueLocaleStricte())
        do { _ = try await garde.tour([.texte("x")], outils: FauxOutilsCerveaux(), surTexte: { _ in }); XCTFail() }
        catch let e as ErreurCerveau { XCTAssertEqual(e.sorte, .confidentialite) }
        XCTAssertEqual(ProtocoleFactice.compteur, 0)
    }

    func testRouteurPrefereLocalEtNeReplieQueVersUnAutorise() async throws {
        let local = FauxCerveauRouteur("ollama:qwen")
        let openai = FauxCerveauRouteur("openai:x", distant: "openai")
        let grok = FauxCerveauRouteur("grok:x", distant: "grok")
        let annonces = BoiteCerveaux<[String]>([])
        let pol = FaussePolitique(decisions: ["openai": .autoriser])
        let r = RouteurCerveaux([EntreeRouteur(grok, cout: .payant), EntreeRouteur(openai, cout: .payant), EntreeRouteur(local, cout: .gratuit)],
                                politique: pol, annoncer: { a in annonces.modifier { $0.append(a) } })
        let c1 = try await r.choisir(BesoinTache())
        XCTAssertEqual(c1.cerveau.identifiant, "ollama:qwen")
        XCTAssertFalse(c1.repli)
        await local.changer(dispo: false)
        let c2 = try await r.choisir(BesoinTache())
        XCTAssertEqual(c2.cerveau.identifiant, "openai:x", "grok refusé par la politique : jamais pris")
        XCTAssertTrue(c2.repli)
        XCTAssertEqual(annonces.valeur.count, 1, "repli distant annoncé")
        let sondagesGrok = await grok.sondages
        XCTAssertEqual(sondagesGrok, 0, "un fournisseur refusé n'est pas sondé")
        // l'ordre de l'utilisateur prime parmi les autorisés
        await local.changer(dispo: true)
        await r.changerOrdre(["openai:x"])
        let c3 = try await r.choisir(BesoinTache())
        XCTAssertEqual(c3.cerveau.identifiant, "openai:x")
    }

    func testAccordRequisEtCaptures() async throws {
        let distant = FauxCerveauRouteur("claude-code", distant: "anthropic", images: true)
        let non = RouteurCerveaux([EntreeRouteur(distant, cout: .abonnement)], politique: FaussePolitique(decisions: ["anthropic": .confirmer("accord requis")]),
                                  demanderAccord: { _ in false })
        do { _ = try await non.choisir(BesoinTache()); XCTFail() } catch {}
        let oui = RouteurCerveaux([EntreeRouteur(distant, cout: .abonnement)], politique: FaussePolitique(decisions: ["anthropic": .confirmer("accord requis")]),
                                  demanderAccord: { _ in true })
        let c = try await oui.choisir(BesoinTache())
        let r = try await c.cerveau.tour([.texte("x")], outils: FauxOutilsCerveaux(), surTexte: { _ in })
        XCTAssertEqual(r, "ok claude-code")
        // capture : accord distinct, refusé -> rien ne part
        let pol = FaussePolitique(decisions: ["anthropic": .autoriser])
        let g = CerveauGarde(distant, politique: pol, demanderAccord: { _ in false })
        do { _ = try await g.tour([.texte("x"), .image(jpeg: Data([1]))], outils: FauxOutilsCerveaux(), surTexte: { _ in }); XCTFail() }
        catch let e as ErreurCerveau { XCTAssertEqual(e.sorte, .confidentialite) }
        let tours = await distant.tours
        XCTAssertEqual(tours, 1, "le refus de capture n'a pas atteint le cerveau")
        // image vers un cerveau qui ne lit pas les images : refusée
        let texteSeul = CerveauGarde(FauxCerveauRouteur("t", distant: nil, images: false), politique: pol)
        do { _ = try await texteSeul.tour([.image(jpeg: Data([1]))], outils: FauxOutilsCerveaux(), surTexte: { _ in }); XCTFail() } catch {}
        // tâche courte : la vitesse passe avant le coût
        let lent = FauxCerveauRouteur("lent"), rapide = FauxCerveauRouteur("rapide")
        let rv = RouteurCerveaux([EntreeRouteur(lent, cout: .gratuit, vitesse: .lente), EntreeRouteur(rapide, cout: .gratuit, vitesse: .rapide)])
        let court = try await rv.choisir(BesoinTache(courte: true))
        XCTAssertEqual(court.cerveau.identifiant, "rapide")
    }

    // Claude Code

    func testClaudeCodeCommande() async throws {
        let c = CerveauClaudeCode(config: configAgent(LanceurFactice { _ in ProcessusFactice() }))
        let a = await c.arguments()
        for attendu in ["-p", "--input-format", "stream-json", "--output-format", "--strict-mcp-config", "--no-session-persistence",
                        "--permission-mode", "dontAsk", "--replay-user-messages"] { XCTAssertTrue(a.contains(attendu), attendu) }
        XCTAssertEqual(a[a.firstIndex(of: "--tools")! + 1], "")
        XCTAssertEqual(a[a.firstIndex(of: "--allowedTools")! + 1], "mcp__mac")
        XCTAssertFalse(a.joined(separator: " ").contains(JETON), "jeton jamais en argument")
        let env = await c.environnement()
        XCTAssertNil(env["ANTHROPIC_API_KEY"]); XCTAssertNil(env["OPENAI_API_KEY"]); XCTAssertNil(env["GEMINI_API_KEY"])
        XCTAssertEqual(env["DISABLE_TELEMETRY"], "1"); XCTAssertEqual(env["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"], "1")
        let mcp = try JSON.lire(await c.contenuMCP())
        XCTAssertEqual(mcp["mcpServers"]?["mac"]?["headers"]?["Authorization"], .texte("Bearer " + JETON))
        XCTAssertEqual(mcp["mcpServers"]?["mac"]?["type"], "http")
        let ligne = try JSON.lire(c.ligneUtilisateur([.texte("salut"), .image(jpeg: Data([9]))]))
        XCTAssertEqual(ligne["message"]?["content"]?[1]?["source"]?["media_type"], "image/jpeg")
        let absent = CerveauClaudeCode(config: configAgent(LanceurFactice { _ in ProcessusFactice() }, executable: "/inexistant/claude"))
        if case .absent = await absent.etat() {} else { XCTFail("absent attendu") }
    }

    /// Vrai processus (script shell qui imite Claude Code) : la conversation garde le MÊME processus.
    func testClaudeCodeProcessusGardeVivant() async throws {
        let dossier = FileManager.default.temporaryDirectory.appendingPathComponent("faux-claude-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dossier, withIntermediateDirectories: true)
        let script = dossier.appendingPathComponent("claude")
        try """
        #!/bin/sh
        n=0
        while IFS= read -r ligne; do
          case "$ligne" in *control_request*) continue;; esac
          n=$((n+1))
          echo '{"type":"system","subtype":"init","mcp_servers":[{"name":"mac","status":"connected"}]}'
          echo '{"type":"assistant","message":{"content":[{"type":"text","text":"en cours"}]}}'
          echo "{\\"type\\":\\"result\\",\\"result\\":\\"tour $n pid $$\\",\\"total_cost_usd\\":0.5}"
        done
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let c = CerveauClaudeCode(config: configAgent(LanceurSysteme(), executable: script.path))
        let vus = BoiteCerveaux<[String]>([])
        let r1 = try await c.tour([.texte("un")], outils: FauxOutilsCerveaux(), surTexte: { t in vus.modifier { $0.append(t) } })
        let r2 = try await c.tour([.texte("deux")], outils: FauxOutilsCerveaux(), surTexte: { _ in })
        XCTAssertTrue(r1.hasPrefix("tour 1 pid ")); XCTAssertTrue(r2.hasPrefix("tour 2 pid "))
        XCTAssertEqual(r1.split(separator: " ").last, r2.split(separator: " ").last, "même processus")
        XCTAssertEqual(vus.valeur, ["en cours"])
        let cout = await c.cout
        XCTAssertEqual(cout, 0.5)
        await c.fermer()
    }

    func testClaudeCodePrecisionEtInterruption() async throws {
        let lanceur = LanceurFactice { _ in
            let p = ProcessusFactice()
            p.surEcriture = { ligne, p in
                if ligne.contains("control_request") { p.emettre(["type": "result", "result": "", "is_error": false]); return }
                if ligne.contains("Correction") {
                    p.emettre(["type": "result", "result": "Fini avec la correction.", "is_error": false])
                }
            }
            return p
        }
        let c = CerveauClaudeCode(config: configAgent(lanceur))
        let t = Task { try await c.tour([.texte("joue")], outils: FauxOutilsCerveaux(), surTexte: { _ in }) }
        try await Task.sleep(nanoseconds: 200_000_000)
        await c.preciser("plus vite")
        let r = try await t.value
        XCTAssertEqual(r, "Fini avec la correction.")
        XCTAssertEqual(lanceur.processus[0].ecrit.count, 2, "la précision est écrite dans le même flux")
        XCTAssertTrue(lanceur.processus[0].ecrit[1].contains("[Correction de l'utilisateur] plus vite"))
        let t2 = Task { try await c.tour([.texte("autre")], outils: FauxOutilsCerveaux(), surTexte: { _ in }) }
        try await Task.sleep(nanoseconds: 200_000_000)
        await c.interrompre()
        let r2 = try await t2.value
        XCTAssertEqual(r2, "")
        XCTAssertEqual(lanceur.commandes.count, 1, "toujours le même processus")
    }

    // Codex

    func testCodexCommandeEtReprise() async throws {
        let lanceur = LanceurFactice { c in
            let p = ProcessusFactice()
            p.surFinEntree = { p in
                if !c.arguments.contains("resume") { p.emettre(["type": "thread.started", "thread_id": "fil-123"]) }
                p.emettre(["type": "turn.started"])
                p.emettre(["type": "item.completed", "item": ["id": "i1", "type": "agent_message", "text": "Firefox ouvert."]])
                p.emettre(["type": "turn.completed", "usage": ["input_tokens": 10, "cached_input_tokens": 0, "output_tokens": 3]])
                p.finir(0)
            }
            return p
        }
        let c = CerveauCodex(config: configAgent(lanceur))
        let r1 = try await c.tour([.texte("ouvre Firefox")], outils: FauxOutilsCerveaux(), surTexte: { _ in })
        XCTAssertEqual(r1, "Firefox ouvert.")
        _ = try await c.tour([.texte("et ferme-le")], outils: FauxOutilsCerveaux(), surTexte: { _ in })
        let a1 = lanceur.commandes[0].arguments, a2 = lanceur.commandes[1].arguments
        XCTAssertEqual(Array(a1.prefix(2)), ["exec", "--json"])
        XCTAssertEqual(a1[a1.firstIndex(of: "--sandbox")! + 1], "read-only")
        for r in ["approval_policy=\"never\"", "features.shell_tool=false", "web_search=\"disabled\"",
                  "mcp_servers.mac.url=\"http://127.0.0.1:8765/mcp\"", "mcp_servers.mac.bearer_token_env_var=\"ORSO_MCP_JETON\""] {
            XCTAssertTrue(a1.contains(r), r)
        }
        XCTAssertEqual(a1.last, "-", "la demande passe par l'entrée standard")
        XCTAssertFalse(a1.contains("resume"))
        XCTAssertEqual(Array(a2.suffix(3)), ["resume", "fil-123", "-"])
        XCTAssertFalse((a1 + a2).joined(separator: " ").contains(JETON))
        let env = lanceur.commandes[0].environnement
        XCTAssertEqual(env["ORSO_MCP_JETON"], JETON)
        XCTAssertNil(env["OPENAI_API_KEY"]); XCTAssertNil(env["ANTHROPIC_API_KEY"])
        XCTAssertTrue(lanceur.processus[0].ecrit[0].contains("ouvre Firefox"))
        XCTAssertTrue(lanceur.processus[0].ecrit[0].contains("Tu es Orso."), "consignes au premier tour")
        XCTAssertFalse(lanceur.processus[1].ecrit[0].contains("Tu es Orso."))
        let j = await c.jetons
        XCTAssertEqual(j.entree, 20)
    }

    func testCodexConnexion() async {
        let lanceur = LanceurFactice { c in
            let p = ProcessusFactice()
            p.surFinEntree = { p in p.emettre(.texte("Not logged in")); p.finir(c.arguments == ["login", "status"] ? 1 : 0) }
            return p
        }
        let e = await CerveauCodex(config: configAgent(lanceur)).etat()
        if case .nonConnecte(let m) = e { XCTAssertTrue(m.contains("codex login")) } else { XCTFail("\(e)") }
        XCTAssertEqual(lanceur.commandes[0].arguments, ["login", "status"])
    }

    // Google

    func testGeminiCLICommande() async throws {
        let lanceur = LanceurFactice { _ in
            let p = ProcessusFactice()
            p.surFinEntree = { p in
                p.emettre(["type": "init", "session_id": "s1", "model": "gemini"])
                p.emettre(["type": "message", "role": "assistant", "content": "Je ", "delta": true])
                p.emettre(["type": "message", "role": "assistant", "content": "regarde.", "delta": true])
                p.emettre(["type": "tool_use", "tool_name": "regarder", "parameters": [:]])
                p.emettre(["type": "tool_result", "status": "success"])
                p.emettre(["type": "message", "role": "assistant", "content": "C'est Safari.", "delta": true])
                p.emettre(["type": "result", "status": "success", "stats": [:]])
                p.finir(0)
            }
            return p
        }
        let c = CerveauGeminiCLI(config: configAgent(lanceur))
        let vus = BoiteCerveaux<[String]>([])
        let r = try await c.tour([.texte("quoi ?")], outils: FauxOutilsCerveaux(), surTexte: { t in vus.modifier { $0.append(t) } })
        XCTAssertEqual(r, "C'est Safari.")
        XCTAssertEqual(vus.valeur, ["Je regarde."])
        _ = try await c.tour([.texte("et après ?")], outils: FauxOutilsCerveaux(), surTexte: { _ in })
        let a1 = lanceur.commandes[0].arguments, a2 = lanceur.commandes[1].arguments
        XCTAssertEqual(a1[a1.firstIndex(of: "--output-format")! + 1], "stream-json")
        XCTAssertEqual(a1[a1.firstIndex(of: "--allowed-mcp-server-names")! + 1], "mac")
        XCTAssertFalse(a1.contains("--resume")); XCTAssertEqual(Array(a2.suffix(2)), ["--resume", "latest"])
        XCTAssertFalse(a1.contains("--yolo")); XCTAssertFalse(a1.contains("yolo"))
        let env = lanceur.commandes[0].environnement
        XCTAssertNil(env["GEMINI_API_KEY"])
        let reglages = try JSON.lire(String(contentsOfFile: env["GEMINI_CLI_SYSTEM_SETTINGS_PATH"]!, encoding: .utf8))
        XCTAssertEqual(reglages["mcpServers"]?["mac"]?["httpUrl"], "http://127.0.0.1:8765/mcp")
        XCTAssertEqual(reglages["mcpServers"]?["mac"]?["trust"], true)
        XCTAssertTrue(reglages["tools"]?["exclude"]?.liste?.contains("run_shell_command") ?? false)
        let attr = try FileManager.default.attributesOfItem(atPath: env["GEMINI_CLI_SYSTEM_SETTINGS_PATH"]!)
        XCTAssertEqual((attr[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    func testAntigravityCommande() async throws {
        let lanceur = LanceurFactice { _ in
            let p = ProcessusFactice()
            p.surEcriture = { ligne, p in
                p.emettre(["type": "step_update", "conversation_id": "conv-9", "step_index": 0, "state": "ACTIVE",
                           "step_type": "agent_response", "text_delta": "Fait."])
                p.emettre(["type": "result", "conversation_id": "conv-9", "status": "SUCCESS", "response": "Fait."])
            }
            return p
        }
        let c = CerveauAntigravity(config: configAgent(lanceur))
        let r = try await c.tour([.texte("go")], outils: FauxOutilsCerveaux(), surTexte: { _ in })
        XCTAssertEqual(r, "Fait.")
        let a = lanceur.commandes[0].arguments
        XCTAssertEqual(a[a.firstIndex(of: "--input-format")! + 1], "stream-json")
        XCTAssertEqual(a[a.firstIndex(of: "--mode")! + 1], "default")
        XCTAssertFalse(a.contains("--dangerously-skip-permissions"))
        XCTAssertEqual(try JSON.lire(lanceur.processus[0].ecrit[0])["event"], "user")
        let mcp = try JSON.lire(await c.contenuMCP())
        XCTAssertEqual(mcp["mcpServers"]?["mac"]?["serverUrl"], "http://127.0.0.1:8765/mcp")
        XCTAssertEqual(c.regleAutorisation, "mcp(mac/*)")
        _ = try await c.tour([.texte("encore")], outils: FauxOutilsCerveaux(), surTexte: { _ in })
        XCTAssertEqual(lanceur.commandes.count, 1, "processus gardé vivant")
    }

    // Capacités et Apple

    func testCapacitesEtApple() async {
        ProtocoleFactice.remettre { q, _ in .init(statut: q.url?.port == 11434 ? 200 : 404, morceaux: [#"{"version":"0.9"}"#]) }
        let cap = await DetectionCapacites.detecter(transport: transportFactice(), environnement: ["PATH": "/faux", "HOME": "/maison"],
                                                    existe: { $0 == "/faux/codex" || $0 == "/opt/homebrew/bin/claude" })
        XCTAssertTrue(cap.ollama)
        XCTAssertEqual(cap.agents["codex"], "/faux/codex")
        XCTAssertEqual(cap.agents["claude"], "/opt/homebrew/bin/claude")
        XCTAssertNil(cap.agents["gemini"])
        XCTAssertGreaterThan(cap.memoireGo, 0)
        #if os(Linux)
        XCTAssertFalse(cap.puceApple); XCTAssertFalse(cap.appleIntelligence)
        XCTAssertFalse(CerveauApple.disponibilite().ok)
        XCTAssertTrue(CerveauApple.disponibilite().raison.contains("Mac"))
        let apple = CerveauApple()
        let d = await apple.disponible()
        XCTAssertFalse(d)
        do { _ = try await apple.tour([.texte("x")], outils: FauxOutilsCerveaux(), surTexte: { _ in }); XCTFail() }
        catch let e as ErreurCerveau { XCTAssertEqual(e.sorte, .indisponible) } catch { XCTFail() }
        #endif
    }
}

final class BoiteCerveaux<T>: @unchecked Sendable {
    private var v: T
    private let verrou = NSLock()
    init(_ v: T) { self.v = v }
    var valeur: T { verrou.withLock { v } }
    func modifier(_ f: (inout T) -> Void) { verrou.lock(); f(&v); verrou.unlock() }
}

extension FauxCerveauRouteur { func changer(dispo: Bool) { self.dispo = dispo } }
