"""Oreille de Pilote Mac : tout se passe sur le Mac, aucun son ne part sur Internet.

1. Un détecteur repère la parole. 2. L'empreinte vocale vérifie que c'est l'utilisateur : la parole
des autres est jetée sans être transcrite. 3. La phrase est transcrite. 4. On décide si elle
s'adresse à l'outil (nom d'appel, ou suite immédiate d'un échange).
"""
import collections, hashlib, json, logging, os, re, tarfile, time, urllib.request
from pathlib import Path

from cerveau import simple

log = logging.getLogger("pilote")
BASE = "https://github.com/k2-fsa/sherpa-onnx/releases/download/"
PARAKEET = "sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8"
CAMPP = "3dspeaker_speech_campplus_sv_en_voxceleb_16k.onnx"
MODELES = {     # fichier : (adresse, empreinte SHA-256 du fichier vérifié lors de la création de l'outil)
    "silero_vad.onnx": ("asr-models/silero_vad.onnx", "9e2449e1087496d8d4caba907f23e0bd3f78d91fa552479bb9c23ac09cbb1fd6"),
    CAMPP: ("speaker-recongition-models/" + CAMPP, "98daf9bcf1c8abf3db374fec4c27a5eda7c58705bb3f180d057b085a72a88bb5"),
    PARAKEET + ".tar.bz2": ("asr-models/" + PARAKEET + ".tar.bz2", "a2bc508667e1016024d4a335627c1f3d866a0b9e70a2279fed299b18e756e3d1"),
}
SEUIL = .48             # ressemblance minimale avec la voix enregistrée (phrases d'au moins 1,2 s)
SEUIL_COURT = .42       # phrases plus courtes, et seulement dans un échange déjà ouvert
# « stop » seul est si court qu'il est souvent mal transcrit : arrêter pour rien est sans danger
ARRETS = {"stop", "top", "sto", "сто", "стоп", "stoppe", "stopp", "stock", "stops", "c'est tout", "arrete", "arretes", "arrete tout", "arrete toi",
          "arrete-toi", "stop stop", "claude stop"}
FENETRE = 10.0          # secondes pendant lesquelles on peut enchaîner sans redire le nom
SESSION = 180         # 3 minutes de silence ; une seule activation ouvre une vraie conversation


def dossier_modeles(dossier):
    """Les modèles livrés dans l'app (aucun téléchargement), sinon ceux déjà téléchargés dans `dossier`."""
    d = os.environ.get("ORSO_MODELES")
    if d and installes(d):
        return Path(d)
    return Path(dossier)


def installes(dossier):
    d = Path(dossier)
    return all((d / f).exists() for f in ("silero_vad.onnx", CAMPP, PARAKEET + "/tokens.txt"))


def installer(dossier, dire=lambda t: print(t, flush=True)):
    """Télécharge les modèles une seule fois (environ 520 Mo), puis tout marche hors ligne."""
    d = Path(dossier)
    d.mkdir(parents=True, exist_ok=True, mode=0o700)
    for nom, (adresse, attendu) in MODELES.items():
        final = d / (PARAKEET + "/tokens.txt" if nom.endswith(".bz2") else nom)
        if final.exists():
            continue
        fait = 0
        tmp, h = d / (nom + ".part"), hashlib.sha256()
        with urllib.request.urlopen(BASE + adresse, timeout=60) as r, open(tmp, "wb") as s:
            while bout := r.read(1 << 20):
                h.update(bout)
                fait += len(bout)
                if fait % (25 << 20) < len(bout):
                    dire(f"Téléchargement : {fait >> 20} Mo")
                s.write(bout)
        if h.hexdigest() != attendu:
            tmp.unlink()
            raise SystemExit(f"{nom} : fichier différent de celui attendu, installation annulée.")
        if nom.endswith(".bz2"):
            dire("Décompression…")
            with tarfile.open(tmp) as t:
                t.extractall(d, filter="data")
            tmp.unlink()
        else:
            tmp.replace(final)
    dire("Voix installée. Elle fonctionne maintenant sans Internet.")


# ------------------------------------------------------------------ à qui parle-t-on ?
# Sans redire le nom, seuls passent des ordres d'ordinateur sans ambiguïté : « passe-moi le sel » n'en est pas un
ORDRE = re.compile(r"^(?:et |puis |ensuite |maintenant )*(?:ouvre (?!la porte|la bouche|les yeux|le frigo)|lance l'appli|va sur |clique|"
                   r"montre (?:les |moi les )?(?:boutons|numeros|l'ecran)|ferme (?:la|cette) fenetre|nouvel onglet|descends$|monte$|"
                   r"volume \d|retiens que|oublie que|copie$|colle$|annule$|entree$|efface$|echap$|stop|ensuite |ecris |"
                   r"ou en es-tu|autorise$|refuse$|je refuse$|je confirme$|j'autorise$)")
# Écoute continue, comme Skydive : une demande claire faite à l'ordinateur passe sans son nom ni bouton.
# Une phrase de conversation (« tu viens ce soir ? », la vidéo, la musique) n'y ressemble pas et reste ignorée.
ORDI = re.compile(
    r"^(?:(?:oui|ouais|ok|bon|alors|euh|et|vas-y|allez)[ ,]+)*"
    r"(?:(?:est-ce que )?(?:tu peux|tu pourrais|peux-tu|pourrais-tu|tu veux|tu voudrais) |"
    r"(?:je veux que tu |je voudrais que tu |j'aimerais que tu |j'aimerais bien que tu |il faudrait que tu |"
    r"j'ai besoin que tu |je souhaite que tu |aide-moi a |aide moi a ))?"
    r"(?:ouvre|ouvres|ouvrir|ferme|fermes|fermer|quitte|quitter|lance|lances|lancer|relance|relances|"
    r"mets|met|mettes|mettre|remets|remet|coupe|coupes|couper|monte|montes|monter|baisse|baisses|baisser|"
    r"augmente|augmentes|augmenter|diminue|diminues|diminuer|reprends|reprendre|pause|cherche|cherches|chercher|"
    r"recherche|recherches|rechercher|va sur|aller sur|retourne|reviens|clique|cliques|cliquer|appuie|appuies|appuyer|"
    r"tape|tapes|taper|ecris|ecrives|ecrire|envoie|envoies|envoyer|reponds|repondes|repondre|lis-moi|affiche|affiches|"
    r"afficher|montre-moi|montres|agrandis|agrandisses|agrandir|reduis|reduises|reduire|zoome|zoomes|zoomer|"
    r"passe a|passe au|suivant|precedent|copie|copies|copier|colle|colles|coller|annule|annules|annuler|"
    r"supprime|supprimes|supprimer|efface|effaces|effacer|enregistre|enregistres|enregistrer|sauvegarde|sauvegardes|"
    r"sauvegarder|imprime|imprimes|imprimer|telecharge|telecharges|telecharger|joue|joues|jouer|arrete la|arrete le|"
    r"stoppe|range|ranges|ranger|trouve|trouves|trouver|ajoute|ajoutes|ajouter|cree|crees|creer|programme|programmes|"
    r"programmer|rappelle-moi|fais|faire|fais-moi)\b")

# « Orso il est parti », « Orso est là » : on parle DE quelqu'un, pas À l'outil
TIERS = re.compile(r"^(il|elle|ils|on|est|etait|sera|a|avait|aura|m'a|t'a|lui|et (?:moi|toi|lui|elle|sa|son)|"
                   r"tu (?!peux|pourrais|sais|dois|vas (?:sur|dans|ouvrir|chercher))|qui|vient|va (?:bien|mieux|venir|arriver)|part|parle|dit|m'a |s'|ne |n'|c'est|son|sa|ses|aussi)\b")


def prononciation(mot):
    """Squelette sonore d'un mot français : « Orsault », « or saut », « Orceau », « Orseau » -> « orso »."""
    m = re.sub(r"[^a-z]", "", simple(mot))
    m = re.sub(r"^h", "", m)        # h muet : « horseau »
    m = re.sub(r"(.)\1+", r"\1", m)  # lettres doublées : « orsaau » -> « orsau »
    m = re.sub(r"c(?=[eiy])", "s", m).replace("ss", "s").replace("eau", "o").replace("au", "o").replace("ao", "o")
    m = re.sub(r"o(?:lts?|ts?|ds?|x|s|h)$", "o", m)     # « Orsaud », « Orsot », « Orsos »
    if re.fullmatch(r"ors[oaeiu]?", m):                 # « Orsa », « Orsu »… mais pas « Orsay » (le musée)
        return "orso"
    return m


AMORCES = {"dis", "dit", "dire", "dites", "di", "d", "dine", "ok", "okay", "he", "eh", "hey", "bon", "salut", "bonjour",
           "alors", "euh", "allez", "vas-y"}


class Attention:
    """Décide si une phrase s'adresse à l'outil. Dans le doute, elle ne compte pas.
    Le nom est reconnu à sa prononciation : la transcription l'écrit souvent de travers (« Or saut, … »)."""

    def __init__(self, nom="Orso"):
        n = simple(nom)
        self.cible = prononciation(n)
        self.variantes = {n} | ({"claudes", "clode", "claud", "clot", "cloud"} if n == "claude" else set())
        # gardé pour l'orbe (« Orso, … » dit par habitude) : une expression qui reconnaît l'amorce et le nom écrits tels quels
        self.debut = re.compile(r"^(?:(?:%s)[ ,]+)*(?:%s)\b[ ,.:!?]*" % (
            "|".join(map(re.escape, AMORCES)), "|".join(map(re.escape, self.variantes))))
        self.jusqua = 0.0
        self.continu = True       # écoute continue : les demandes claires passent sans le nom

    def prolonger(self, secondes=FENETRE):
        self.jusqua = max(self.jusqua, time.monotonic() + secondes)
        if self.en_session():
            self.ouvrir_session()

    # Conversation ouverte (raccourci, ou après « Orso, … ») : comme Skydive, tout ce que tu dis est pour lui,
    # sans répéter son nom, jusqu'à SESSION secondes de silence.
    def ouvrir_session(self, secondes=None):
        self.session = time.monotonic() + (secondes or SESSION)
        self.jusqua = max(self.jusqua, self.session)

    def fermer_session(self):
        self.session = 0.0
        self.jusqua = 0.0

    def en_session(self):
        return time.monotonic() < getattr(self, "session", 0.0)

    def est_nom(self, mots):
        return bool(mots) and (prononciation(mots[0]) == self.cible or simple(mots[0]) in self.variantes or (
            len(mots) > 1 and prononciation(mots[0] + mots[1]) == self.cible))

    def longueur_nom(self, mots):
        """Nombre de mots qui forment le nom en tête de `mots` (0 si ce n'est pas le nom)."""
        if not mots:
            return 0
        if prononciation(mots[0]) == self.cible or simple(mots[0]) in self.variantes:
            return 1
        if len(mots) > 1 and prononciation(mots[0] + mots[1]) == self.cible:
            return 2
        return 0

    def couper(self, texte):
        """(nombre de mots du début à retirer, reste simplifié) si la phrase commence par le nom, sinon None."""
        mots = [re.sub(r"[ ,.:!?]+$", "", m) for m in simple(texte).split()]
        k = 0
        while k < len(mots) and mots[k] in AMORCES:
            k += 1
        n = self.longueur_nom(mots[k:])
        if not n and k and k < len(mots) and mots[k][:1] in ("r", "t", "z") and \
                prononciation(mots[k][1:]) == self.cible:
            n = 1               # liaison après l'amorce : « dit Rorso », « dis Zorso »
        if not n:
            return None
        return k + n, " ".join(mots[k + n:]).strip(" ,.:!?")

    def analyser(self, texte):
        """(adressé ?, phrase sans le nom d'appel)"""
        brut = texte.strip()
        s = simple(brut)
        if s in {"ne m'ecoute plus", "arrete de m'ecouter", "fin de conversation", "tu peux dormir", "dors"}:
            self.fermer_session()
            return False, ""
        c = self.couper(brut)
        if c:
            k, reste = c
            if simple(reste) in {"ne m'ecoute plus", "arrete de m'ecouter", "fin de conversation", "tu peux dormir", "dors"}:
                self.fermer_session()
                return False, ""
            if not reste:               # « Orso ? » tout seul : il répond présent et la conversation s'ouvre
                self.ouvrir_session()
                return True, ""
            question = brut.rstrip().endswith("?") or re.search(r"-(?:tu|vous)\b", reste)    # « Orso, m'entends-tu ? »
            if TIERS.match(reste) and not question and not reste.startswith(("tu ", "t'", "est-ce")):
                return False, ""        # « Orso est sympa » : on parle de lui, pas à lui
            self.ouvrir_session()
            return True, " ".join(brut.split()[k:]).strip(" ,.:!?")
        mots = [re.sub(r"[ ,.:!?]+$", "", m) for m in s.split()]
        for n in (1, 2):        # « …, Orso » ou « …, or saut » en fin de phrase
            if len(mots) > n and self.longueur_nom(mots[-n:]) == n:
                avant = " ".join(mots[:-n]).strip(" ,.!?")
                if ORDRE.match(avant):
                    return True, " ".join(brut.split()[:-n]).strip(" ,.!?")
        if self.en_session() and len(s.split()) >= 1:
            self.ouvrir_session()
            return True, brut.strip(" .!?")
        if time.monotonic() < self.jusqua and ORDRE.match(s):
            return True, brut.strip(" .!?")
        if self.continu and ORDI.match(s) and len(s.split()) <= 60:
            self.ouvrir_session()       # pas de nom d'appel : conversation ouverte, prolongée à chaque échange
            return True, brut.strip(" .!?")
        return False, ""


# ------------------------------------------------------------------ audio
def lisible(t):
    """Une vraie phrase en lettres latines : « У » ou un bruit transcrit ne doit jamais compter comme un ordre ni un refus."""
    lettres = [c for c in t if c.isalpha()]
    return bool(lettres) and sum(c.isascii() or "À" <= c <= "ÿ" or c in "œŒ" for c in lettres) / len(lettres) > 0.8 \
        and (len(lettres) >= 2)


def est_arret(t):
    """« stop », « stop now », « stop stop »… : un arrêt, même mal transcrit."""
    s = simple(t)
    return s in ARRETS or (len(s.split()) <= 3 and s.split()[:1] == ["stop"])


class Oreille:
    """À utiliser depuis un seul fil d'exécution. Les modèles ne se chargent qu'au premier usage."""

    def __init__(self, modeles, dossier, nom="Orso"):
        self.modeles, self.f = Path(modeles), Path(dossier) / "voix.json"
        self.f_mac = Path(dossier) / "voix_mac.json"
        self.attention = Attention(nom)
        self.pret = False
        self.voix = self.voix_mac = None
        self.attend_accord = False      # une question « oui ou non ? » attend sa réponse
        self.mac = False                # le son vient du micro du Mac (sinon, du téléphone)
        self.wakeword = None
        self.wakeword_paused = False
        self.seuil_reveil = .5
        self.notes = collections.deque(maxlen=8)    # ressemblance des dernières phrases, pour le diagnostic
        self.inscription = None
        self.direct = False         # orbe touchée : la phrase suivante est un ordre, sans nom ni contrôle de voix
        self.parle_depuis, self.partiel_le = None, 0.0
        self.en_retard, self.cout_partiel = False, .3      # le Mac traîne : les provisoires passent après la phrase
        for attr, fichier in (("voix", self.f), ("voix_mac", self.f_mac)):
            if fichier.exists():
                try:
                    setattr(self, attr, json.loads(fichier.read_text())["empreinte"])
                except (OSError, ValueError, KeyError):
                    pass

    def charger(self):
        if self.pret:
            return
        import numpy as np
        import sherpa_onnx as so
        self.np, self.so = np, so
        n, d = min(4, os.cpu_count() or 2), str(self.modeles / PARAKEET) + "/"
        self.asr = so.OfflineRecognizer.from_transducer(
            encoder=d + "encoder.int8.onnx", decoder=d + "decoder.int8.onnx", joiner=d + "joiner.int8.onnx",
            tokens=d + "tokens.txt", num_threads=n, model_type="nemo_transducer")
        self.locuteur = None            # chargé à la demande : inutile pour chaque démarrage
        self.wakeword = None
        self.wakeword_paused = False
        self.seuil_reveil = .5
        modele_reveil = self.modeles / "hey_orso.onnx"
        if not modele_reveil.is_file():
            modele_embarque = Path(__file__).resolve().parent.parent / "modeles" / "hey_orso.onnx"
            if modele_embarque.is_file():
                modele_reveil = modele_embarque
        if modele_reveil.is_file():
            try:
                from livekit.wakeword import WakeWordModel
                self.wakeword = WakeWordModel(models=[str(modele_reveil)], sample_rate=16000)
                seuil = modele_reveil.parent / "hey_orso.threshold"
                if seuil.is_file():
                    self.seuil_reveil = min(.99, max(.05, float(seuil.read_text().strip())))
                log.info("détecteur de réveil local chargé (seuil %.2f)", self.seuil_reveil)
            except Exception:
                log.exception("détecteur de réveil indisponible ; repli sur les commandes vocales")
                self.wakeword = None
        self.nouveau_vad()
        self.pret = True

    def nouveau_vad(self):
        c = self.so.VadModelConfig()
        c.silero_vad.model = str(self.modeles / "silero_vad.onnx")
        c.silero_vad.threshold = .4
        # compromis entre réactivité (0,35 s, ChatGPT) et pauses de l'utilisateur (0,55 s coupait ses phrases, journal
        # du 21/12) ; les phrases qui finissent en suspens sont en plus recollées côté moteur (phrase_inachevee)
        c.silero_vad.min_silence_duration = .6
        c.silero_vad.min_speech_duration = .1
        c.silero_vad.max_speech_duration = 20
        c.sample_rate = 16000
        self.vad = self.so.VoiceActivityDetector(c, buffer_size_in_seconds=40)
        self.reste = self.np.zeros(0, self.np.float32)
        self.passe, self.base = self.reste, 0       # son récent, pour récupérer le début des mots

    def empreinte(self, x):
        if self.locuteur is None:
            self.locuteur = self.so.SpeakerEmbeddingExtractor(self.so.SpeakerEmbeddingExtractorConfig(
                model=str(self.modeles / CAMPP), num_threads=min(2, os.cpu_count() or 1)))
        s = self.locuteur.create_stream()
        s.accept_waveform(16000, x)
        s.input_finished()
        v = self.np.array(self.locuteur.compute(s), dtype=self.np.float32)
        return v / (self.np.linalg.norm(v) or 1)

    def transcrire(self, x):
        debut = time.monotonic()
        s = self.asr.create_stream()
        # un peu de silence autour évite de perdre la première et la dernière syllabe
        blanc = self.np.zeros(3200, self.np.float32)
        s.accept_waveform(16000, self.np.concatenate([blanc, x, blanc]))
        self.asr.decode_stream(s)
        texte = s.result.text.strip()
        duree = time.monotonic() - debut
        audio = len(x) / 16000
        log.info("transcription : %.2f s pour %.2f s d'audio (RTF %.2f)", duree, audio, duree / max(audio, .01))
        return texte

    def verifier_reveil(self, scores):
        """Un mot d'appel dédié ouvre la conversation sans dépendre de la transcription Parakeet."""
        if self.wakeword is None or self.attention.en_session():
            return False
        score = float(scores.get("hey_orso", 0.0))
        if score < self.seuil_reveil:
            return False
        self.attention.ouvrir_session()
        self.wakeword.reset()
        self.wakeword_paused = True
        log.info("mot d'activation détecté indépendamment de la transcription (%.2f)", score)
        return True

    def entendre(self, octets):
        """Reçoit du son (16 kHz, mono, 16 bits). Renvoie la liste des événements."""
        self.charger()
        np = self.np
        self.reste = np.concatenate([self.reste, np.frombuffer(octets[:len(octets) // 2 * 2], np.int16).astype(np.float32) / 32768])
        self.passe = np.concatenate([self.passe, np.frombuffer(octets[:len(octets) // 2 * 2], np.int16).astype(np.float32) / 32768])
        while len(self.reste) >= 512:
            bloc = self.reste[:512]
            if self.wakeword is not None:
                if self.attention.en_session():
                    if not self.wakeword_paused:
                        self.wakeword.reset()
                        self.wakeword_paused = True
                else:
                    self.wakeword_paused = False
                    try:
                        self.verifier_reveil(self.wakeword.predict(bloc))
                    except Exception:
                        log.exception("détecteur de réveil en erreur ; désactivation et repli sur la voix classique")
                        self.wakeword = None
                        self.wakeword_paused = False
            self.vad.accept_waveform(bloc)
            self.reste = self.reste[512:]
        evts = []
        while not self.vad.empty():
            seg = self.vad.front
            debut, n = seg.start - self.base, len(seg.samples)
            self.vad.pop()
            # le détecteur réagit avec retard : on reprend 0,35 s avant et 0,2 s après
            self.parle_depuis = None
            e = self.phrase(self.passe[max(0, debut - 5600):debut + n + 3200], n / 16000)
            if e:
                evts.append(e)
        # pendant que tu parles : transcription provisoire, affichée et utilisée pour se préparer
        if self.direct and not self.en_retard and self.vad.is_speech_detected():
            if self.parle_depuis is None:
                self.parle_depuis = max(self.base, self.base + len(self.passe) - 16000)
            elif time.monotonic() - self.partiel_le > max(.8, 4 * self.cout_partiel):
                x = self.passe[self.parle_depuis - self.base:][-16000 * 6:]
                debut = time.monotonic()
                t = self.transcrire(x) if len(x) > 8000 else ""
                self.partiel_le = time.monotonic()
                self.cout_partiel = self.partiel_le - debut
                if t:
                    evts.append({"quoi": "partiel", "texte": t})
        trop = len(self.passe) - 45 * 16000
        if trop > 0:
            self.passe, self.base = self.passe[trop:].copy(), self.base + trop
        return evts

    def phrase_texte(self, texte):
        """Même décision que pour le son, quand le texte vient déjà transcrit (dictée d'Apple sur le Mac)."""
        if self.inscription is not None:
            return None
        if not texte or not lisible(texte):
            return None
        if simple(texte) in ARRETS or est_arret(texte):
            return {"quoi": "stop"}
        pour_moi, phrase = self.attention.analyser(texte)
        if not pour_moi:
            return {"quoi": "ignore", "texte": texte}
        nomme = bool(self.attention.couper(texte))
        if not nomme and not ORDI.match(simple(texte)):
            return {"quoi": "ignore", "texte": texte}       # sans audio vérifiable : pas de conversation libre
        if len(phrase.split()) > 60 and not self.attend_accord:
            return {"quoi": "ignore", "texte": texte}
        self.attention.prolonger()
        if est_arret(phrase):
            return {"quoi": "stop"}
        profil = self.voix_mac if self.mac else self.voix
        return {"quoi": "ordre", "texte": phrase, "sur": False, "inconnu": profil is None} if phrase else {"quoi": "oui"}

    def phrase(self, x, duree):
        if self.inscription is not None:
            return self.inscrire(x, duree)
        if self.direct:
            return self.ordre_direct(x, duree)
        sur = False
        note = None
        profil = self.voix_mac if self.mac else self.voix
        if profil is not None:
            note = float(self.empreinte(x) @ self.np.array(profil, dtype=self.np.float32))
            self.notes.append(round(note, 2))
        # Micro du Mac : l'empreinte de voix enregistrée sur l'iPhone ne colle pas à ce micro-là (autre son, autre
        # distance) et rejetait tout ce que tu disais. Ici, c'est le nom ou la conversation ouverte qui décident ;
        # l'empreinte ne sert qu'à rendre un « oui » plus sûr.
        if profil is None:
            # voix pas encore apprise : on obéit quand même à qui l'appelle par son nom, mais rien n'est « sûr » :
            # un « oui » parlé ne vaut jamais accord, celui-ci se donne à l'écran ou sur l'iPhone
            texte = self.transcrire(x)
            if not texte:
                return None
            if simple(texte) in ARRETS:
                return {"quoi": "stop"}
            if not lisible(texte):
                return None
            pour_moi, phrase = self.attention.analyser(texte)
            if not pour_moi:
                return {"quoi": "ignore", "texte": texte}
            nomme = bool(self.attention.couper(texte))
            if not nomme and profil is None and not ORDI.match(simple(texte)) and not self.attend_accord:
                return {"quoi": "ignore", "texte": texte}       # sans empreinte vocale, pas de conversation libre
            if not nomme and len(phrase.split()) > 60 and not self.attend_accord:
                return {"quoi": "ignore", "texte": texte}       # commande anormalement longue
            if not nomme and note is not None and note < SEUIL_COURT and duree >= 1.2:
                return {"quoi": "ignore", "texte": texte}       # suite de conversation, mais pas ta voix : quelqu'un d'autre
            self.attention.prolonger()
            if est_arret(phrase):
                return {"quoi": "stop"}
            sur = note is not None and note >= SEUIL_COURT
            return {"quoi": "ordre", "texte": phrase, "sur": sur, "inconnu": profil is None} if phrase else {"quoi": "oui"}
        else:
            if duree >= 1.2:
                if note < SEUIL:
                    return {"quoi": "autre"}                # quelqu'un d'autre : jamais transcrit
                sur = True
            elif self.attend_accord and note >= SEUIL_COURT:
                sur = True          # « oui » court, ta voix, en réponse à une question : ça compte
            elif note < SEUIL_COURT or time.monotonic() > self.attention.jusqua:
                # trop court pour reconnaître la voix : seul « stop » passe, il est sans danger
                arret = simple(self.transcrire(x)) in ARRETS
                return {"quoi": "stop"} if arret else {"quoi": "autre"}
        texte = self.transcrire(x)
        if not texte:
            return None
        if simple(texte) in ARRETS:
            return {"quoi": "stop"}
        if not lisible(texte):
            return None
        pour_moi, phrase = self.attention.analyser(texte)
        if not pour_moi:
            return {"quoi": "ignore", "texte": texte}       # montré un instant à l'écran, jamais gardé
        self.attention.prolonger()
        if est_arret(phrase):
            return {"quoi": "stop"}
        return {"quoi": "ordre", "texte": phrase, "sur": sur} if phrase else {"quoi": "oui"}

    def ordre_direct(self, x, duree):
        texte = self.transcrire(x)
        s = simple(texte)
        if s in ARRETS:
            self.direct = False
            return {"quoi": "stop"}
        if duree < (.2 if self.attend_accord else .35) or not s:
            return None             # un bruit : on continue d'écouter
        c = self.attention.couper(texte)        # « Orso, … » dit par habitude, même transcrit « Or saut, … »
        phrase = " ".join(texte.split()[c[0]:]) if c else texte
        self.direct = False
        # l'orbe permet de donner un ordre, pas d'autoriser : pour un « oui » parlé, la voix doit être la tienne
        sur = self.voix is not None and float(self.empreinte(x) @ self.np.array(self.voix, dtype=self.np.float32)) >= (
            SEUIL if duree >= 1.2 else SEUIL_COURT)
        return {"quoi": "ordre", "texte": phrase.strip(" ,.:!?") or texte, "sur": sur}

    # ---------------------------------------------------------- enregistrement de la voix
    def commencer_inscription(self):
        self.charger()
        self.nouveau_vad()
        self.inscription = []

    def inscrire(self, x, duree):
        if duree < 1.5:
            return {"quoi": "inscription", "fait": len(self.inscription), "texte": "Trop court : dis une phrase entière."}
        e = self.empreinte(x)
        if self.inscription and max(float(e @ v) for v in self.inscription) < SEUIL:
            return {"quoi": "inscription", "fait": len(self.inscription), "texte": "Voix différente ou trop de bruit : recommence cette phrase."}
        self.inscription.append(e)
        if len(self.inscription) < 4:
            return {"quoi": "inscription", "fait": len(self.inscription), "texte": f"Phrase {len(self.inscription)} sur 4 enregistrée."}
        v = sum(self.inscription)
        profil = [float(a) for a in v / self.np.linalg.norm(v)]
        fichier = self.f_mac if self.mac else self.f
        if self.mac:
            self.voix_mac = profil
        else:
            self.voix = profil
        self.inscription = None
        fd = os.open(fichier, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w") as s:
            json.dump({"empreinte": profil}, s)
        return {"quoi": "inscription", "fait": 4, "texte": "Voix enregistrée sur le Mac. Je n'écoute plus que toi."}

    def oublier_voix(self):
        self.voix = self.voix_mac = self.inscription = None
        self.f.unlink(missing_ok=True)
        self.f_mac.unlink(missing_ok=True)
