"""Image du Mac vers l'iPhone : vidéo H.264, ou images JPEG si le téléphone ne sait pas la lire.

Le téléphone dit quelle zone il regarde et combien de pixels il peut afficher : un zoom montre
donc les vrais pixels du Mac, pas une image agrandie. Il confirme chaque image reçue : quand le
réseau ralentit, on saute des images au lieu de prendre du retard.
"""
import asyncio, io, struct, time
from concurrent.futures import ThreadPoolExecutor
from fractions import Fraction

import numpy as np
from PIL import Image

JPEG, SUITE, CLE = 0, 1, 2
ENTETE = struct.Struct(">BI4H")                 # genre, numéro, zone montrée (0 à 65535)
NIVEAUX = ((2048, 23), (1600, 26), (1200, 29), (800, 32))      # (grand côté maximal, compression)


class Encodeur:
    """Un flux H.264 sans retard : chaque image entrée ressort aussitôt."""

    def __init__(self, l, h, crf):
        import av
        self.av, self.l, self.h = av, l, h
        c = av.CodecContext.create("libx264", "w")
        c.width, c.height, c.pix_fmt, c.time_base = l, h, "yuv420p", Fraction(1, 1000)
        c.thread_count = 2
        c.options = {"preset": "ultrafast", "tune": "zerolatency", "crf": str(crf), "profile": "baseline",
                     "x264-params": "keyint=100000:repeat-headers=1:annexb=1:maxrate=12000:bufsize=6000"}
        self.c, self.n = c, 0

    def encoder(self, pixels):
        f = self.av.VideoFrame.from_ndarray(pixels, format="bgra").reformat(
            self.l, self.h, "yuv420p", interpolation="AREA")
        f.pts = self.n
        self.n += 1
        morceaux = self.c.encode(f)
        return b"".join(bytes(p) for p in morceaux), any(p.is_keyframe for p in morceaux)


def decouper(image, zone):
    """Portion de l'écran demandée, en nombre pair de pixels, et zone réellement obtenue."""
    h, l = image.shape[:2]
    x0, y0, x1, y1 = zone
    a, b = int(x0 * l), int(y0 * h)
    c, d = max(a + 32, round(x1 * l)), max(b + 32, round(y1 * h))
    c, d = min(c, l), min(d, h)
    a, b = min(a, c - 32), min(b, d - 32)
    c, d = c - (c - a) % 2, d - (d - b) % 2
    return image[b:d, a:c], (a / l, b / h, c / l, d / h)


def taille_envoi(l, h, demande, maxi):
    """Jamais plus que les vrais pixels, que l'écran du téléphone, ni que le niveau réseau."""
    r = min(1, demande[0] / l, demande[1] / h, maxi / max(l, h))
    return max(32, int(l * r) // 2 * 2), max(32, int(h * r) // 2 * 2)


class Flux:
    """L'image envoyée à un téléphone."""

    def __init__(self, ws):
        self.ws = ws
        self.fil = ThreadPoolExecutor(1)
        self.zone, self.demande, self.h264 = (0, 0, 1, 1), (1280, 1280), False
        self.encodeur, self.reglage, self.cle = None, None, True
        self.niveau, self.numero, self.partis = 0, 0, {}
        self.retard, self.calme_depuis, self.trajet = .1, time.monotonic(), 9.0
        self.change = True
        self.pret = False

    def regler(self, d):
        """Demande du téléphone : zone regardée, pixels affichables, format."""
        z = [min(max(float(v), 0), 1) for v in d["zone"]]
        if z[2] - z[0] < .02 or z[3] - z[1] < .02:
            raise ValueError("zone trop petite")
        self.zone = tuple(z)
        self.demande = tuple(min(max(int(v), 64), 4096) for v in d["px"])
        if self.h264 != bool(d.get("h264")):
            self.h264, self.encodeur = bool(d.get("h264")), None
        self.pret = self.change = True

    def confirmer(self, n):
        t = self.partis.pop(n, None)
        for k in [k for k in self.partis if k < n]:
            del self.partis[k]
        if t is None:
            return
        mesure = time.monotonic() - t
        # trajet normal de ce réseau (la 4G est lointaine sans être encombrée) : seul l'excès compte
        self.trajet = min(mesure, self.trajet * 1.002)
        self.retard = .8 * self.retard + .2 * (mesure - self.trajet)
        if self.retard > .3 and self.niveau < len(NIVEAUX) - 1:
            self.niveau, self.retard, self.calme_depuis = self.niveau + 1, .1, time.monotonic()
        elif self.retard > .12:
            self.calme_depuis = time.monotonic()
        elif self.niveau and time.monotonic() - self.calme_depuis > 8:
            self.niveau, self.calme_depuis, self.change = self.niveau - 1, time.monotonic(), True

    def fabriquer(self, image, zone, demande, h264, niveau, cle):
        bout, zone = decouper(image, zone)
        maxi, crf = NIVEAUX[niveau]
        l, h = taille_envoi(bout.shape[1], bout.shape[0], demande, maxi)
        if h264:
            if self.encodeur is None or self.reglage != (l, h, crf) or cle:
                self.encodeur, self.reglage = Encodeur(l, h, crf), (l, h, crf)
            octets, entiere = self.encodeur.encoder(np.ascontiguousarray(bout))
            return CLE if entiere else SUITE, zone, octets
        b = io.BytesIO()
        Image.fromarray(bout[:, :, 2::-1]).resize((l, h), Image.BILINEAR).save(b, "JPEG", quality=82 - 12 * niveau)
        return JPEG, zone, b.getvalue()

    async def envoyer(self, source):
        """`source()` renvoie (version, image BGRA). Tourne tant que le téléphone est là."""
        vue, finitions = -1, 0
        boucle = asyncio.get_running_loop()
        try:
            while not self.ws.closed:
                await asyncio.sleep(.012)
                version, image = source()
                if image is None or not self.pret:
                    continue
                if len(self.partis) >= 3:
                    if time.monotonic() - min(self.partis.values()) > 3:    # réponses perdues : on repart d'une image entière
                        self.partis.clear()
                        self.cle = True
                        self.niveau = min(self.niveau + 1, len(NIVEAUX) - 1)
                    continue
                if version != vue or self.change:
                    finitions = 3       # puis quelques images de finition : le texte devient net
                elif finitions and self.h264:
                    finitions -= 1
                    await asyncio.sleep(.06)
                elif self.niveau and not self.partis and time.monotonic() - self.calme_depuis > 3:
                    # plus rien à envoyer : on profite du calme pour affiner l'image
                    self.niveau, self.retard, self.calme_depuis, finitions = self.niveau - 1, 0, time.monotonic(), 2
                else:
                    continue
                vue, self.change, cle, self.cle = version, False, self.cle, False
                genre, zone, octets = await boucle.run_in_executor(
                    self.fil, self.fabriquer, image, self.zone, self.demande, self.h264, self.niveau, cle)
                if not octets:
                    continue
                self.numero += 1
                self.partis[self.numero] = time.monotonic()
                await self.ws.send_bytes(ENTETE.pack(genre, self.numero, *(round(v * 65535) for v in zone)) + octets)
        finally:
            self.fil.shutdown(wait=False)
