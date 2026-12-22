import Foundation

/// Le serveur local d'Orso : page iPhone, WebSocket du téléphone, Siri, app Orso, assistant (/mac)
/// et serveur MCP des agents. Portage de `application()` (app/pilote_mac.py).
///
/// Utilisation :
/// ```
/// let s = ServeurOrso(moteur: m, ressources: dossierAvecPageEtMac)
/// let port = try await s.demarrer()                // 127.0.0.1:8765
/// // réseau Tailscale intégré, plus tard : s.servir(fluxDejaOuvert, locale: false)
/// ```
public final class ServeurOrso: @unchecked Sendable {
    public let moteur: any MoteurServeur
    public let telephones = Telephones()
    /// Dossier contenant page.html et mac.html (non modifiés).
    public let ressources: URL
    public private(set) var http: ServeurHTTP!
    /// MCP : temps d'attente d'un outil avant de répondre « EN ATTENTE » (cerveau.py : ATTENTE = 90 s).
    public var attenteMCP: Double = 90
    /// MCP : battement « : attente » pendant qu'un outil travaille.
    public var battementMCP: Double = 10
    /// Fabrique du raccourci Siri (remplaçable dans les tests).
    public var fabriqueRaccourci: @Sendable (_ adresse: String, _ jeton: String) -> Data? = { a, j in Raccourci.fabriquer(adresse: a, jeton: j) }
    /// Fabrique du raccourci « OrsoIA » (IA d'Apple de l'iPhone) ; remplaçable dans les tests.
    public var fabriqueRaccourciIA: @Sendable (_ adresse: String, _ jeton: String, _ modele: ModeleIPhone) -> Data? = { a, j, m in
        Raccourci.fabriquerIA(adresse: a, jeton: j, modele: m)
    }
    /// Relais vers l'IA d'Apple de l'iPhone (réglé par l'assemblage du moteur ; nil = routes /ia fermées).
    public var relaisIA: RelaisIPhone?
    public var modeleIA: ModeleIPhone = .appareil
    let journal: @Sendable (String) -> Void
    let mcp = TachesMCP()
    let raccourcis = RaccourcisPrets()

    /// `journal` : événements techniques seulement (jamais de contenu, de jeton ni de chemin).
    public init(moteur: any MoteurServeur, ressources: URL, limites: LimitesHTTP = LimitesHTTP(),
                journal: @escaping @Sendable (String) -> Void = { _ in }) {
        self.moteur = moteur
        self.ressources = ressources
        self.journal = journal
        http = ServeurHTTP(routeur: routes(), limites: limites, journal: journal)
    }

    /// Démarre l'écoute (par défaut 127.0.0.1:8765 : Network.framework sur macOS, sockets BSD ailleurs),
    /// puis les tâches de fond du moteur. Rend le port.
    @discardableResult
    public func demarrer(hote: String = "127.0.0.1", port: UInt16 = 8765, ecouteur: (any Ecouteur)? = nil) async throws -> UInt16 {
        let e: any Ecouteur
        if let ecouteur {
            e = ecouteur
        } else {
            // sockets BSD sur macOS aussi : écoute exacte sur 127.0.0.1, transport testé de bout en bout
            // (Linux et vrais Mac). NWListener avec point local imposé refusait de démarrer sur macOS.
            e = EcouteurPOSIX(hote: hote, port: port)
        }
        let p = try http.ecouter(e, locale: true)
        journal("serveur ouvert sur le port \(p)")
        await moteur.demarrage(telephones: telephones)
        return p
    }

    /// Sert une connexion déjà ouverte (réseau Tailscale intégré). `locale: false` : les routes
    /// réservées à ce Mac la refusent.
    public func servir(_ flux: any FluxOctets, locale: Bool) async {
        await http.servir(flux, locale: locale)
    }

    public func arreter() async {
        http.arreter()
        await moteur.extinction()
    }

    // MARK: - routes

    func routes() -> Routeur {
        var r = Routeur()
        r.ajouter("GET", "/") { [unowned self] _ in self.page("page.html", csp: ServeurOrso.cspPage) }
        r.ajouter("GET", "/micro.js") { _ in
            .texte(ServeurOrso.micro, type: "text/javascript", entetes: [("Cache-Control", "no-store")])
        }
        r.ajouter("GET", "/ws") { [unowned self] q in await self.routeTelephone(q) }
        r.ajouter("POST", "/siri") { [unowned self] q in await self.siri(q) }
        r.ajouter("POST", "/session") { [unowned self] q in await self.session(q) }
        r.ajouter("POST", "/entendu") { [unowned self] q in await self.entendu(q) }
        r.ajouter("GET", "/micro_app") { [unowned self] q in await self.microApp(q) }
        r.ajouter("POST", "/raccourci") { [unowned self] q in await self.raccourciDemande(q) }
        r.ajouter("GET", "/raccourci/{code}/Orso.shortcut") { [unowned self] q in await self.raccourciFichier(q) }
        r.ajouter("POST", "/raccourci-ia") { [unowned self] q in await self.raccourciIADemande(q) }
        r.ajouter("GET", "/raccourci/{code}/OrsoIA.shortcut") { [unowned self] q in await self.raccourciFichier(q, nom: "OrsoIA.shortcut") }
        r.ajouter("GET", "/ia/demande") { [unowned self] q in await self.iaDemande(q) }
        r.ajouter("POST", "/ia/reponse") { [unowned self] q in await self.iaReponse(q) }
        r.ajouter("*", "/mcp") { [unowned self] q in await self.routeMCP(q) }
        r.ajouter("GET", "/icone.png") { _ in .donnees(Icone.png, type: "image/png") }
        if moteur.avecAssistant {
            r.ajouter("GET", "/mac") { [unowned self] q in
                guard q.depuisCeMac else { return .erreur(404) }
                return self.page("mac.html", csp: ServeurOrso.cspMac)
            }
            r.ajouter("GET", "/mac/etat") { [unowned self] q in
                guard self.autoriserAssistant(q) else { return .erreur(401) }
                let e = await self.moteur.etatAssistant(telephones: await self.telephones.nombre)
                return .json(e, entetes: [("Cache-Control", "no-store")])
            }
            r.ajouter("POST", "/mac/action") { [unowned self] q in
                guard self.autoriserAssistant(q) else { return .erreur(401) }
                let quoi = (q.json?["quoi"] ?? .nul).enTexte
                do {
                    try await self.moteur.actionAssistant(quoi)
                } catch {
                    return .erreur(500)
                }
                return .json(["ok": true])
            }
        }
        return r
    }

    static let cspPage = "default-src 'none'; img-src 'self' blob:; connect-src 'self' ws: wss:; "
        + "style-src 'unsafe-inline'; script-src 'self' 'unsafe-inline'; frame-ancestors 'none'"
    static let cspMac = "default-src 'none'; connect-src 'self'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; frame-ancestors 'none'"

    /// Page lue à chaque demande (comme avant : une page mise à jour est servie sans relancer).
    func page(_ nom: String, csp: String) -> ReponseHTTP {
        guard let d = try? Data(contentsOf: ressources.appendingPathComponent(nom)) else {
            journal("page absente des ressources")
            return .erreur(500)
        }
        return .donnees(d, type: "text/html; charset=utf-8", entetes: [
            ("Cache-Control", "no-store"), ("Referrer-Policy", "no-referrer"), ("X-Frame-Options", "DENY"),
            ("Content-Security-Policy", csp)])
    }

    /// Passage en WebSocket après vérification de la poignée de main.
    func versWebSocket(_ req: RequeteHTTP, _ f: @escaping @Sendable (ConnexionWebSocket) async -> Void) -> ReponseHTTP {
        switch PoigneeWebSocket.verifier(req) {
        case .failure(let e):
            return .erreur(e.statut, e.texte, entetes: e.entetes)
        case .success(let accept):
            var r = PoigneeWebSocket.reponse101(accept: accept)
            r.corps = .websocket(f)
            return r
        }
    }

    // MARK: - authentification

    /// Bearer ≥ 32 caractères, temps constant ; en cas d'échec, 1 s d'attente (contre les essais en rafale).
    func bearerValable(_ q: RequeteHTTP) async -> Bool {
        if Securite.jetonValable(recu: Securite.porteur(q.entetes["Authorization"]), attendu: moteur.jeton) { return true }
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        return false
    }

    /// Routes de l'app Orso : depuis ce Mac seulement, avec le jeton.
    func appOrso(_ q: RequeteHTTP) -> Bool {
        q.depuisCeMac && Securite.jetonValable(recu: Securite.porteur(q.entetes["Authorization"]), attendu: moteur.jeton)
    }

    /// Assistant : jeton, depuis ce Mac, et jamais au travers de Tailscale.
    func autoriserAssistant(_ q: RequeteHTTP) -> Bool {
        q.depuisCeMac && q.entetes["Tailscale-User-Login"] == nil
            && Securite.jetonValable(recu: Securite.porteur(q.entetes["Authorization"], retirerEspaces: false), attendu: moteur.jeton)
    }

    // MARK: - Siri

    /// Raccourci iPhone : reçoit une phrase, l'exécute, renvoie la capture d'écran (ou, avec ?voix=1, la phrase à lire).
    func siri(_ q: RequeteHTTP) async -> ReponseHTTP {
        guard await bearerValable(q) else { return .erreur(401) }
        guard let d = q.json?.objet else { return .erreur(400, "Il manque le champ texte.") }
        let phrase = ServeurOrso.couper(vrai(d["texte"]) ? d["texte"]!.enTexte : "", 2000)
        if q.requete["voix"] == "1" {
            return .json(["dire": .texte(await moteur.siriVoix(phrase))])
        }
        let jpeg = await moteur.siriImage(phrase)
        return .donnees(jpeg, type: "image/jpeg", entetes: [("Cache-Control", "no-store")])
    }

    /// `texte[:n]` en Python (points de code).
    static func couper(_ t: String, _ n: Int) -> String {
        var s = String.UnicodeScalarView()
        s.append(contentsOf: t.unicodeScalars.prefix(n))
        return String(s)
    }

    // MARK: - app Orso

    /// Raccourci clavier de l'app Orso : ouvre ou ferme la conversation, ou arrête tout.
    func session(_ q: RequeteHTTP) async -> ReponseHTTP {
        guard appOrso(q) else { return .erreur(401) }
        guard let d = q.json else { return .erreur(400) }
        let quoi = (d["quoi"] ?? .nul).enTexte
        return .json(["session": .booleen(await moteur.session(quoi))])
    }

    /// Dictée d'Apple faite par l'app Orso : le texte arrive ici, déjà transcrit.
    func entendu(_ q: RequeteHTTP) async -> ReponseHTTP {
        guard appOrso(q) else { return .erreur(401) }
        guard let d = q.json else { return .erreur(400) }
        let brut = vrai(d["texte"]) ? d["texte"]!.enTexte : ""
        let texte = ServeurOrso.couper(brut.split(whereSeparator: { $0.isWhitespace }).joined(separator: " "), 2000)
        return .json(await moteur.entendu(texte: texte, partiel: vrai(d["partiel"])))
    }

    /// Son du micro envoyé par l'app Orso quand la dictée d'Apple n'est pas possible (transcrit ici, sur le Mac).
    func microApp(_ q: RequeteHTTP) async -> ReponseHTTP {
        guard appOrso(q) else { return .erreur(401) }
        if case .failure(let e) = PoigneeWebSocket.verifier(q) { return .erreur(e.statut, e.texte, entetes: e.entetes) }
        guard await moteur.ouvrirMicroApp() else { return .erreur(503, "reconnaissance vocale absente") }
        let moteur = self.moteur
        return versWebSocket(q) { ws in
            while let m = await ws.recevoir() {
                if case .binaire(let d) = m, !d.isEmpty { await moteur.sonMicroApp(d) }
            }
            await moteur.fermerMicroApp()
        }
    }

    // MARK: - raccourci Siri

    /// La page Orso (authentifiée) demande le raccourci : fabriqué, signé, servi une fois par un lien court (5 min).
    func raccourciDemande(_ q: RequeteHTTP) async -> ReponseHTTP {
        guard await bearerValable(q) else { return .erreur(401) }
        guard let base = await moteur.adresseReseau() else {
            return .json(["erreur": "Le réseau privé n'est pas encore prêt : termine les réglages sur le Mac."])
        }
        let jeton = moteur.jeton, fabrique = fabriqueRaccourci
        let contenu = await Task.detached { fabrique(base, jeton) }.value
        guard let contenu else {
            return .json(["erreur": "Le Mac n'a pas pu signer le raccourci (il faut être connecté à iCloud sur le Mac)."])
        }
        let code = await raccourcis.deposer(contenu)
        return .json(["lien": .texte("/raccourci/\(code)/Orso.shortcut")])
    }

    func raccourciFichier(_ q: RequeteHTTP, nom: String = "Orso.shortcut") async -> ReponseHTTP {
        guard let contenu = await raccourcis.prendre(q.parametres["code"] ?? "") else {
            return .erreur(404, "Lien expiré : redemande-le depuis la page Orso.")
        }
        return .donnees(contenu, type: "application/octet-stream", entetes: [
            ("Content-Disposition", "attachment; filename=\"\(nom)\""), ("Cache-Control", "no-store")])
    }

    // MARK: - IA d'Apple par l'iPhone (raccourci « OrsoIA »)

    /// La page demande le raccourci « OrsoIA » : fabriqué et signé par le Mac, servi une fois (5 min).
    func raccourciIADemande(_ q: RequeteHTTP) async -> ReponseHTTP {
        guard await bearerValable(q) else { return .erreur(401) }
        guard relaisIA != nil else { return .json(["erreur": "L'IA d'Apple par l'iPhone n'est pas activée sur ce Mac."]) }
        guard let base = await moteur.adresseReseau() else {
            return .json(["erreur": "Le réseau privé n'est pas encore prêt : termine les réglages sur le Mac."])
        }
        let jeton = moteur.jeton, fabrique = fabriqueRaccourciIA, modele = modeleIA
        guard let contenu = await Task.detached(operation: { fabrique(base, jeton, modele) }).value else {
            return .json(["erreur": "Le Mac n'a pas pu signer le raccourci (il faut être connecté à iCloud sur le Mac)."])
        }
        let code = await raccourcis.deposer(contenu)
        return .json(["lien": .texte("/raccourci/\(code)/OrsoIA.shortcut")])
    }

    /// Le raccourci vient chercher la demande en attente (jeton Bearer). Rien en attente : texte vide.
    func iaDemande(_ q: RequeteHTTP) async -> ReponseHTTP {
        guard await bearerValable(q) else { return .erreur(401) }
        guard let relais = relaisIA else { return .erreur(404) }
        let d = await relais.prendre()     // rien en attente : texte vide, le modèle répond à vide et le Mac ignore la réponse
        journal(d == nil ? "ia iphone : rien en attente" : "ia iphone : demande prise")
        return .json(["id": .texte(d?.id ?? ""), "texte": .texte(d?.texte ?? "")], entetes: [("Cache-Control", "no-store")])
    }

    /// Le raccourci rend la réponse du modèle d'Apple.
    func iaReponse(_ q: RequeteHTTP) async -> ReponseHTTP {
        guard await bearerValable(q) else { return .erreur(401) }
        guard let relais = relaisIA else { return .erreur(404) }
        guard let d = q.json?.objet, let id = d["id"]?.texte, !id.isEmpty else { return .erreur(400, "Il manque l'identifiant.") }
        let texte = ServeurOrso.couper((d["texte"] ?? .texte("")).enTexte, 20_000)
        let ok = await relais.repondre(id: id, texte: texte)
        journal(ok ? "ia iphone : réponse reçue" : "ia iphone : réponse sans demande")
        return .json(["ok": .booleen(ok)])
    }

    /// Réduit le son à 16 kHz et l'envoie par paquets de 100 ms (inchangé).
    static let micro = """
    registerProcessor('micro',class extends AudioWorkletProcessor{
    constructor(){super();this.r=sampleRate/16000;this.p=0;this.s=0;this.n=0;this.b=new Int16Array(1600);this.i=0}
    process(e){const x=e[0][0];if(x)for(const v of x){this.s+=v;this.n++;this.p++;
    if(this.p>=this.r){this.p-=this.r;this.b[this.i++]=Math.max(-1,Math.min(1,this.s/this.n))*32767;this.s=this.n=0;
    if(this.i===1600){const c=this.b;this.port.postMessage(c.buffer,[c.buffer]);this.b=new Int16Array(1600);this.i=0}}}return true}})
    """
}

/// Raccourcis signés en attente d'être téléchargés : code à usage unique → (contenu, expiration).
actor RaccourcisPrets {
    private var prets: [String: (Data, Date)] = [:]

    func deposer(_ contenu: Data, duree: Double = 300) -> String {
        let maintenant = Date()
        prets = prets.filter { $0.value.1 >= maintenant }
        let code = Securite.jetonURL(24)
        prets[code] = (contenu, maintenant.addingTimeInterval(duree))
        return code
    }

    func prendre(_ code: String) -> Data? {
        guard let (c, fin) = prets.removeValue(forKey: code), fin >= Date() else { return nil }
        return c
    }
}
