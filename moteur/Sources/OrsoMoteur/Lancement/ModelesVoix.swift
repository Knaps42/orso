import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Modèles de la voix (Silero, CAM++, Parakeet) : livrés dans l'app ; sinon téléchargés une seule fois
// (~520 Mo) dans ~/.pilote-mac/modeles, avec vérification SHA-256 (mêmes adresses et empreintes que
// app/oreille.py). Un fichier différent de celui attendu est effacé et l'installation annulée.

/// SHA-256 (FIPS 180-4), sans dépendance (CryptoKit n'existe pas sur Linux).
public struct EmpreinteSHA256 {
    private var h: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
    private var tampon: [UInt8] = []
    private var longueur: UInt64 = 0
    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2]

    public init() {}

    public mutating func ajouter(_ d: Data) {
        longueur += UInt64(d.count)
        tampon.append(contentsOf: d)
        var i = 0
        while tampon.count - i >= 64 {
            bloc(tampon, i)
            i += 64
        }
        if i > 0 { tampon.removeFirst(i) }
    }

    public mutating func finir() -> String {
        let bits = longueur &* 8
        var fin = tampon + [0x80]
        while fin.count % 64 != 56 { fin.append(0) }
        for s in stride(from: 56, through: 0, by: -8) { fin.append(UInt8(truncatingIfNeeded: bits >> UInt64(s))) }
        var i = 0
        while i < fin.count { bloc(fin, i); i += 64 }
        tampon = []
        return h.map { String(format: "%08x", $0) }.joined()
    }

    public static func hex(_ d: Data) -> String { var s = EmpreinteSHA256(); s.ajouter(d); return s.finir() }

    private mutating func bloc(_ o: [UInt8], _ debut: Int) {
        @inline(__always) func rot(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> n) | (x << (32 - n)) }
        var w = [UInt32](repeating: 0, count: 64)
        for t in 0..<16 {
            let j = debut + 4 * t
            w[t] = UInt32(o[j]) << 24 | UInt32(o[j + 1]) << 16 | UInt32(o[j + 2]) << 8 | UInt32(o[j + 3])
        }
        for t in 16..<64 {
            let s0 = rot(w[t - 15], 7) ^ rot(w[t - 15], 18) ^ (w[t - 15] >> 3)
            let s1 = rot(w[t - 2], 17) ^ rot(w[t - 2], 19) ^ (w[t - 2] >> 10)
            w[t] = w[t - 16] &+ s0 &+ w[t - 7] &+ s1
        }
        var (a, b, c, d, e, f, g, hh) = (h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7])
        for t in 0..<64 {
            let s1 = rot(e, 6) ^ rot(e, 11) ^ rot(e, 25)
            let ch = (e & f) ^ (~e & g)
            let t1 = hh &+ s1 &+ ch &+ EmpreinteSHA256.k[t] &+ w[t]
            let s0 = rot(a, 2) ^ rot(a, 13) ^ rot(a, 22)
            let maj = (a & b) ^ (a & c) ^ (b & c)
            let t2 = s0 &+ maj
            (hh, g, f, e, d, c, b, a) = (g, f, e, d &+ t1, c, b, a, t1 &+ t2)
        }
        h[0] = h[0] &+ a; h[1] = h[1] &+ b; h[2] = h[2] &+ c; h[3] = h[3] &+ d
        h[4] = h[4] &+ e; h[5] = h[5] &+ f; h[6] = h[6] &+ g; h[7] = h[7] &+ hh
    }
}

/// Téléchargement d'un fichier vers un fichier local (remplaçable dans les essais).
public protocol Telechargeur: Sendable {
    func telecharger(_ url: URL, vers fichier: URL) async throws
}

/// URLSession éphémère (ni cache, ni cookies), fichier écrit directement à sa place.
public struct TelechargeurURLSession: Telechargeur {
    public init() {}
    public func telecharger(_ url: URL, vers fichier: URL) async throws {
        let session = URLSession(configuration: .ephemeral)
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            session.downloadTask(with: url) { tmp, rep, err in
                if let err { return c.resume(throwing: err) }
                guard let tmp, (rep as? HTTPURLResponse)?.statusCode == 200 else {
                    return c.resume(throwing: ErreurOutil("téléchargement refusé (HTTP \((rep as? HTTPURLResponse)?.statusCode ?? 0))"))
                }
                do {
                    try? FileManager.default.removeItem(at: fichier)
                    try FileManager.default.moveItem(at: tmp, to: fichier)
                    c.resume()
                } catch { c.resume(throwing: error) }
            }.resume()
        }
        session.finishTasksAndInvalidate()
    }
}

/// Vrai au premier appel de `premiere()`, faux ensuite (sûr entre fils).
public final class UneSeuleFois: @unchecked Sendable {
    private let v = NSLock()
    private var fait = false
    public init() {}
    public func premiere() -> Bool { v.withLock { defer { fait = true }; return !fait } }
}

public enum ModelesVoix {
    public static let BASE = "https://github.com/k2-fsa/sherpa-onnx/releases/download/"
    public static let PARAKEET = "sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8"
    public static let CAMPP = "3dspeaker_speech_campplus_sv_en_voxceleb_16k.onnx"
    /// fichier, adresse (après BASE), empreinte SHA-256 — identiques à app/oreille.py.
    public static let LISTE: [(nom: String, adresse: String, empreinte: String)] = [
        ("silero_vad.onnx", "asr-models/silero_vad.onnx", "9e2449e1087496d8d4caba907f23e0bd3f78d91fa552479bb9c23ac09cbb1fd6"),
        (CAMPP, "speaker-recongition-models/" + CAMPP, "98daf9bcf1c8abf3db374fec4c27a5eda7c58705bb3f180d057b085a72a88bb5"),
        (PARAKEET + ".tar.bz2", "asr-models/" + PARAKEET + ".tar.bz2", "a2bc508667e1016024d4a335627c1f3d866a0b9e70a2279fed299b18e756e3d1"),
    ]

    /// Voix d'Orso choisie par l'utilisateur : Piper fr_FR UPMC (locuteur 0, « jessica »), ≈ 77 Mo,
    /// téléchargée au premier lancement depuis les modèles officiels de sherpa-onnx (empreinte vérifiée).
    public static let PIPER = "vits-piper-fr_FR-upmc-medium"
    public static let LISTE_PIPER: [(nom: String, adresse: String, empreinte: String)] = [
        (PIPER + ".tar.bz2", "tts-models/" + PIPER + ".tar.bz2", "e9830a331a16f6cc5ef3116a287065e015d3495c3f56b974889a266da7f89a7f"),
    ]

    /// Fichiers indispensables d'un modèle décompressé et leur taille minimale en octets : un dossier
    /// tronqué (coupure pendant la décompression, disque plein…) n'est jamais considéré comme installé.
    public static let ESSENTIELS: [String: [(fichier: String, taille: Int)]] = [
        PIPER: [("tokens.txt", 100), ("fr_FR-upmc-medium.onnx", 50_000_000)],
        PARAKEET: [("tokens.txt", 1_000), ("encoder.int8.onnx", 400_000_000),
                   ("decoder.int8.onnx", 5_000_000), ("joiner.int8.onnx", 2_000_000)],
    ]

    /// Le modèle décompressé `dossier` est-il complet (présence ET taille minimale de chaque fichier) ?
    /// Modèle inconnu de `ESSENTIELS` : `tokens.txt` non vide suffit.
    public static func complet(_ dossier: URL) -> Bool {
        let liste = ESSENTIELS[dossier.lastPathComponent] ?? [("tokens.txt", 1)]
        return liste.allSatisfy { e in
            let a = try? FileManager.default.attributesOfItem(atPath: dossier.appendingPathComponent(e.fichier).path)
            return ((a?[.size] as? NSNumber)?.intValue ?? 0) >= e.taille
        }
    }

    /// Dossier du modèle Piper s'il est complet (dans l'app, sinon téléchargé), nil sinon.
    public static func piper(livres: URL, telecharges: URL) -> URL? {
        for d in [livres, telecharges] {
            let m = d.appendingPathComponent(PIPER)
            if complet(m) { return m }
        }
        return nil
    }

    /// Télécharge la voix Piper si elle manque ; retire les données espeak du paquet (Orso livre les siennes).
    public static func installerPiper(dans d: URL, telechargeur: Telechargeur = TelechargeurURLSession(),
                                      avance: @Sendable (String) -> Void = { _ in }) async throws -> URL {
        try await installer(dans: d, liste: LISTE_PIPER, telechargeur: telechargeur, avance: avance)
        let m = d.appendingPathComponent(PIPER)
        try? FileManager.default.removeItem(at: m.appendingPathComponent("espeak-ng-data"))
        return m
    }

    /// Les modèles livrés dans l'app s'ils sont complets, sinon ceux téléchargés dans `telecharges`.
    public static func dossier(livres: URL, telecharges: URL) -> URL {
        Oreille.installes(livres) ? livres : telecharges
    }

    public static func empreinte(_ f: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: f)
        defer { try? h.close() }
        var s = EmpreinteSHA256()
        while let d = try h.read(upToCount: 1 << 20), !d.isEmpty { s.ajouter(d) }
        return s.finir()
    }

    /// Télécharge ce qui manque, vérifie chaque fichier, décompresse Parakeet. `avance` reçoit des phrases courtes.
    public static func installer(dans d: URL, liste: [(nom: String, adresse: String, empreinte: String)] = LISTE,
                                 base: String = BASE, telechargeur: Telechargeur = TelechargeurURLSession(),
                                 avance: @Sendable (String) -> Void = { _ in }) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: d, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for (i, m) in liste.enumerated() {
            let archive = m.nom.hasSuffix(".tar.bz2")
            let final = archive ? d.appendingPathComponent(String(m.nom.dropLast(8))) : d.appendingPathComponent(m.nom)
            if archive ? complet(final) : fm.fileExists(atPath: final.path) { continue }
            // modèle abîmé ou incomplet : effacé, puis retéléchargé
            if fm.fileExists(atPath: final.path) { try? fm.removeItem(at: final) }
            guard let url = URL(string: base + m.adresse) else { throw ErreurOutil("adresse invalide") }
            avance("Téléchargement \(i + 1) sur \(liste.count)…")
            let tmp = d.appendingPathComponent(m.nom + ".part")
            try? fm.removeItem(at: tmp)
            do { try await telechargeur.telecharger(url, vers: tmp) } catch {
                try? fm.removeItem(at: tmp)
                throw error
            }
            guard (try? empreinte(tmp)) == m.empreinte else {
                try? fm.removeItem(at: tmp)
                throw ErreurOutil("\(m.nom) : fichier différent de celui attendu, installation annulée.")
            }
            if archive {
                avance("Décompression…")
                // décompressé à part, puis renommé d'un coup : jamais de dossier à moitié rempli à sa place
                let etape = d.appendingPathComponent(".decompression-\(UUID().uuidString)", isDirectory: true)
                defer { try? fm.removeItem(at: etape); try? fm.removeItem(at: tmp) }
                try fm.createDirectory(at: etape, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let tar = ["/usr/bin/tar", "/bin/tar", "/usr/local/bin/tar"].first { fm.isExecutableFile(atPath: $0) } ?? "/usr/bin/tar"
                let r = await LanceurSysteme().executer(CommandeLancee(executable: tar, arguments: ["-xjf", tmp.path, "-C", etape.path],
                                                                       environnement: ["PATH": "/usr/bin:/bin:/usr/local/bin"], dossier: etape.path), delai: 600)
                let extrait = etape.appendingPathComponent(final.lastPathComponent)
                guard r.code == 0, complet(extrait) else { throw ErreurOutil("décompression impossible de \(m.nom)") }
                try? fm.removeItem(at: final)
                try fm.moveItem(at: extrait, to: final)
            } else {
                try? fm.removeItem(at: final)
                try fm.moveItem(at: tmp, to: final)
            }
        }
        avance("Voix installée. Elle fonctionne maintenant sans Internet.")
    }
}
