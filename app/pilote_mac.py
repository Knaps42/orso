#!/usr/bin/env python3
"""Pilote Mac : voir et contrôler son Mac depuis son téléphone, à la main ou avec Claude.

Le serveur n'écoute que sur cette machine (127.0.0.1). L'accès depuis le téléphone
passe par Tailscale, un réseau privé chiffré. Ne jamais l'exposer sur Internet.
"""
import argparse, asyncio, atexit, base64, collections, difflib, getpass, hmac, io, json, logging, os, re, secrets
import platform, shutil, subprocess, sys, tempfile, threading, time, unicodedata
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from urllib.parse import quote_plus, urlsplit

import mss
import numpy as np
from aiohttp import WSMsgType, web
from PIL import Image, ImageChops, ImageDraw, ImageFont

from confidentialite import (ALLOW, D1, D2, D3, DENY, DataTransferRequest,
                             Politique, diagnostic_actif, installer_journal)
from cerveau import PATIENCE, Cerveau, Erreur, Memoire, REQUIS, duree, mcp, trouver_claude
from ecran import SANS_REF, Recettes, Vue, libelle, verifier_etapes
from assistant import Assistant, action, etat as etat_mac, page_mac
from oreille import ORDI, Oreille, dossier_modeles, installer, installes
from video import Flux

MAC = sys.platform == "darwin"
ICI = Path(__file__).resolve().parent
DOSSIER = Path.home() / ".pilote-mac"
LARGEUR_MAX = 1280          # grand côté des images envoyées à l'IA
SANS_EFFET = {"wait", "mouse_move"}
# Boutons dont le nom impose une confirmation, même sur ordre direct
# actions qui engagent (envoyer, payer, supprimer…) : mots entiers, pas « Continuer », « Pays » ou « Virtuel »
SENSIBLE = re.compile(r"\b(supprim\w*|effac\w*|envo[iy]\w*|pay(?:er|ez|e|ment|ments)|achet\w*|acheter|achat|paiement|commander|passer (?:la )?commande|"
                      r"publi(?:er|ez|cation)|virement\w*|erase|delete\w*|send|buy|purchase|order|pay|submit|soumettre|"
                      r"desinstall\w*|uninstall|installer|reinitialis\w*|reset|vider|empty|trash|corbeille|signer|deconnect\w*|log ?out|quitter|quit|"
                      r"autoriser|allow|remplacer|replace|ecraser|retirer|remove|partager|share|resili\w*|formater|format|"
                      r"transf[eé]rer|transfer|discard|don't save|ne pas enregistrer)\b")
NEGATION = re.compile(r"\b(ne|pas|non|sans|not|no|don't|dont|never|jamais)\b")
log = logging.getLogger("pilote")

class Interrompu(Exception):
    """L'utilisateur a appuyé sur Stop."""


class AConfirmer(Exception):
    """Ordre direct sensible : il faut un accord explicite. Garde l'élément exact visé."""

    def __init__(self, nom, element=None):
        super().__init__(nom)
        self.element = element


PREPARES = set()


def ax_lire(el, attribut):
    import ApplicationServices as A
    err, v = A.AXUIElementCopyAttributeValue(el, attribut, None)
    return v if err == 0 else None


def appli_active():
    """(élément Accessibilité, pid) de l'appli au premier plan."""
    import ApplicationServices as A
    import Quartz as Q
    fenetres = [w for w in Q.CGWindowListCopyWindowInfo(
        Q.kCGWindowListOptionOnScreenOnly | Q.kCGWindowListExcludeDesktopElements, 0) or []
        if w.get("kCGWindowLayer") == 0 and w.get("kCGWindowAlpha", 1) > 0]
    app, pid = ax_lire(A.AXUIElementCreateSystemWide(), "AXFocusedApplication"), None
    if app is not None:
        err, pid = A.AXUIElementGetPid(app, None)
        pid = None if err else pid
    if pid is None:
        if not fenetres:
            return None, None
        pid = fenetres[0]["kCGWindowOwnerPID"]
        app = A.AXUIElementCreateApplication(pid)
    A.AXUIElementSetMessagingTimeout(app, 1.0)
    if pid not in PREPARES:     # une seule fois par appli
        PREPARES.add(pid)
        A.AXUIElementSetAttributeValue(app, "AXManualAccessibility", True)      # applis Electron
        nom = next((str(w.get("kCGWindowOwnerName", "")) for w in fenetres if w["kCGWindowOwnerPID"] == pid), "")
        if re.search(r"Chrom|Brave|Edge|Opera|Vivaldi|Arc", nom):
            A.AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface", True)
    return app, pid


def dialogue_mac():
    """Vrai si une boîte de dialogue attend : Entrée y déclencherait le bouton par défaut."""
    app, _ = appli_active()
    f = ax_lire(app, "AXFocusedWindow") if app is not None else None
    if f is None:
        return False
    return (ax_lire(f, "AXRole") == "AXSheet" or ax_lire(f, "AXSubrole") in ("AXDialog", "AXSystemDialog")
            or any(ax_lire(e, "AXRole") == "AXSheet" for e in ax_lire(f, "AXChildren") or []))


def nom_sous_mac(x, y):
    """Nom du bouton situé à ce point de l'écran."""
    import ApplicationServices as A
    err, el = A.AXUIElementCopyElementAtPosition(A.AXUIElementCreateSystemWide(), x, y, None)
    noms = []
    for _ in range(4):          # le point peut tomber sur l'icône ou le texte d'un bouton
        if err or el is None:
            break
        for a in ("AXTitle", "AXDescription"):
            v = ax_lire(el, a)
            if isinstance(v, str) and v.strip():
                noms.append(v.strip()[:80])
        role = ax_lire(el, "AXRole")
        if role == "AXStaticText":
            v = ax_lire(el, "AXValue")
            if isinstance(v, str):
                noms.append(v.strip()[:80])
        if role in ("AXButton", "AXLink", "AXMenuItem", "AXMenuButton", "AXWindow", "AXWebArea"):
            break
        el = ax_lire(el, "AXParent")
    return " ".join(noms)


MOTS_PRIVES = ["1password", "bitwarden", "dashlane", "lastpass", "keepass", "keepassxc", "mots de passe", "passwords",
               "trousseau", "keychain", "banque", "bank", "banking", "paypal", "wallet", "portefeuille", "ledger", "impots",
               "ameli", "doctolib", "navigation privee", "private browsing", "incognito", "inprivate",
               "installer pilote mac", "terminal", "iterm2", "iterm", "warp", "editeur de script", "script editor", "centre de notifications",
               "notification center", "notificationcenter"]


def mots_prives():
    """Liste modifiable par l'utilisateur dans ~/.pilote-mac/prive.txt (un mot par ligne)."""
    f = DOSSIER / "prive.txt"
    if not f.exists():
        DOSSIER.mkdir(mode=0o700, exist_ok=True)
        f.write_text("\n".join(MOTS_PRIVES) + "\n", "utf-8")
    return [simplifier(x) for x in f.read_text("utf-8").splitlines() if x.strip()]


def fenetres_mac():
    """Fenêtres visibles, de l'avant vers l'arrière : (nom et titre, x, y, largeur, hauteur)."""
    import Quartz as Q
    return [(f"{w.get('kCGWindowOwnerName', '')} {w.get('kCGWindowName', '') or ''}", b["X"], b["Y"], b["Width"], b["Height"],
             w.get("kCGWindowLayer", 0))
            for w in Q.CGWindowListCopyWindowInfo(
                Q.kCGWindowListOptionOnScreenOnly | Q.kCGWindowListExcludeDesktopElements, 0) or []
            if w.get("kCGWindowLayer", 0) < 1000 and w.get("kCGWindowAlpha", 1) > 0 and (b := w.get("kCGWindowBounds"))]


def nom_actif_mac():
    """Appli et fenêtre qui reçoivent vraiment le clavier (plus à jour que l'ordre des fenêtres)."""
    app, _ = appli_active()
    if app is None:
        return ""
    f = ax_lire(app, "AXFocusedWindow")
    return f"{ax_lire(app, 'AXTitle') or ''} {(ax_lire(f, 'AXTitle') if f is not None else '') or ''}"


def elements_mac():
    """Éléments cliquables de la fenêtre active, lus par l'API Accessibilité de macOS (sans IA)."""
    import ApplicationServices as A
    app, _ = appli_active()
    if app is None:
        return []
    lire = ax_lire
    roles = {"AXButton": "bouton", "AXLink": "lien", "AXTextField": "champ", "AXTextArea": "champ",
             "AXSearchField": "champ", "AXComboBox": "liste", "AXPopUpButton": "liste", "AXCheckBox": "case",
             "AXRadioButton": "choix", "AXMenuItem": "menu", "AXMenuBarItem": "menu", "AXMenuButton": "menu",
             "AXTab": "onglet", "AXDisclosureTriangle": "bouton", "AXSlider": "curseur", "AXCell": "case de liste",
             "AXRow": "ligne"}
    attributs = ["AXRole", "AXTitle", "AXDescription", "AXPosition", "AXSize", "AXChildren", "AXValue",
                 "AXPlaceholderValue", "AXEnabled"]
    fenetre = lire(app, "AXFocusedWindow") or (lire(app, "AXWindows") or [None])[0]
    file = collections.deque((x, None) for x in (fenetre, lire(app, "AXMenuBar")) if x is not None)
    trouves, vus, fin = [], 0, time.monotonic() + 2.5
    while file and vus < 4000 and len(trouves) < 250 and time.monotonic() < fin:
        el, parent = file.popleft()
        vus += 1
        err, v = A.AXUIElementCopyMultipleAttributeValues(el, attributs, 0, None)
        if err or not v:
            continue
        role, titre, desc, pos, taille, enfants, valeur, invite, actif = v
        texte = lambda x: " ".join(x.split()) if isinstance(x, str) else ""
        if role == "AXStaticText" and parent is not None and not parent["nom"]:
            parent["nom"] = texte(valeur)[:80] or texte(titre)[:80]
        if role in roles:
            ok1, p = A.AXValueGetValue(pos, A.kAXValueCGPointType, None) if pos is not None else (False, None)
            ok2, t = A.AXValueGetValue(taille, A.kAXValueCGSizeType, None) if taille is not None else (False, None)
            # la valeur d'un champ (donc un mot de passe) n'est jamais lue ici
            nom = texte(titre) or texte(desc) or texte(invite)
            if ok1 and ok2 and t.width > 3 and t.height > 3 and not (isinstance(actif, int) and not actif):
                parent = {"nom": nom[:80], "role": roles[role], "x": p.x, "y": p.y, "l": t.width, "h": t.height}
                trouves.append(parent)
        if isinstance(enfants, (list, tuple)) or hasattr(enfants, "objectAtIndex_"):
            if role != "AXMenuBarItem":
                file.extend((e, parent) for e in enfants)
    return trouves


def arbre_mac(limite=2500, delai=2.0):
    """Fenêtre active lue par l'API Accessibilité, dans l'ordre de lecture : (appli, fenêtre, nœuds bruts).
    La valeur d'un champ de mot de passe n'est jamais lue."""
    import ApplicationServices as A
    app, pid = appli_active()
    if app is None:
        return "", "", []
    ouvrir_contenu_web(app, pid)
    fenetre = ax_lire(app, "AXFocusedWindow") or (ax_lire(app, "AXWindows") or [None])[0]
    attributs = ["AXRole", "AXSubrole", "AXTitle", "AXDescription", "AXValue", "AXPlaceholderValue", "AXPosition",
                 "AXSize", "AXChildren", "AXEnabled", "AXFocused"]
    texte = lambda x: " ".join(x.split()) if isinstance(x, str) else ""
    pile = [(fenetre, None)] if fenetre is not None else []
    if ax_lire(app, "AXMenuBar") is not None:
        pile.insert(0, (ax_lire(app, "AXMenuBar"), None))
    cadre = None            # seul ce qui est visible dans la fenêtre est lu : plus rapide, et moins de données envoyées
    if fenetre is not None:
        pos, taille = ax_lire(fenetre, "AXPosition"), ax_lire(fenetre, "AXSize")
        ok1, p0 = A.AXValueGetValue(pos, A.kAXValueCGPointType, None) if pos is not None else (False, None)
        ok2, t0 = A.AXValueGetValue(taille, A.kAXValueCGSizeType, None) if taille is not None else (False, None)
        if ok1 and ok2:
            cadre = (p0.x, p0.y, p0.x + t0.width, p0.y + t0.height)
    bruts, fin = [], time.monotonic() + delai
    while pile and len(bruts) < limite and time.monotonic() < fin:
        el, parent = pile.pop()
        err, v = A.AXUIElementCopyMultipleAttributeValues(el, attributs, 0, None)
        if err or not v:
            continue
        role, sous, titre, desc, valeur, invite, pos, taille, enfants, actif, focus = v
        if not isinstance(role, str):
            continue
        ok1, p = A.AXValueGetValue(pos, A.kAXValueCGPointType, None) if pos is not None else (False, None)
        ok2, t = A.AXValueGetValue(taille, A.kAXValueCGSizeType, None) if taille is not None else (False, None)
        secret = role == "AXSecureTextField" or sous == "AXSecureTextField"
        if isinstance(valeur, bool) or isinstance(valeur, int):
            valeur = str(int(valeur))
        visible = ok1 and ok2 and t.width > 2 and t.height > 2
        if visible and cadre and role not in ("AXMenuBarItem", "AXMenuItem", "AXMenuBar", "AXMenu") and (
                p.x + t.width < cadre[0] or p.x > cadre[2] or p.y + t.height < cadre[1] or p.y > cadre[3]):
            continue            # hors de la fenêtre (page défilée, liste longue) : ni lu, ni envoyé
        if visible or role in ("AXMenuBarItem", "AXMenuItem"):
            i = len(bruts)
            bruts.append({"ax": "AXSecureTextField" if secret else role, "nom": texte(titre) or texte(desc) or texte(invite),
                          "valeur": None if secret else (texte(valeur)[:300] if isinstance(valeur, str) else None),
                          "x": p.x if ok1 else 0, "y": p.y if ok1 else 0, "l": t.width if ok2 else 0, "h": t.height if ok2 else 0,
                          "parent": parent, "focus": focus is True or focus == 1, "secret": secret,
                          "inactif": actif is False or actif == 0, "el": el})
        else:
            i = parent
        if (isinstance(enfants, (list, tuple)) or hasattr(enfants, "objectAtIndex_")) and role != "AXMenuBarItem":
            pile.extend((e, i) for e in reversed(list(enfants)))
    titre_app = texte(ax_lire(app, "AXTitle"))
    titre_fen = texte(ax_lire(fenetre, "AXTitle")) if fenetre is not None else ""
    return titre_app, titre_fen, bruts


NON_PRIS_EN_CHARGE = (-25206, -25205, -25212)     # action ou attribut absents : la souris peut prendre le relais


WEB_OUVERT = set()


def ouvrir_contenu_web(app, pid):
    """Chrome, Brave, Edge, les applis Electron et Firefox n'exposent le contenu de leurs pages qu'à un lecteur d'écran :
    on le leur demande, une fois par appli (comme le fait VoiceOver). Sans effet ailleurs."""
    if pid in WEB_OUVERT:
        return
    WEB_OUVERT.add(pid)
    import ApplicationServices as A
    for attribut in ("AXManualAccessibility", "AXEnhancedUserInterface"):
        try:
            A.AXUIElementSetAttributeValue(app, attribut, True)
        except Exception:
            pass
    time.sleep(.3)


def presser_mac_ou_rien(el, action):
    """Vrai : fait. Faux : l'appli ne propose pas cette action (repli souris permis).
    Toute autre erreur lève : l'appli a peut-être agi quand même, on ne recommence pas à l'aveugle.
    action None : donne le focus, et vérifie qu'il est bien pris."""
    if not MAC or el is None:
        return False
    import ApplicationServices as A
    if action is None:
        if A.AXUIElementSetAttributeValue(el, "AXFocused", True) != 0:
            return False
        time.sleep(.08)
        return ax_lire(el, "AXFocused") in (True, 1)
    err = A.AXUIElementPerformAction(el, action)
    if err == 0:
        return True
    if err in NON_PRIS_EN_CHARGE:
        return False
    raise ValueError("l'appli n'a pas confirmé l'action (elle a pu la faire quand même) : relis l'écran avant de recommencer")


def sous_le_point_mac(el, x, y):
    """Vrai si le point (x, y) tombe bien sur cet élément (ou sur ce qu'il contient)."""
    import ApplicationServices as A
    import CoreFoundation as CF
    err, h = A.AXUIElementCopyElementAtPosition(A.AXUIElementCreateSystemWide(), x, y, None)
    for _ in range(8):
        if err or h is None:
            return False
        if CF.CFEqual(h, el):
            return True
        h = ax_lire(h, "AXParent")
    return False


class VoyantMac:
    """Le voyant à l'écran du Mac (voyant.py) et la voix du Mac (say). Sans effet hors Mac."""

    def __init__(self):
        self.p, self.voix, self.parole, self.udp = None, None, None, None
        if not MAC:
            return
        app = os.environ.get("ORSO_VOYANT", "")
        if app.startswith("app:"):         # l'app Orso dessine la bulle elle-même (déplaçable, animée)
            import socket
            self.udp = (socket.socket(socket.AF_INET, socket.SOCK_DGRAM), ("127.0.0.1", int(app[4:])))
        try:
            if self.udp:
                raise StopIteration
            self.p = subprocess.Popen([sys.executable, str(Path(__file__).with_name("voyant.py"))], stdin=subprocess.PIPE,
                                      stdout=subprocess.DEVNULL, stderr=open(DOSSIER / "voyant.log", "ab"), text=True)
        except StopIteration:
            pass
        except Exception:
            log.exception("voyant")
        self.voix_fr = []
        try:        # les voix françaises installées, les plus naturelles d'abord (Premium, puis Améliorée)
            voix = [re.split(r"\s{2,}", l.strip())[0] for l in subprocess.run(
                ["say", "-v", "?"], capture_output=True, text=True, timeout=10).stdout.splitlines() if "fr_FR" in l]
            voix.sort(key=lambda v: (not re.search(r"(?i)premium", v), not re.search(r"(?i)enhanced|améliorée|qualité", v),
                                     not v.startswith(("Thomas", "Audrey", "Amélie"))))
            self.voix_fr = voix
            choisie = (DOSSIER / "voix.txt").read_text().strip() if (DOSSIER / "voix.txt").exists() else ""
            self.voix = choisie if choisie in voix else (voix[0] if voix else None)
        except Exception:
            self.voix = None

    def choisir(self, mot=""):
        """Change la voix : « Audrey », « Thomas », « féminine », « masculine », ou la suivante. Renvoie son nom."""
        if not self.voix_fr:
            return None
        s = simplifier(mot)
        if s in ("feminine", "de femme", "femme"):
            s = "audrey"
        elif s in ("masculine", "d'homme", "homme"):
            s = "thomas"
        trouvees = [v for v in self.voix_fr if s and s in simplifier(v)]
        if trouvees:
            self.voix = trouvees[0]
        else:
            i = self.voix_fr.index(self.voix) if self.voix in self.voix_fr else -1
            self.voix = self.voix_fr[(i + 1) % len(self.voix_fr)]
        (DOSSIER / "voix.txt").write_text(self.voix)
        return self.voix

    def envoyer(self, **m):
        if getattr(self, "udp", None):
            try:
                self.udp[0].sendto(json.dumps(m, ensure_ascii=False).encode()[:60000], self.udp[1])
            except OSError:
                pass
            return
        if not self.p or self.p.poll() is not None:
            return
        try:
            self.p.stdin.write(json.dumps(m, ensure_ascii=False) + "\n")
            self.p.stdin.flush()
        except (OSError, ValueError):
            self.p = None

    def dire(self, texte):
        if not MAC:
            return
        self.taire()
        texte = re.sub(r"[*_`#>\[\]]", "", texte)[:600]
        try:
            self.parole = subprocess.Popen(["say", *(["-v", self.voix] if self.voix else []), "--", texte],
                                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        except OSError:
            self.parole = None

    def taire(self):
        if self.parole and self.parole.poll() is None:
            self.parole.terminate()

    def parle(self):
        return bool(self.parole and self.parole.poll() is None)

    def fermer(self):
        self.taire()
        if self.p and self.p.poll() is None:
            try:
                self.p.stdin.close()
            except OSError:
                pass


class SortieMac:
    """Ce que l'oreille dit du micro du Mac : vers le voyant plutôt que vers un téléphone."""

    def __init__(self, pilote):
        self.pilote, self.prevenu = pilote, False

    async def send_json(self, m):
        p = self.pilote
        if m.get("t") != "voix":
            return
        q = m.get("quoi")
        if q == "partiel":
            p.voyant.envoyer(etat="ecoute", texte="« " + m["texte"][-56:] + " »")
        elif q == "ordre":
            p.canal_voix = "mac"
            p.voyant.envoyer(etat="reflechit", texte="« " + m["texte"][:56] + " »")
            if m.get("inconnu") and not self.prevenu:
                self.prevenu = True
                p.voyant.envoyer(bulle="Astuce : dis « Orso, apprends ma voix » pour que je n'obéisse qu'à toi.", qui="systeme")
        elif q == "oui":
            p.voyant.envoyer(etat="ecoute", texte="Oui ? Je t'écoute.")
        elif q == "ignore":     # 5 dernières, en mémoire : seul « !etat » du canal d'essai les montre, pour le diagnostic
            if not hasattr(p, "entendus"):
                p.entendus = collections.deque(maxlen=5)
            p.entendus.append(m.get("texte", "")[:60])
        elif q == "inscription":
            p.voyant.envoyer(etat="ecoute", bulle=m.get("texte", ""), qui="systeme")
            if m.get("fait") == 4:
                p.voyant.dire("C'est bon, je reconnais ta voix. Je n'obéirai plus qu'à toi.")
        elif q == "erreur":
            p.voyant.envoyer(bulle=m.get("texte", "Micro du Mac indisponible."), qui="systeme")


def autorisations_mac(demander=True):
    """(accessibilité, enregistrement de l'écran) pour le programme qui lance Pilote. Demande si besoin."""
    if not MAC:
        return True, True
    import ApplicationServices as A
    import Quartz as Q
    ax = A.AXIsProcessTrustedWithOptions({A.kAXTrustedCheckOptionPrompt: bool(demander)})
    ecran = Q.CGPreflightScreenCaptureAccess()
    if not ecran and demander:
        Q.CGRequestScreenCaptureAccess()
    return bool(ax), bool(ecran)


_ECRAN_VU = [0.0, False]


def autorisation_manquante(outil):
    """Phrase à dire si macOS bloque encore ce dont l'outil a besoin, sinon None. Jamais « aucune fenêtre » par erreur."""
    if not MAC or outil in ("demander_accord", "se_souvenir", "chercher"):
        return None
    import ApplicationServices as A
    if not A.AXIsProcessTrusted():
        return ("macOS ne m'autorise pas encore à lire et contrôler les fenêtres. Clique sur l'icône Orso en haut à droite, "
                "« Réglages et iPhone… », puis « Autoriser » à « Cliquer et taper pour toi ».")
    if outil in ("voir", "zoomer", "agir"):
        if time.monotonic() - _ECRAN_VU[0] > 15:        # lu dans un processus neuf : le nôtre garde l'ancienne réponse
            code = "import Quartz;print(int(Quartz.CGPreflightScreenCaptureAccess()))"
            try:
                r = subprocess.run([sys.executable, "-c", code], capture_output=True, text=True, timeout=15).stdout.strip()
            except subprocess.SubprocessError:
                r = "0"
            _ECRAN_VU[:] = [time.monotonic(), r == "1"]
        if not _ECRAN_VU[1]:
            return ("macOS ne m'autorise pas encore à voir l'écran : je ne vois que le fond d'écran. Icône Orso, "
                    "« Réglages et iPhone… », puis « Autoriser » à « Voir l'écran ».")
    return None


# ------------------------------------------------------------------ écran, souris, clavier
class Machine:
    """À créer dans le fil principal : macOS exige d'y lire la disposition du clavier."""

    def __init__(self):
        from pynput import keyboard, mouse
        self.K, self.M = keyboard, mouse
        self.clavier, self.souris = keyboard.Controller(), mouse.Controller()
        self.stop = threading.Event()
        self.elements, self.elements_le = [], 0.0
        self.souris_a = None
        self.ecran_i, self.ecrans = 1, 1
        self.ecran = {"left": 0, "top": 0, "width": 1, "height": 1}
        self.taille = (1, 1)
        k = keyboard.Key
        self.touches = {
            "return": k.enter, "enter": k.enter, "kp_enter": k.enter, "tab": k.tab, "escape": k.esc,
            "esc": k.esc, "space": k.space, "espace": k.space, "backspace": k.backspace,
            "delete": k.delete, "up": k.up, "down": k.down, "left": k.left, "right": k.right,
            "home": k.home, "end": k.end, "page_up": k.page_up, "pageup": k.page_up,
            "page_down": k.page_down, "pagedown": k.page_down, "ctrl": k.ctrl, "control": k.ctrl,
            "alt": k.alt, "option": k.alt, "shift": k.shift, "cmd": k.cmd, "command": k.cmd,
            "super": k.cmd, "meta": k.cmd, "win": k.cmd, "plus": "+", "minus": "-",
            **{f"f{i}": getattr(k, f"f{i}") for i in range(1, 13)}}

    def capturer(self):
        return Image.fromarray(self.pixels()[:, :, 2::-1])

    def pixels(self):
        """Écran choisi, en pixels réels, sous forme de tableau BGRA."""
        try:
            with mss.MSS() as m:
                self.ecrans = len(m.monitors) - 1
                self.ecran_i = min(self.ecran_i, self.ecrans)
                zone = dict(m.monitors[self.ecran_i])
                brut = m.grab(m.monitors[self.ecran_i])
                img = np.frombuffer(brut.raw, np.uint8).reshape(brut.height, brut.width, 4)
            self.ecran = zone
        except Exception:
            if not MAC:
                raise
            import Quartz
            f = tempfile.NamedTemporaryFile(suffix=".png", delete=False)
            f.close()
            try:
                subprocess.run(["screencapture", "-x", "-m", f.name], check=True, timeout=10)
                with Image.open(f.name) as i:
                    img = np.asarray(i.convert("RGBA"))[:, :, [2, 1, 0, 3]]
            finally:
                os.unlink(f.name)
            b = Quartz.CGDisplayBounds(Quartz.CGMainDisplayID())
            self.ecran = {"left": b.origin.x, "top": b.origin.y,
                          "width": b.size.width, "height": b.size.height}
        return img

    def ecran_suivant(self):
        self.ecran_i = self.ecran_i % max(self.ecrans, 1) + 1
        self.elements = []
        self.reduire(self.capturer())       # les coordonnées suivent le nouvel écran

    def verrouille(self):
        if not MAC:
            return False
        import Quartz
        d = Quartz.CGSessionCopyCurrentDictionary()
        return bool(d and d.get("CGSSessionScreenIsLocked"))

    def second_clic(self, xy):
        """Deuxième appui d'un double-clic : macOS veut qu'on le lui dise."""
        x, y = self.vers_ecran(xy)
        if not MAC:
            return self.cliquer(xy)
        import Quartz as Q
        for genre in (Q.kCGEventLeftMouseDown, Q.kCGEventLeftMouseUp):
            ev = Q.CGEventCreateMouseEvent(None, genre, (x, y), Q.kCGMouseButtonLeft)
            Q.CGEventSetIntegerValueField(ev, Q.kCGMouseEventClickState, 2)
            Q.CGEventPost(Q.kCGHIDEventTap, ev)

    def position(self):
        """Pointeur, de 0 à 1 sur l'écran montré, ou None s'il est ailleurs."""
        (x, y), e = self.souris.position, self.ecran
        x, y = (x - e["left"]) / e["width"], (y - e["top"]) / e["height"]
        return (round(x, 4), round(y, 4)) if 0 <= x <= 1 and 0 <= y <= 1 else None

    def reduire(self, img):
        r = min(1, LARGEUR_MAX / max(img.size))
        petite = img if r == 1 else img.resize(
            (round(img.width * r), round(img.height * r)), Image.LANCZOS)
        self.taille = petite.size
        return petite

    def vers_ecran(self, xy):
        """Pixels de la capture réduite -> points de l'écran (gère le Retina)."""
        x, y = float(xy[0]), float(xy[1])
        l, h = self.taille
        if not (0 <= x <= l and 0 <= y <= h):
            raise ValueError(f"Coordonnées hors de l'écran ({l}x{h}) : {xy}")
        e = self.ecran
        # 2 points de marge : le coin supérieur gauche sert d'arrêt d'urgence
        return (e["left"] + min(max(x * e["width"] / l, 2), e["width"] - 2),
                e["top"] + min(max(y * e["height"] / h, 2), e["height"] - 2))

    def arret_urgence(self):
        x, y = self.souris.position
        return x <= self.ecran["left"] + 1 and y <= self.ecran["top"] + 1

    def verifier(self):
        if self.stop.is_set():
            raise Interrompu

    def patienter(self, s):
        if self.stop.wait(min(max(float(s), 0), 30)):
            raise Interrompu

    def combinaison(self, texte):
        sortie = []
        for p in ([texte] if len(texte) == 1 else texte.split("+")):
            p = p.strip()
            t = self.touches.get(p.lower().replace(" ", "_"), p.lower() if len(p) == 1 else None)
            if not t:
                raise ValueError(f"Touche inconnue : {p!r}")
            sortie.append(t)
        return sortie

    def tenir(self, texte, action):
        """Maintient des touches pendant `action`, et les relâche quoi qu'il arrive."""
        appuyees = []
        try:
            for t in (self.combinaison(texte) if texte else []):
                self.clavier.press(t)
                appuyees.append(t)
            action()
        finally:
            for t in reversed(appuyees):
                self.clavier.release(t)

    def ecrire(self, texte):
        speciales = {"\n": self.K.Key.enter, "\t": self.K.Key.tab}
        for c in texte.replace("\r\n", "\n").replace("\r", "\n"):
            self.verifier()
            if c in speciales:
                self.clavier.tap(speciales[c])
            elif MAC:
                # Envoi Unicode direct : indépendant du clavier (AZERTY, accents, emojis)
                import Quartz
                for appui in (True, False):
                    ev = Quartz.CGEventCreateKeyboardEvent(None, 0, appui)
                    Quartz.CGEventSetFlags(ev, 0)
                    Quartz.CGEventKeyboardSetUnicodeString(ev, len(c.encode("utf-16-le")) // 2, c)
                    Quartz.CGEventPost(Quartz.kCGHIDEventTap, ev)
            else:
                self.clavier.type(c)
            time.sleep(.008)

    def cliquer(self, xy, bouton="left", fois=1, touches=None):
        if xy is not None:
            self.souris.position = self.vers_ecran(xy)
            time.sleep(.05)
        self.tenir(touches, lambda: self.souris.click(getattr(self.M.Button, bouton), fois))

    def glisser(self, debut, fin, touches=None):
        a, b = self.vers_ecran(debut), self.vers_ecran(fin)

        def geste():
            self.souris.position = a
            time.sleep(.05)
            self.souris.press(self.M.Button.left)
            try:
                for i in range(1, 21):
                    self.souris.position = (a[0] + (b[0] - a[0]) * i / 20, a[1] + (b[1] - a[1]) * i / 20)
                    time.sleep(.012)
            finally:
                self.souris.release(self.M.Button.left)
        self.tenir(touches, geste)

    def zones_privees(self):
        """(zones à masquer, la fenêtre de devant est-elle privée ?)"""
        fen = fenetres_mac() if MAC else []
        motif = re.compile(r"\b(?:%s)\b" % "|".join(map(re.escape, mots_prives() or ["\0"])))
        prives = [bool(motif.search(simplifier(f[0]))) for f in fen]
        # couche 0 : les vraies fenêtres. Le Dock et les panneaux flottants ne comptent pas comme « devant »
        devant = next((p for f, p in zip(fen, prives) if f[5] == 0 and f[3] > 80 and f[4] > 80), False)
        if MAC and not devant:
            devant = bool(motif.search(simplifier(nom_actif_mac())))
        # une couche technique transparente peut couvrir tout l'écran : on ne noircit pas tout pour elle
        grand = .6 * self.ecran["width"] * self.ecran["height"]
        return [f[1:5] for f, p in zip(fen, prives) if p and (f[5] == 0 or f[3] * f[4] < grand)], devant

    def capturer_ia(self):
        """Capture pour l'IA : les fenêtres privées sont noircies AVANT que l'image ne quitte le Mac."""
        self.cadrer()
        zones = self.zones_privees()[0]
        img = self.capturer()
        zones += self.zones_privees()[0]        # une fenêtre a pu bouger pendant la capture
        if not zones:
            return img
        img = img.copy()
        d, e = ImageDraw.Draw(img), self.ecran
        fx, fy = img.width / e["width"], img.height / e["height"]
        for x, y, l, h in zones:
            x0, y0 = (x - e["left"]) * fx, (y - e["top"]) * fy
            d.rectangle((x0, y0, x0 + l * fx, y0 + h * fy), fill="black")
            d.text((x0 + 12, y0 + 12), "prive", fill="white", font=ImageFont.load_default(size=max(12, 14 * fx)))
        return img

    def refuser_prive(self):
        if self.zones_privees()[1]:
            raise ValueError("fenêtre privée au premier plan : seul l'utilisateur peut y agir. Demande-lui, ou ouvre une autre appli")

    def stabiliser(self, maxi=3.0):
        """Attend que l'écran cesse de bouger plutôt qu'un délai fixe, puis renvoie l'image."""
        time.sleep(.12)
        fin, avant = time.monotonic() + maxi, None
        while True:
            self.verifier()
            img = self.reduire(self.capturer_ia())
            mini = img.convert("L").resize((160, 100))
            if avant is not None:
                ecart = ImageChops.difference(mini, avant).point(lambda p: 255 if p > 12 else 0)
                # moins de 0,5 % de points changés : un curseur qui clignote ne compte pas
                if ecart.histogram()[255] < 80 or time.monotonic() > fin:
                    return img
            avant = mini
            time.sleep(.1)

    def ceder_souris(self, prevenir):
        """Si quelqu'un bouge la souris sur le Mac, attend deux secondes de calme avant de continuer."""
        p = tuple(self.souris.position)
        if self.souris_a is None:
            self.souris_a = p
        if max(abs(p[0] - self.souris_a[0]), abs(p[1] - self.souris_a[1])) <= 4:
            return
        prevenir()
        calme = time.monotonic()
        while time.monotonic() - calme < 2:
            self.patienter(.1)
            q = tuple(self.souris.position)
            if self.arret_urgence():
                return
            if q != p:
                p, calme = q, time.monotonic()
        self.souris_a = p

    def relacher(self):
        """Ne laisse jamais un bouton de souris enfoncé après une tâche."""
        if getattr(self, "_enfonce", False):
            self.souris.release(self.M.Button.left)
            self._enfonce = False

    def cadrer(self):
        """Mesure l'écran si aucune image n'a encore été prise (Siri sans page ouverte)."""
        if self.taille == (1, 1):
            self.reduire(self.capturer())

    def lister(self):
        """Numérote les éléments visibles, de haut en bas."""
        self.cadrer()
        bruts = elements_mac() if MAC else []
        e, vus, garde = self.ecran, set(), []
        for b in bruts:
            cx, cy = b["x"] + b["l"] / 2, b["y"] + b["h"] / 2
            dedans = e["left"] <= cx < e["left"] + e["width"] and e["top"] <= cy < e["top"] + e["height"]
            cle = (round(cx / 4), round(cy / 4))
            if b["nom"] and dedans and cle not in vus:
                vus.add(cle)
                garde.append({**b, "cx": cx, "cy": cy})
        garde.sort(key=lambda b: (round(b["cy"] / 12), b["cx"]))
        self.elements = [{**b, "n": i} for i, b in enumerate(garde, 1)]
        self.elements_le = time.monotonic()
        return self.elements

    def vers_image(self, b):
        e, (l, h) = self.ecran, self.taille
        return (b["cx"] - e["left"]) * l / e["width"], (b["cy"] - e["top"]) * h / e["height"]

    def retrouver(self, avant):
        for b in self.lister():
            if b["nom"] == avant["nom"] and abs(b["cx"] - avant["cx"]) < 12 and abs(b["cy"] - avant["cy"]) < 12:
                return b
        raise ValueError("l'écran a changé : redemande « montre les boutons »")

    @staticmethod
    def ressemblance(cible, nom):
        """1 = identique. Jamais un contraire : « activer » ne doit pas viser « Désactiver »."""
        if nom == cible:
            return 1.0
        if bool(NEGATION.search(nom)) != bool(NEGATION.search(cible)):
            return 0
        if len(cible) > 2 and re.search(rf"\b{re.escape(cible)}\b", nom):
            return .95
        note = difflib.SequenceMatcher(None, cible, nom).ratio()
        return note if note >= .9 and nom[:2] == cible[:2] else 0

    def trouver(self, cible):
        cible = simplifier(cible)
        if cible.isdigit():
            ancien = next((b for b in self.elements if b["n"] == int(cible)), None)
            if not ancien or time.monotonic() - self.elements_le > 120:
                raise ValueError("numéro inconnu ou périmé : redemande « montre les boutons »")
            # l'écran a pu changer depuis : on ne clique que si le même élément est toujours là
            avant = dict(ancien)
            return self.retrouver(avant)
        for essai in range(3):          # une page peut finir de se charger
            notes = []
            for b in self.lister():
                note = self.ressemblance(cible, simplifier(b["nom"]))
                if note:
                    notes.append((note, b))
            if notes:
                mieux = max(n for n, _ in notes)
                gagnants = [b for n, b in notes if n == mieux]
                if len(gagnants) > 1:
                    raise ValueError("plusieurs « %s » : dis le numéro (%s)" % (
                        cible, ", ".join(str(b["n"]) for b in gagnants[:6])))
                return gagnants[0]
            self.patienter(.5)
        raise ValueError("aucun bouton de ce nom : essaie « montre les boutons »")

    def cliquer_nom(self, cible):
        b = self.trouver(cible)
        if SENSIBLE.search(simplifier(b["nom"])):
            raise AConfirmer(b["nom"], b)
        self.cliquer_element(b)

    def cliquer_element(self, b):
        self.verifier()
        self.souris.position = (b["cx"], b["cy"])
        time.sleep(.04)
        self.souris.click(self.M.Button.left, 1)

    def confirmer_clic(self, element):
        """Après accord : ne clique que si c'est toujours le même bouton, au même endroit."""
        self.cliquer_element(self.retrouver(element))

    def agir_noeud(self, n, action, texte=""):
        """Agit sur un élément lu en texte : par l'Accessibilité d'abord, la souris en dernier recours."""
        self.verifier()
        el = n.get("el") if MAC else None

        def viser():
            """Repli souris : seulement sur un élément visible, réellement sous le pointeur."""
            if n.get("l", 0) < 3 or n.get("h", 0) < 3:
                raise ValueError("élément sans position à l'écran (menu fermé ou caché) : ouvre-le d'abord")
            e = self.ecran
            if not (e["left"] <= n["cx"] < e["left"] + e["width"] and e["top"] <= n["cy"] < e["top"] + e["height"]):
                raise ValueError("élément hors de l'écran : fais défiler pour l'afficher, puis relis")
            if MAC and el is not None and not sous_le_point_mac(el, n["cx"], n["cy"]):
                raise ValueError("élément caché par autre chose ou défilé hors de vue : fais défiler, puis relis")
            self.souris.position = (n["cx"], n["cy"])

        if action in ("clic", "double_clic", "menu"):
            if action == "clic" and presser_mac_ou_rien(el, "AXPress"):
                return
            if action == "menu" and presser_mac_ou_rien(el, "AXShowMenu"):
                return
            viser()
            time.sleep(.05)
            self.souris.click(self.M.Button.right if action == "menu" else self.M.Button.left, 2 if action == "double_clic" else 1)
        elif action in ("ecrire", "remplacer"):
            if n.get("secret"):
                raise ValueError("champ de mot de passe : seul l'utilisateur le remplit")
            if not presser_mac_ou_rien(el, None):
                viser()
                time.sleep(.05)
                self.souris.click(self.M.Button.left, 1)
            time.sleep(.12)
            if action == "remplacer":
                self.tenir("cmd+a" if MAC else "ctrl+a", lambda: time.sleep(.02))
                time.sleep(.05)
            self.ecrire(texte)

    def danger(self, nom, p):
        """Ce qu'une action du modèle toucherait de sensible, ou None."""
        if not MAC:
            return None
        if nom in ("left_click", "double_click", "triple_click"):
            x, y = self.vers_ecran(p["coordinate"]) if p.get("coordinate") else self.souris.position
            cible = nom_sous_mac(x, y)
            return cible if SENSIBLE.search(simplifier(cible)) else None
        touche = p.get("text", "").lower().split("+")[-1].strip()
        valide = nom == "key" and touche in ("return", "enter", "kp_enter", "space", "d", "backspace", "delete")
        if (valide or nom == "type" and re.search(r"[\n\r\t]", p["text"])) and dialogue_mac():
            return "la réponse par défaut d'une boîte de dialogue"
        return None

    def ouvrir(self, *args):
        p = subprocess.run(["open", *args], capture_output=True, text=True, timeout=15)
        if p.returncode:
            raise ValueError("introuvable sur ce Mac")

    def attendre_premier_plan(self, nom, avant=None, delai=8.0):
        """Après « ouvrir » : attend que l'appli passe au premier plan, pour que la suite la voie, elle.
        Tout passe par la liste des fenêtres de macOS, toujours à jour (pas NSWorkspace, figé sans boucle Cocoa)."""
        import ApplicationServices as A
        import Quartz as Q
        cible, debut, pousse, relance = re.sub(r"[^a-z0-9]", "", simplifier(nom)), time.monotonic(), 0.0, False

        def pareil(t):
            t = re.sub(r"[^a-z0-9]", "", simplifier(t or ""))
            return bool(cible and t and (cible in t or (len(t) >= 4 and t in cible)))

        def pids():
            return {w["kCGWindowOwnerPID"] for w in Q.CGWindowListCopyWindowInfo(Q.kCGWindowListOptionAll, 0) or []
                    if w.get("kCGWindowLayer") == 0 and pareil(str(w.get("kCGWindowOwnerName", "")))}
        while time.monotonic() - debut < delai:
            self.verifier()
            _, devant = appli_active()
            siens = pids()
            # c'est elle, ou une autre appli vient de passer devant (nom affiché différent : « Calculette »)
            if devant in siens or (avant is not None and devant not in (None, avant) and time.monotonic() - debut > .3
                                   and not pids_terminal().intersection({devant})):
                time.sleep(.4)          # la fenêtre finit de s'afficher
                return True
            ecoule = time.monotonic() - debut
            # macOS 14 et plus : une appli ouverte depuis l'arrière-plan ne passe pas toujours devant.
            # On la met au premier plan par l'Accessibilité, comme un clic sur son icône dans le Dock.
            if siens and ecoule > .6 + pousse:
                pousse += 1.5
                for pid in siens:
                    A.AXUIElementSetAttributeValue(A.AXUIElementCreateApplication(pid), "AXFrontmost", True)
            elif not siens and ecoule > 3 and not relance:
                relance = True          # lancée sans fenêtre : « rouvrir » en demande une
                subprocess.run(["open", "-a", nom], capture_output=True, timeout=15)
            time.sleep(.2)
        return False

    def obeir(self, sorte, v):
        self.verifier()
        self.cadrer()
        if sorte == "clic":
            self.cliquer_nom(v)
        elif sorte == "elements":
            self.lister()
        elif sorte == "texte":
            self.ecrire(v)
        elif sorte == "touche":
            if v == "Return" and MAC and dialogue_mac():
                raise AConfirmer("Entrée dans une boîte de dialogue")
            self.executer("key", {"text": v})
        elif sorte == "defiler":
            l, h = self.taille
            self.executer("scroll", {"coordinate": [l / 2, h / 2], "scroll_direction": v, "scroll_amount": 8})
        elif sorte == "media":
            self.clavier.tap(getattr(self.K.Key, v))
        elif sorte == "volume":
            if v in ("+", "-"):
                cmd = f"set volume output volume ((output volume of (get volume settings)) {v} 12)"
            else:
                cmd = f"set volume output volume {int(v)}"
            subprocess.run(["osascript", "-e", cmd], check=True, timeout=10)
        elif sorte == "quitter":
            from AppKit import NSWorkspace
            cible = simplifier(v)
            for app in NSWorkspace.sharedWorkspace().runningApplications():
                nom = simplifier(str(app.localizedName() or ""))
                if nom and (nom == cible or nom.startswith(cible)) and app.activationPolicy() == 0 \
                        and str(app.bundleIdentifier() or "") not in ("com.apple.finder", "app.orso.mac"):
                    app.terminate()         # comme cmd+Q : l'appli demande elle-même s'il faut enregistrer
                    break
            else:
                raise ValueError(f"{v} n'est pas ouvert")
        elif sorte == "url":
            self.ouvrir(v)
        elif sorte == "appli":
            avant = appli_active()[1] if MAC else None
            try:
                self.ouvrir("-a", v)
            except ValueError:
                chemin = appli_par_nom_affiche(v) if MAC else None    # nom français : « Réglages Système »
                if chemin:
                    self.ouvrir(chemin)
                else:               # mal entendu (« sa farée ») : appli installée la plus proche
                    proche = appli_proche(v)
                    if not proche:
                        raise
                    self.ouvrir("-a", proche)
            if MAC:
                self.attendre_premier_plan(v, avant)

    def executer(self, nom, p):
        """Exécute une action du modèle. Renvoie un texte, ou une image pour capture/zoom."""
        self.verifier()
        if nom == "screenshot":
            return self.reduire(self.capturer_ia())
        if nom == "zoom":
            img = self.capturer_ia()
            l, h = self.taille
            x0, y0, x1, y1 = p["region"]
            x0, x1 = sorted((min(max(x0, 0), l), min(max(x1, 0), l)))
            y0, y1 = sorted((min(max(y0, 0), h), min(max(y1, 0), h)))
            if x1 - x0 < 2 or y1 - y0 < 2:
                raise ValueError("Zone de zoom vide")
            fx, fy = img.width / l, img.height / h
            z = img.crop((int(x0 * fx), int(y0 * fy), int(x1 * fx), int(y1 * fy)))
            r = LARGEUR_MAX / max(z.size)
            return z.resize((max(1, round(z.width * r)), max(1, round(z.height * r))), Image.LANCZOS)
        if nom == "wait":
            self.patienter(p["duration"])
        elif nom == "cursor_position":
            x, y = self.souris.position
            e, (l, h) = self.ecran, self.taille
            return f"X={round((x - e['left']) * l / e['width'])},Y={round((y - e['top']) * h / e['height'])}"
        elif nom == "mouse_move":
            self.souris.position = self.vers_ecran(p["coordinate"])
        elif nom in ("left_click", "right_click", "middle_click", "double_click", "triple_click"):
            self.cliquer(p.get("coordinate"), nom.split("_")[0] if nom[0] in "rm" else "left",
                         {"double_click": 2, "triple_click": 3}.get(nom, 1), p.get("text"))
        elif nom == "left_click_drag":
            self.glisser(p["start_coordinate"], p["coordinate"], p.get("text"))
        elif nom == "left_mouse_down":
            self.souris.press(self.M.Button.left)
            self._enfonce = True
        elif nom == "left_mouse_up":
            self.souris.release(self.M.Button.left)
            self._enfonce = False
        elif nom == "scroll":
            if p.get("coordinate"):
                self.souris.position = self.vers_ecran(p["coordinate"])
            n = min(max(int(p["scroll_amount"]), 0), 50)
            dx, dy = {"up": (0, n), "down": (0, -n), "left": (-n, 0), "right": (n, 0)}[p["scroll_direction"]]
            self.tenir(p.get("text"), lambda: self.souris.scroll(dx, dy))
        elif nom == "type":
            self.ecrire(p["text"])
        elif nom == "key":
            for _ in range(min(max(int(p.get("repeat") or 1), 1), 100)):
                self.verifier()
                self.tenir(p["text"], lambda: time.sleep(.02))
                time.sleep(.02)
        elif nom == "hold_key":
            self.tenir(p["text"], lambda: self.patienter(p["duration"]))
        else:
            raise ValueError(f"Action inconnue : {nom}")
        return "OK"


def jpeg(img, qualite):
    b = io.BytesIO()
    img.save(b, "JPEG", quality=qualite)
    return b.getvalue()


def bloc_image(img):
    return {"type": "image", "mimeType": "image/jpeg", "data": base64.b64encode(jpeg(img, 80)).decode()}


def decrire(nom, p):
    ou = ""      # l'endroit est montré sur l'image du téléphone, pas en coordonnées
    avec = f" avec {p['text']}" if p.get("text") and nom not in ("type", "key", "hold_key") else ""
    return {
        "left_click": f"clic{ou}", "right_click": f"clic droit{ou}", "middle_click": f"clic milieu{ou}",
        "double_click": f"double-clic{ou}", "triple_click": f"triple-clic{ou}",
        "left_click_drag": "glisser", "mouse_move": f"survol{ou}",
        "scroll": f"défiler {p.get('scroll_direction')} x{p.get('scroll_amount')}",
        "type": f"écrire « {p.get('text')} »", "wait": f"attendre {p.get('duration')} s",
        "key": f"touche {p.get('text')}" + (f" x{p['repeat']}" if p.get("repeat") else ""),
        "hold_key": f"maintenir {p.get('text')}", "screenshot": "regarder l'écran", "zoom": "zoomer",
    }.get(nom, nom) + avec


# ------------------------------------------------------------------ Siri, sans IA
APPLIS = {"chrome": "Google Chrome", "reglages": "System Settings", "calculette": "Calculator",
          "calculatrice": "Calculator", "calendrier": "Calendar", "musique": "Music",
          "rappels": "Reminders", "plans": "Maps", "apercu": "Preview", "aide-memoire": "Stickies",
          "raccourcis": "Shortcuts", "dictaphone": "VoiceMemos", "moniteur d'activite": "Activity Monitor"}
SITES = {"netflix": "https://www.netflix.com", "youtube": "https://www.youtube.com", "gmail": "https://mail.google.com",
         "google": "https://www.google.com", "prime video": "https://www.primevideo.com", "disney+": "https://www.disneyplus.com",
         "disney plus": "https://www.disneyplus.com", "twitch": "https://www.twitch.tv", "deezer": "https://www.deezer.com",
         "spotify": "https://open.spotify.com", "canal+": "https://www.canalplus.com", "molotov": "https://www.molotov.tv",
         "chatgpt": "https://chatgpt.com", "claude": "https://claude.ai", "instagram": "https://www.instagram.com",
         "facebook": "https://www.facebook.com", "linkedin": "https://www.linkedin.com", "x": "https://x.com",
         "leboncoin": "https://www.leboncoin.fr", "amazon": "https://www.amazon.fr", "google maps": "https://maps.google.com"}
RACCOURCIS = {"entree": "Return", "valide": "Return", "echap": "Escape", "efface": "BackSpace",
              "copie": "cmd+c", "colle": "cmd+v", "annule": "cmd+z", "tout selectionner": "cmd+a",
              "ferme la fenetre": "cmd+w", "nouvel onglet": "cmd+t", "plein ecran": "ctrl+cmd+f"}
AIDE = "ouvre Safari, montre les boutons, clique sur Lecture, écris bonjour"
RESERVES = {"stop", "arrete", "arrete tout", "routine", "mes routines"}
NOMBRES = {"un": "1", "une": "1", "deux": "2", "trois": "3", "quatre": "4", "cinq": "5", "six": "6",
           "sept": "7", "huit": "8", "neuf": "9", "dix": "10"}


def simplifier(t):
    t = unicodedata.normalize("NFD", t.lower().replace("\u2019", "'"))
    return "".join(c for c in t if unicodedata.category(c) != "Mn").strip(" .!?\n\t")


POLITESSE = re.compile(r"(?i)^(?:(?:oui|ouais|ok|bon|alors|euh|vas-y|allez|et)[ ,]+)*(?:est-ce que tu peux |est-ce que tu pourrais |tu peux |tu pourrais |"
                       r"peux-tu |pourrais-tu |je veux que tu |j'aimerais que tu |il faut |merci de )?")


def nettoyer(phrase):
    """« Oui, tu peux ouvrir Firefox s'il te plaît » -> « ouvrir Firefox » : la voie rapide comprend la façon de parler."""
    p = POLITESSE.sub("", phrase.strip()).strip(" ,")
    p = re.sub(r"(?i)[ ,]*(?:s'il te pla[iî]t|stp|merci)[ .!?]*$", "", p)
    p = re.sub(r"(?i)^(ouvre|lance|ferme|mets|baisse|monte)-moi\b", r"\1", p)
    return p.strip(" .!?") or phrase


QUESTION_ORALE = re.compile(r"\?$|^(?:est-ce|quel|quelle|quels|quelles|combien|qu'est|c'est quoi|quoi|ou |quand|comment|pourquoi|qui )"
                            r"|\b(?:dis-moi|dis moi|lis-moi|lis moi|explique|raconte|resume|a voix haute)\b")


def phrase_courte(texte, limite=90):
    """La première phrase, coupée proprement : ce qu'on lit d'un coup d'œil."""
    t = " ".join(str(texte).split())
    m = re.match(r"(.+?[.!?])(?:\s|$)", t)
    t = m[1] if m and len(m[1]) >= 8 else t
    if len(t) > limite:
        t = t[:limite].rsplit(" ", 1)[0].rstrip(",;:") + "…"
    return t


FIN_EN_SUSPENS = re.compile(r"(?:\b(?:de|du|des|que|qu|qui|sur|et|a|au|aux|le|la|les|l|un|une|pour|avec|dans|en|mon|ma|mes|"
                            r"ton|ta|tes|son|sa|ses|ce|cette|par|chez|vers|puis|ou|mais|comme)|je t'ai demande|j'aimerais|je voudrais|"
                            r"tu peux|peux-tu|il faut)$")


def phrase_inachevee(texte):
    """« J'aimerais que tu lances un terminal et que tu avances sur » : la phrase attend une suite."""
    s = simplifier(texte).strip(" ,.;:")
    return bool(s) and not texte.rstrip().endswith(("?", "!", ".")) and bool(FIN_EN_SUSPENS.search(s))


def reponse_immediate(s):
    """Réponses instantanées, sans IA, aux phrases de présence et de politesse (texte déjà simplifié)."""
    s = re.sub(r"[ ,.!?]+$", "", re.sub(r"^(?:orso|euh|alors|bon|dis|dis-moi)[ ,]+", "", s)).strip()
    if re.fullmatch(r"(?:est-ce que )?(?:tu m'entends|tu m'entends bien|m'entends-tu|tu es la|t'es la|es-tu la|t'es la orso|"
                    r"tu m'ecoutes|tu es reveille|y a quelqu'un|je te parle|je parle|tu me reponds)", s):
        return "Oui, je t'entends. Vas-y."
    if re.fullmatch(r"(?:merci|merci beaucoup|merci bien|super merci|parfait merci|c'est parfait|nickel|top)", s):
        return "Avec plaisir."
    if re.fullmatch(r"(?:salut|coucou|bonjour|bonsoir|hello|yo)", s):
        return "Salut ! Je t'écoute."
    if re.fullmatch(r"(?:ca va|comment ca va|tu vas bien|ca roule)", s):
        return "Nickel. Et toi, je fais quoi ?"
    if re.fullmatch(r"(?:qui es-tu|t'es qui|tu es qui|c'est quoi ton nom|comment tu t'appelles)", s):
        return "Orso, ton assistant sur ce Mac."
    return None


def comprendre(phrase):
    """Traduit une phrase en (sorte, valeur), ou None. Aucune commande système libre."""
    brut = nettoyer(phrase).replace("\u2019", "'")
    m = re.match(r"(?is)^(?:écris|ecris|écrire|ecrire|(?:tape|taper)(?!\s+sur\b))\s+(.+)$", brut)
    if m:
        return "texte", m[1]
    t = simplifier(brut)
    if t in ("", "ecran", "montre", "montre l'ecran", "montre-moi l'ecran", "capture", "capture d'ecran"):
        return "voir", ""
    if t in RACCOURCIS:
        return "touche", RACCOURCIS[t]
    if t in ("descends", "descendre", "monte", "monter"):
        return "defiler", "down" if t.startswith("d") else "up"
    if t in ("pause", "lecture", "play", "mets pause", "reprends", "remets la musique", "mets la musique", "lance la musique"):
        return "media", "media_play_pause"
    if t in ("suivant", "chanson suivante", "morceau suivant", "piste suivante", "passe", "next"):
        return "media", "media_next"
    if t in ("precedent", "chanson precedente", "morceau precedent", "piste precedente"):
        return "media", "media_previous"
    if re.fullmatch(r"(?:monte|monter|augmente|augmenter|plus fort|mets plus fort)(?: un peu)?(?: le son| le volume)?(?: un peu)?", t):
        return "volume", "+"
    if re.fullmatch(r"(?:baisse|baisser|diminue|diminuer|moins fort|mets moins fort)(?: un peu)?(?: le son| le volume)?(?: un peu)?", t):
        return "volume", "-"
    if t in ("ferme l'onglet", "ferme cet onglet", "ferme l'onglet actuel"):
        return "touche", "cmd+w"
    m = re.match(r"^(?:ferme|quitte)\s+(?:l'appli(?:cation)? |l')?(?!la fenetre|l'onglet|cette fenetre)([a-z0-9][a-z0-9 .'+-]*)$", t)
    if m and m[1] not in ("tout", "toi", "la", "le", "ca"):
        return "quitter", APPLIS.get(m[1], m[1])

    if t in ("muet", "coupe le son"):
        return "volume", 0
    m = re.match(r"^(?:mets le )?(?:volume|son)(?: a)? (\d{1,3})(?: ?%| pour ?cents?)?$", t)
    if m:
        return "volume", min(int(m[1]), 100)
    if re.fullmatch(r"(?:montre(?:-moi)? |affiche )?(?:les )?(?:boutons|numeros|elements)", t):
        return "elements", ""
    m = re.match(r"^(?:clique|cliquer|clic|appuie|appuyer|touche|tape|taper)\s+(?:sur )?(?:le bouton |le lien |le numero |le |la |les |l')?(.+)$", t)
    if m:
        return "clic", NOMBRES.get(m[1], m[1])
    m = re.match(r"(?is)^(?:cherche|recherche)\s+(.+)$", brut)
    if m:
        return "url", "https://www.google.com/search?q=" + quote_plus(m[1])
    m = re.match(r"^(?:va sur|ouvre|ouvrir|lance|lancer)\s+(?:le site |l'appli(?:cation)? |l')?(.+)$", t)
    if m:
        nom = m[1].replace(" point ", ".")
        if re.fullmatch(r"[a-z0-9 -]+\.[a-z]{2,4}", nom):     # « le monde.fr » dicté avec une espace
            nom = nom.replace(" ", "")
        if re.fullmatch(r"(?:https?://)?(?:[a-z0-9-]+\.)+[a-z]{2,}(?:/[\w./-]*)?", nom):
            return "url", "https://" + re.sub(r"^https?://", "", nom)
        if nom in SITES and not (MAC and appli_proche(nom)):        # « lance Netflix » : un site, pas une appli
            return "url", SITES[nom]
        if not t.startswith("va ") and re.fullmatch(r"[a-z0-9][a-z0-9 .'+-]*", nom):
            # sur le Mac, une appli qui n'existe pas n'est pas un ordre direct : l'IA s'en charge (site, recherche…)
            if MAC and nom not in APPLIS and not appli_proche(nom) and not appli_par_nom_affiche(nom):
                return None
            return "appli", APPLIS.get(nom, nom)
    return None


def decouper(phrase):
    """« a puis b » -> ordres. « écris … » prend tout le reste de la phrase."""
    ecrit = re.search(r"(?i)(?:^|\bpuis )\s*(?:écris|ecris|écrire|ecrire|(?:tape|taper)(?!\s+sur\b))\s", phrase)
    queue = []
    if ecrit:
        queue = [re.sub(r"(?i)^puis\s+", "", phrase[ecrit.start():])]
        phrase = phrase[:ecrit.start()]
    bouts = [b for b in re.split(r"(?i)\bpuis\b", phrase) if b.strip(" ,")] + queue
    return [comprendre(b.strip(" ,")) for b in bouts] or [("voir", "")]


def applis_installees():
    d = [Path("/Applications"), Path("/System/Applications"), Path("/System/Applications/Utilities"), Path.home() / "Applications"]
    return {p.stem for x in d if x.is_dir() for p in [*x.glob("*.app"), *x.glob("*/*.app")]} | {"Safari", "Finder"}


def pids_terminal():
    import Quartz as Q
    return {w["kCGWindowOwnerPID"] for w in Q.CGWindowListCopyWindowInfo(Q.kCGWindowListOptionAll, 0) or []
            if str(w.get("kCGWindowOwnerName", "")) in ("Terminal", "iTerm2")}


def applis_ouvertes():
    """{identifiant: nom} des applis au premier plan possible, lu à chaque fois (lsappinfo, jamais figé)."""
    if not MAC:
        return {}
    p = subprocess.run(["lsappinfo", "list"], capture_output=True, text=True, timeout=10)
    return analyser_lsappinfo(p.stdout)


def analyser_lsappinfo(texte):
    apps = {}
    for bloc in re.split(r'(?m)^\s*\d+\) (?=")', texte)[1:]:
        nom = re.match(r'"(.+?)" ASN', bloc)
        bid = re.search(r'bundleID="([^"]+)"', bloc)
        if nom and bid and 'type="Foreground"' in bloc:
            apps[bid[1]] = nom[1]
    return apps


def quitter_appli(bid):
    """Quitte proprement une appli (comme cmd+Q) : elle demande elle-même s'il y a quelque chose à enregistrer."""
    if not MAC or bid in ("com.apple.finder", "com.apple.Terminal") or bid.startswith("app.orso"):
        return False
    from AppKit import NSRunningApplication
    ok = False
    for r in NSRunningApplication.runningApplicationsWithBundleIdentifier_(bid):
        ok = bool(r.terminate()) or ok
    return ok


def chercher_spotlight(quoi, sorte="nom"):
    """Recherche Spotlight dans le dossier personnel, comme cmd+espace : jamais de navigation dans les dossiers."""
    quoi = re.sub(r'["\\*]', " ", quoi).strip()[:80]
    if not quoi or not MAC:
        return []
    req = (f'kMDItemTextContent == "{quoi}"cd' if sorte == "contenu" else f'kMDItemDisplayName == "*{quoi}*"cd')
    p = subprocess.run(["mdfind", "-onlyin", str(Path.home()), req], capture_output=True, text=True, timeout=15)
    maison = str(Path.home())
    bons = [c for c in p.stdout.splitlines()
            if "/." not in c[len(maison):] and "/Library/" not in c and "/node_modules/" not in c]
    bons.sort(key=lambda c: (c.count("/"), len(c)))
    return [c.replace(maison, "~", 1) for c in bons[:12]]


def appli_par_nom_affiche(nom):
    """Chemin d'une appli d'après le nom affiché dans la langue du Mac (Spotlight), ou None."""
    nom = re.sub(r'["\\*]', "", nom).strip()
    if not nom:
        return None
    p = subprocess.run(["mdfind", f'kMDItemContentType == "com.apple.application-bundle" && kMDItemDisplayName == "{nom}*"cd'],
                       capture_output=True, text=True, timeout=10)
    chemins = [l for l in p.stdout.splitlines() if l.endswith(".app")]
    chemins.sort(key=lambda c: (not c.startswith(("/Applications", "/System/Applications")), len(c)))
    return chemins[0] if chemins else None


def appli_proche(nom, choix=None):
    """Nom d'appli installé qui se prononce presque pareil, ou None s'il y a un doute."""
    def cle(t):
        t = re.sub(r"[^a-z0-9]", "", simplifier(t)).replace("ph", "f").replace("y", "i")
        return re.sub(r"(.)\1+", r"\1", re.sub(r"ee+|er$|ez$", "i", t))
    noms = {**{a: a for a in (choix or applis_installees())}, **APPLIS}
    notes = sorted(((difflib.SequenceMatcher(None, cle(nom), cle(k)).ratio(), v) for k, v in noms.items()), reverse=True)
    if notes and notes[0][0] >= .8 and not any(n > notes[0][0] - .06 and v != notes[0][1] for n, v in notes[1:]):
        return notes[0][1]
    return None


class Routines:
    """Enchaînements nommés par l'utilisateur, gardés sur le Mac."""

    def __init__(self, fichier):
        self.f = fichier
        try:
            self.d = json.loads(fichier.read_text("utf-8"))
        except (OSError, ValueError):
            self.d = {}

    def ecrire(self):
        self.f.parent.mkdir(mode=0o700, exist_ok=True)
        tmp = self.f.with_suffix(".tmp")
        tmp.write_text(json.dumps(self.d, ensure_ascii=False, indent=1), "utf-8")
        tmp.replace(self.f)

    def gerer(self, phrase):
        """Renvoie un message si la phrase gère les routines, sinon None."""
        m = re.match(r"(?is)^\s*(?:retiens|apprends|enregistre)\s+la routine\s+(.{1,40}?)\s*(?::|\bcomme\b|=)\s*(.+)$", phrase)
        if m:
            nom = simplifier(m[1])
            if not nom or nom in RESERVES or nom in APPLIS or comprendre(nom) or None in decouper(m[2]):
                return "Pas enregistré : nom déjà pris par une commande, ou étape non comprise."
            self.d[nom] = m[2].strip()
            self.ecrire()
            return f"Routine « {nom} » enregistrée."
        m = re.match(r"^(?:oublie|supprime) la routine (.+)$", simplifier(phrase))
        if m:
            if self.d.pop(m[1], None) is None:
                return f"Aucune routine « {m[1]} »."
            self.ecrire()
            return f"Routine « {m[1]} » oubliée."
        if simplifier(phrase) in ("mes routines", "liste les routines"):
            return "Routines : " + (", ".join(self.d) or "aucune")
        return None

    def developper(self, phrase):
        return self.d.get(re.sub(r"^(?:(?:lance |fais )?(?:la )?routine )?", "", simplifier(phrase)), phrase)


def numeroter(img, machine):
    """Dessine les numéros cliquables sur la capture (retour Siri)."""
    d, police = ImageDraw.Draw(img), ImageFont.load_default(size=15)
    for b in machine.elements[:150]:
        x, y = machine.vers_image(b)
        t = str(b["n"])
        demi = 5 + 5 * len(t)
        d.rounded_rectangle((x - demi, y - 10, x + demi, y + 10), 6, fill="#ffd84d", outline="#15181c")
        d.text((x, y), t, fill="#15181c", font=police, anchor="mm")
    return img


def bandeau(img, message):
    """Ajoute le compte rendu au-dessus de la capture renvoyée à Siri."""
    sortie = Image.new("RGB", (img.width, img.height + 56), "#15181c")
    sortie.paste(img, (0, 56))
    for f in ("/System/Library/Fonts/Supplemental/Arial.ttf", "DejaVuSans.ttf"):
        try:
            police = ImageFont.truetype(f, 22)
            break
        except OSError:
            police = None
    if not police:      # la police de secours n'a pas d'accents
        police = ImageFont.load_default(size=22)
        message = "".join(c for c in unicodedata.normalize("NFD", message) if unicodedata.category(c) != "Mn")
    ImageDraw.Draw(sortie).text((16, 14), message[:105], fill="white", font=police)
    return sortie


# ------------------------------------------------------------------ agent
class Pilote:
    def __init__(self, machine, cerveau, jeton, dossier=DOSSIER, oreille=None):
        self.m, self.cerveau, self.jeton = machine, cerveau, jeton
        self.memoire = Memoire(dossier)
        self.histoire = collections.deque(maxlen=150)   # rejouée quand le téléphone revient
        self.suite = collections.deque()                # tâches à enchaîner
        self.mains = asyncio.Lock()                     # une seule série d'actions à la fois
        self.brancher(cerveau)
        self.verrouille, self.eveil, self.films = False, 0.0, set()
        self.oreille, self.son, self.micro = oreille, ThreadPoolExecutor(1), None
        self.clients, self.tache, self.accord = set(), None, None
        self.confirmer, self.messages = False, []
        self.voix_demandee, self.voix_toujours, self.derniere_reponse = False, False, ""        # autonome : seuls l'envoi, le paiement et la suppression demandent
        self.parole_le, self.en_outil = 0.0, 0         # dernière parole entendue ; outils en cours
        self.refus_le, self.en_cours = 0.0, {}          # outils en attente d'un accord, voir cerveau.mcp
        self.capture = ThreadPoolExecutor(1)
        self.gestes = ThreadPoolExecutor(1)
        self.image, self.version = None, 0
        self.file_main = asyncio.Queue()
        self.verrou = asyncio.Lock()
        self.routines = Routines(Path(dossier) / "routines.json")
        self.recettes = Recettes(Path(dossier) / "recettes.json")
        self.vue = Vue(lambda: arbre_mac())        # lu à l'appel : remplaçable pour les essais
        self.trace, self.rejouable = [], False
        self.journal_essai, self.essai_debut = [], 0.0
        self.dites, self.canal_ferme = [], False         # ce que l'utilisateur a dit pendant la tâche (garde-fou anti-fuite)
        self.voyant, self.canal_voix, self.test_en_cours, self.agit_le = VoyantMac.__new__(VoyantMac), "tel", False, 0.0
        self.voyant.p = self.voyant.parole = self.voyant.voix = None      # vrai voyant branché par main()
        self.politique, self.tache_id = Politique(), None       # Local strict tant que main() n'a pas lu les réglages

    def brancher(self, cerveau):
        self.cerveau = cerveau
        if cerveau:
            cerveau.sur_texte = self.dire
            cerveau.garde = self.garde_claude

    # -------------------------------------------------------------- confidentialité
    def decision(self, classes, fournisseur="anthropic"):
        p = getattr(self, "politique", None) or Politique()
        return p.decider(DataTransferRequest(fournisseur, frozenset(classes), "agent Mac", getattr(self, "tache_id", None)))

    def garde_claude(self, classes):
        return self.decision(classes)

    def ia_permise(self):
        """Claude peut-il servir (même après accord) ? Faux en Local strict : on ne propose alors que le local."""
        return bool(self.cerveau) and self.decision((D1,)).verdict != DENY

    async def obtenir(self, classes, quoi):
        """allow → True ; require_confirmation → demande à l'utilisateur, pour cette tâche seulement ; deny → False."""
        d = self.decision(classes)
        if d.verdict == ALLOW:
            return True
        if d.verdict == DENY:
            return False
        ok = await self.demander(quoi)
        if ok and getattr(self, "tache_id", None):
            self.politique.accorder_ponctuel("anthropic", self.tache_id, classes)
        return ok

    async def dans(self, pool, f, *a):
        return await asyncio.get_running_loop().run_in_executor(pool, f, *a)

    async def diffuser(self, **msg):
        for ws in list(self.clients):
            try:
                await asyncio.wait_for(ws.send_json(msg), 3)
            except Exception:           # téléphone en veille ou réseau coupé : ne pas bloquer
                self.clients.discard(ws)
                asyncio.ensure_future(ws.close())

    async def dire(self, qui, texte):
        self.dits = getattr(self, "dits", 0) + 1       # compteur : la réponse vocale de Siri prend ce qui suit sa phrase
        self.histoire.append({"qui": qui, "texte": texte})
        depuis = getattr(self, "ordre_le", 0)
        if depuis and qui in ("claude", "action", "systeme", "fin"):
            if diagnostic_actif(DOSSIER):     # contenu au journal seulement en diagnostic temporaire
                log.info("%s après %.1f s : %r", qui, time.monotonic() - depuis, texte[:160])
            else:
                log.info("%s après %.1f s", qui, time.monotonic() - depuis)
            if qui in ("claude", "action"):
                self.ordre_le = 0           # première réaction mesurée
        if self.test_en_cours:
            self.journal_essai.append({"t": round(time.monotonic() - self.essai_debut, 1), "qui": qui, "texte": texte})
        await self.diffuser(t="log", qui=qui, texte=texte)
        v = self.voyant
        if qui == "action":
            self.agit_le = time.monotonic()
            v.envoyer(etat="agit", texte=texte)
            asyncio.get_running_loop().call_later(2.6, self.signaler)
        elif qui == "claude":
            # comme Skydive : une petite ligne écrite, la voix seulement si tu as posé une question ou demandé qu'il parle
            self.derniere_reponse = texte
            court = phrase_courte(texte)
            if self.actif():
                v.envoyer(etat="reflechit", texte=court, sorte="pense")     # en cours : dans la carte d'état
            else:
                v.envoyer(bulle=court, qui="claude")
            if (self.canal_voix == "mac" or not self.clients) and (self.voix_demandee or self.voix_toujours):
                v.dire(court)
        elif qui == "fin":
            # une seule bulle finale : le résultat, pas « Terminé en 9 s »
            v.envoyer(bulle=phrase_courte(getattr(self, "derniere_reponse", "") or "C'est fait."), qui="claude")
            self.derniere_reponse = ""
        elif qui == "systeme":
            v.envoyer(bulle=phrase_courte(texte, 140), qui="systeme")
        elif qui == "toi":
            v.envoyer(etat="reflechit", texte="« " + texte[:56] + " »", sorte="toi")

    def etat_voyant(self):
        if self.accord:
            return "accord"
        if self.actif() or not self.file_main.empty() or self.verrou.locked():
            return "agit" if time.monotonic() - self.agit_le < 2.5 else "reflechit"
        return "repos"

    def signaler(self):
        e = self.etat_voyant()
        self.voyant.envoyer(etat=e, texte=("Puis-je " + self.accord[1][:50] + " ?") if self.accord else None)

    async def publier_memoire(self):
        await self.diffuser(t="memoire", notes=self.memoire.d["notes"])

    def etat(self):
        c = self.cerveau
        return {"t": "etat", "ecrans": self.m.ecrans, "points": self.m.ecran["height"] if self.m.ecran["height"] > 1 else 900, "verrouille": self.verrouille, "actif": self.actif(), "confirmer": self.confirmer, "ia": bool(c), "confidentialite": self.politique.mode, "voix": bool(self.oreille), "inscrit": bool(self.oreille and self.oreille.voix), "suite": len(self.suite),
                "cout": round(c.cout, 2) if c and c.cle else None, "proposees": sum(not n["valide"] for n in self.memoire.d["notes"]),
                "accord": self.accord and {"id": self.accord[0], "texte": self.accord[1]}}

    def actif(self):
        return bool(self.tache and not self.tache.done())

    async def publier_etat(self):
        await self.diffuser(**self.etat())
        self.signaler()

    async def arreter(self, raison="Arrêté."):
        self.suite.clear()
        self.m.stop.set()           # immédiat : coupe aussi une frappe à la main en cours
        if self.accord:
            self.repondre(self.accord[0], False)
        if self.actif():
            t = self.tache
            t.cancel()
            await asyncio.wait([t], timeout=5)
            await self.dire("systeme", raison)
        await self.publier_etat()

    async def instruction(self, texte):
        texte = texte.strip()[:8000]
        if not texte:
            return
        s = simplifier(texte)
        if re.fullmatch(r"(?:parle(?:-moi)?|reponds(?:-moi)? a voix haute|active la voix)", s):
            self.voix_toujours = True
            return await self.dire("systeme", "D'accord, je te réponds à voix haute.")
        if re.fullmatch(r"(?:tais-toi|chut|silence|ne parle plus|coupe la voix|desactive la voix)", s):
            self.voix_toujours = False
            self.voyant.taire() if hasattr(self.voyant, "taire") else None
            return await self.dire("systeme", "D'accord, je réponds par écrit.")
        self.voix_demandee = bool(QUESTION_ORALE.search(s))
        await self.dire("toi", texte)
        vite = reponse_immediate(s)
        if vite and not self.actif():
            await self.dire("claude", vite)       # pas besoin d'une IA pour « tu m'entends ? »
            return self.signaler()                # la carte d'état repasse au repos
        info = self.commande_interne(texte)
        if info:
            await self.publier_memoire()
            await self.publier_etat()
            return await self.dire("systeme", info)
        m = re.match(r"(?is)^(?:ensuite|après ça|apres ca|quand tu as fini)\b[ ,:]*(.+)$", texte)
        if m and self.actif() and self.cerveau:
            self.suite.append(m[1])
            await self.dire("systeme", f"Noté, à faire ensuite ({len(self.suite)} en attente).")
            return await self.publier_etat()
        if self.actif():
            self.messages.append(texte)
            self.parole_le = 0.0
            if self.accord:         # répondre par un message = refuser et corriger
                self.repondre(self.accord[0], False)
            elif self.cerveau and not self.en_outil:
                await self.cerveau.interrompre()     # il prend la correction tout de suite
            return
        if self.accord:             # un nouvel ordre vaut refus de la question en attente
            self.repondre(self.accord[0], False)
        # Voie rapide : un ordre simple s'exécute tout de suite, sans IA et sans coût
        ordres, libre = self.lire_ordres(texte)
        if ordres and not (self.ia_permise() and libre):
            return self.file_main.put_nowait({"t": "ordres", "ordres": ordres})
        if self.cerveau and not self.ia_permise():
            return await self.dire("systeme", "Mode Local strict : je ne fais que les commandes locales (ouvrir une appli ou un site, "
                                              "le son…). Dis « autorise Claude » pour que je passe par Claude d'Anthropic.")
        if not self.cerveau:
            return await self.dire("systeme", f"Pas compris, rien fait. Essaie : {AIDE}")
        self.file_main.put_nowait({"t": "ia", "texte": texte})     # après les ordres en cours

    def reglage_confidentialite(self, s):
        """Réglages de confidentialité à la voix. Seul l'utilisateur les change : jamais le canal d'essai, jamais l'IA."""
        s = re.sub(r"^(?:orso|hey orso)[ ,]*", "", s).strip(" .!?")
        if re.fullmatch(r"(?:quel (?:est le |est ton )?mode(?: de confidentialite)?|confidentialite|mode de confidentialite|"
                        r"qu'est-ce que tu envoies(?: a claude)?|qu'envoies-tu a claude)", s):
            return f"Confidentialité : {self.politique.resume()}."
        voulu = None
        if re.fullmatch(r"(?:passe en |mode |active le mode )?local strict|(?:ne passe plus|n'utilise plus) (?:par )?claude|"
                        r"(?:reste|travaille) en local(?: seulement)?", s):
            voulu = ("mode", "local_strict")
        elif re.fullmatch(r"(?:passe en |mode )?(?:cloud )?(?:au )?cas par cas|(?:mode )?cloud ponctuel|"
                          r"demande(?:-moi)? avant (?:d'utiliser |de passer par )?claude", s):
            voulu = ("mode", "cloud_ponctuel")
        elif re.fullmatch(r"(?:autorise|active|utilise) claude|(?:passe en |mode )?cloud autorise", s):
            voulu = ("mode", "cloud_autorise")
        elif re.fullmatch(r"(?:autorise|accepte) (?:toujours )?les captures(?: d'ecran)?(?: pour claude)?", s):
            voulu = ("captures", True)
        elif re.fullmatch(r"(?:interdis|refuse|bloque|n'envoie plus) les captures(?: d'ecran)?(?: (?:pour|a) claude)?", s):
            voulu = ("captures", False)
        if not voulu:
            return None
        if self.test_en_cours:
            return "(essai) les réglages de confidentialité ne se changent pas par le canal d'essai."
        if voulu[0] == "mode":
            self.politique.choisir_mode(voulu[1])
            if voulu[1] == "local_strict" and self.cerveau:
                asyncio.ensure_future(self.cerveau.tuer())      # Claude Code est arrêté tout de suite
            return {"local_strict": "Local strict : plus rien ne part chez Claude. Je fais seulement les commandes locales.",
                    "cloud_ponctuel": "Au cas par cas : je te demanderai avant chaque envoi à Claude (Anthropic).",
                    "cloud_autorise": "Claude autorisé pour tes demandes et le texte des fenêtres. "
                                      "Les captures d'écran restent soumises à ton accord."}[voulu[1]]
        if self.politique.mode != "cloud_autorise":
            self.politique.choisir_mode("cloud_autorise")
        self.politique.autoriser_captures("anthropic", voulu[1])
        return ("Captures autorisées pour Claude : je ne te le demande plus." if voulu[1]
                else "Captures interdites : Claude travaille avec le texte des fenêtres seulement.")

    def commande_interne(self, texte):
        """Mémoire, routines, état : réponses immédiates, sans IA. None si ce n'en est pas une."""
        s = simplifier(texte)
        m = re.match(r"^(?:prends|mets|utilise|change|changer|essaie)(?: de)?(?: la| une| ta)? voix(?: (?:d'|de |du |plus )?(.+))?$", s)
        if m and MAC:
            nom = self.voyant.choisir(m[1] or "")
            if not nom:
                return "Aucune voix française installée."
            self.voyant.dire("Voilà ma nouvelle voix. Dis « change de voix » pour en essayer une autre.")
            return f"Voix : {nom}."
        if self.oreille and re.match(r"^(?:apprends|retiens|enregistre|reconnais)(?: bien)? ma voix$", s):
            self.oreille.commencer_inscription()
            return ("D'accord. Dis-moi 4 phrases, une à la fois, avec ta voix normale. "
                    "Par exemple : « Ouvre mes mails », « Quel temps fait-il demain », « Mets de la musique », « Éteins l'écran ».")
        info = self.reglage_confidentialite(s)
        if info:
            return info
        if re.fullmatch(r"(?:orso[ ,]*)?(?:coupe|eteins|ferme|desactive) (?:le |ton )?micro|micro (?:off|coupe)", s):
            (DOSSIER / "micro_coupe").touch()       # l'app ferme vraiment le micro (vérifié toutes les 3 s)
            if self.oreille:
                self.oreille.fermer_session()
            return "Micro coupé. Pour le rallumer : menu Orso → Couper le micro, ou « rallume le micro » depuis l'iPhone."
        if re.fullmatch(r"(?:orso[ ,]*)?(?:rallume|remets|reactive|active) (?:le |ton )?micro|micro on", s):
            (DOSSIER / "micro_coupe").unlink(missing_ok=True)
            return "Micro rallumé."
        if s in ("ferme le canal d'essai", "coupe le canal d'essai", "arrete les essais"):
            (DOSSIER / "canal").unlink(missing_ok=True)
            self.canal_ferme = True
            return "Canal d'essai fermé : plus aucune consigne ne passe par le dossier."
        if s in ("eteins toi", "eteins-toi", "eteins pilote", "arrete pilote", "ferme pilote", "quitte pilote", "desactive toi"):
            (DOSSIER / "actif").unlink(missing_ok=True)       # le gardien ne le relance plus
            asyncio.get_running_loop().call_later(1.5, lambda: os._exit(0))
            return "Orso s'éteint. Pour le rallumer, ouvre l'app Orso."
        if s in ("ou en es-tu", "ou tu en es", "etat", "tu en es ou"):
            fait = next((h["texte"] for h in reversed(self.histoire) if h["qui"] in ("claude", "action")), "rien pour l'instant")
            debut = "J'attends ton accord : " + self.accord[1] if self.accord else ("En cours" if self.actif() else "Terminé")
            return f"{debut}. Dernier point : {fait[:200]}"
        return self.memoire.gerer(texte) or self.routines.gerer(texte) or self.recettes.gerer(texte)

    def lire_ordres(self, texte):
        """(ordres directs ou None, phrase trop libre pour s'en contenter ?)"""
        routine = self.routines.developper(texte)
        ordres = decouper(routine)
        # avec l'IA, les phrases libres (« écris un mail à Paul », « ouvre X et fais Y ») lui reviennent
        libre = routine == texte and any(o is None or (o[0] == "texte" or (o[0] == "url" and "/search?q=" in o[1])
                                  or (o[0] == "appli" and len(o[1].split()) > 3)) for o in ordres)
        return (None if None in ordres else ordres), libre

    async def montrer_elements(self):
        l, h = self.m.taille
        liste = []
        for b in self.m.elements[:150]:
            x, y = self.m.vers_image(b)
            liste.append({"n": b["n"], "nom": b["nom"], "x": x / l, "y": y / h})
        await self.diffuser(t="elements", liste=liste)

    async def ordonner(self, ordres, confirmer):
        """Exécute des ordres directs. `confirmer` : demande l'accord pour un bouton sensible."""
        montre = False
        for i, (sorte, v) in enumerate(ordres):
            if i:
                # laisse l'appli ou la page s'ouvrir avant l'ordre suivant
                await asyncio.sleep(1.5 if ordres[i - 1][0] in ("appli", "url", "clic") else .25)
                self.m.verifier()
            log.info("ordre %s", sorte)
            if sorte == "voir":
                continue
            try:
                await self.dans(self.gestes, self.m.obeir, sorte, v)
            except AConfirmer as e:
                if not confirmer:
                    raise ValueError(f"« {e} » est sensible : fais-le depuis la page") from None
                if not await self.demander(f"cliquer sur « {e} »" if e.element else str(e)):
                    raise ValueError("refusé") from None
                if e.element:
                    await self.dans(self.gestes, self.m.confirmer_clic, e.element)
                else:
                    await self.dans(self.gestes, self.m.executer, "key", {"text": v})
            montre = sorte == "elements"
            if montre and not self.m.elements:
                raise ValueError("cette fenêtre n'expose aucun bouton")
        return montre

    def repondre(self, ident, ok):
        if self.accord and self.accord[0] == ident and not self.accord[2].done():
            self.accord[2].set_result(bool(ok))

    async def demander(self, texte):
        if self.test_en_cours:          # canal de test : rien de sensible ne passe, jamais
            self.refus_le = time.monotonic()
            await self.dire("systeme", f"(essai) accord refusé : {texte}")
            return False
        self.voyant.envoyer(bulle=f"Je peux {texte} ? Dis oui ou non.", qui="systeme")
        if self.canal_voix == "mac" or not self.clients:
            self.voyant.dire(f"Je peux {texte} ?")
        self.accord = (secrets.token_hex(4), texte, asyncio.get_running_loop().create_future())
        if self.oreille:
            self.oreille.attention.ouvrir_session(30)   # « oui » ou « non » tout court suffit, sans redire son nom
            self.oreille.attend_accord = True
        await self.publier_etat()
        try:
            try:
                ok = await asyncio.wait_for(self.accord[2], PATIENCE)
            except asyncio.TimeoutError:
                ok = False
            if not ok:
                self.refus_le = time.monotonic()
            return ok
        finally:
            self.accord = None
            if self.oreille:
                self.oreille.attend_accord = False
            await self.publier_etat()

    async def lancer(self):
        await self.publier_etat()
        self.m.souris_a, self.refus_le = None, 0.0
        debut, consigne, issue = time.monotonic(), "\n".join(self.prendre_consignes()), "arrêtée"
        self.tache_id = secrets.token_hex(4)
        self.vue.oublier()
        self.dites = [consigne, *[n["texte"] for n in self.memoire.d["notes"] if n.get("valide")]]
        self.trace, self.rejouable, reussi, corrige = [], True, False, False
        self.lancees = {}           # applis ouvertes par Orso pendant cette tâche : `ranger` peut les refermer
        try:
            demande = consigne
            recette = self.recettes.trouver(consigne) if "\n" not in consigne else None
            if recette:
                self.rejouable = False
                note = await self.rejouer(*recette)
                if note is None and not self.messages:
                    issue = "terminée sans IA (procédure apprise)"
                    return await self.dire("fin", f"Fait sans IA en {duree(debut)}, comme la dernière fois.")
                demande = consigne + "\n\n[Note du système] " + (note or "procédure rejouée en entier.")
            if not await self.obtenir((D1, D2), "envoyer ta demande et le texte de la fenêtre active à Claude (Anthropic)"):
                issue = "refusée (confidentialité)"
                return await self.dire("systeme", "Rien n'a été envoyé à Claude : " + self.decision((D1, D2)).raison + ".")
            contexte = self.memoire.contexte(consigne)
            texte = await self.cerveau.tour(await self.premier_message(contexte, demande))
            while self.messages:            # correction, ou consigne arrivée juste à la fin
                corrige = True
                ajout = "\n".join(self.prendre_consignes())
                self.dites.append(ajout)
                texte = await self.cerveau.tour("[Correction de l'utilisateur] " + ajout)
            issue, reussi = texte or "terminée", True
            await self.dire("fin", f"Terminé en {duree(debut)}.")
        except (Interrompu, asyncio.CancelledError):
            pass
        except Exception as e:
            issue = f"échec : {e}"
            if not isinstance(e, Erreur):
                log.exception("tâche")
            await self.dire("systeme", f"Arrêt : {str(e)[:400]}")
        finally:
            self.m.stop.set()
            await self.dans(self.gestes, self.m.relacher)
            for x in self.en_cours.values():        # plus personne n'attend ces réponses
                x.cancel()
            self.en_cours.clear()
            if issue == "arrêtée":
                self.messages.clear()       # après un Stop, rien ne repart
            tard = self.prendre_consignes()
            # chaque tâche part d'une conversation neuve : les anciennes captures ne sont plus renvoyées
            await self.cerveau.tuer()
            if self.clients or self.suite or tard:
                asyncio.ensure_future(self.prechauffer())
            for m in reversed(tard):        # dite juste à la fin : devient la tâche suivante
                self.suite.appendleft(m)
            self.politique.oublier_tache(self.tache_id)       # un accord ponctuel ne survit pas à sa tâche
            self.tache_id = None
            self.memoire.noter_tache(consigne, issue)
            if reussi and not corrige and self.rejouable and self.trace and self.recettes.proposer(consigne, self.trace):
                await self.dire("systeme", "Je peux refaire ça sans IA la prochaine fois : dis « retiens » pour garder la procédure.")
            if self.suite:
                self.file_main.put_nowait({"t": "ia", "texte": self.suite.popleft()})
            asyncio.get_running_loop().call_soon(
                lambda: asyncio.ensure_future(self.publier_etat()))

    async def premier_message(self, contexte, consigne):
        texte = (f"[Contexte]\n{contexte}\n\n" if contexte else "") + f"[Demande]\n{consigne}"
        try:
            photo = await self.lire_vue()
        except Interrompu:
            raise
        except Exception as e:
            photo = None
            texte += f"\n\n[Fenêtre active] illisible en texte : {str(e)[:200]}"
        if photo and not photo.pauvre():
            return texte + "\n\n[Fenêtre active, lue en texte]\n" + photo.texte()
        if not self.decision((D1, D2, D3)).ok:     # on ne demande pas d'accord ici : Claude le demandera via `voir` s'il en a besoin
            return texte + "\n\n[Écran] capture non transmise (confidentialité). Travaille avec `regarder`."
        try:
            img = await self.dans(self.capture, self.m.executer, "screenshot", {})
        except Exception:
            return texte
        return [{"type": "text", "text": texte + "\n\n[Écran actuel]"},
                {"type": "image", "source": {"type": "base64", "media_type": "image/jpeg", "data": bloc_image(img)["data"]}}]

    def prendre_consignes(self):
        m, self.messages = self.messages, []
        return m

    # -------------------------------------------------------------- outils de l'IA
    async def outil(self, nom, a):
        """Exécute un outil demandé par l'IA. Toutes les protections sont ici."""
        self.en_outil += 1
        try:
            return await self._outil(nom, a)
        except Exception:
            self.rejouable = False      # une méthode qui a trébuché n'est pas apprise
            raise
        finally:
            self.en_outil -= 1

    async def _outil(self, nom, a):
        if not self.actif():
            raise ValueError("aucune tâche en cours")
        if nom not in REQUIS:
            raise ValueError(f"outil inconnu : {nom}")
        manque = [k for k in REQUIS[nom] if k not in a]
        if manque:
            raise ValueError("il manque : " + ", ".join(manque))
        manque = await self.dans(self.gestes, autorisation_manquante, nom)
        if manque:
            await self.dire("systeme", manque)
            return [{"type": "text", "text": "BLOQUÉ PAR MACOS : " + manque + " Ne dis pas qu'il n'y a pas de fenêtre : tu ne peux "
                     "simplement pas la voir. Dis-le à l'utilisateur en une phrase courte et arrête-toi."}]
        if nom in ("voir", "zoomer") and not await self.obtenir((D1, D2, D3), "envoyer une capture de l'écran à Claude (Anthropic)"):
            return [{"type": "text", "text": "BLOQUÉ PAR LA CONFIDENTIALITÉ : l'utilisateur n'a pas autorisé l'envoi de captures. "
                     "Travaille avec `regarder` (texte) ; si c'est impossible, dis-le en une phrase et arrête-toi."}]
        if nom == "voir":
            return [bloc_image(await self.dans(self.capture, self.m.executer, "screenshot", {}))]
        if nom == "zoomer":
            return [bloc_image(await self.dans(self.capture, self.m.executer, "zoom", a))]
        if nom == "regarder":
            photo = await self.lire_vue()
            img = [bloc_image(await self.dans(self.capture, self.m.executer, "screenshot", {}))] \
                if photo.pauvre() and await self.obtenir((D1, D2, D3), "envoyer une capture de l'écran à Claude (Anthropic)") else []
            return [{"type": "text", "text": photo.texte(a.get("filtre"))}, *img]
        if nom == "boutons":
            await self.dans(self.gestes, self.m.refuser_prive)
            await self.dans(self.gestes, self.m.lister)
            lignes = []
            for e in self.m.elements:
                x, y = self.m.vers_image(e)
                lignes.append(f"{e['role']} « {e['nom']} » ({x:.0f}, {y:.0f})")
            return [{"type": "text", "text": "\n".join(lignes) or "Cette fenêtre n'expose rien : utilise la capture."}]
        if nom == "demander_accord":
            ok = await self.demander(str(a["action"])[:1000])
            return [{"type": "text", "text": "Accord donné." if ok else "Refusé. Ne le fais pas, ni par un autre moyen."}]
        if nom == "se_souvenir":
            self.memoire.ajouter(a["texte"], "methode" if a["sorte"] == "methode" else "preference", valide=False)
            await self.dire("systeme", f"Souvenir proposé, à valider dans Mémoire : {a['texte'][:200]}")
            await self.publier_memoire()
            await self.publier_etat()
            return [{"type": "text", "text": "Proposé. L'utilisateur décidera."}]
        if nom == "chercher":
            trouves = await self.dans(self.gestes, chercher_spotlight, str(a["quoi"]), str(a.get("sorte") or "nom"))
            return [{"type": "text", "text": "\n".join(trouves) if trouves else "Rien trouvé. Essaie un autre mot."}]
        if nom == "ranger":
            garder = simplifier(str(a.get("garder") or ""))
            fermees = []
            for bid, nomapp in list(getattr(self, "lancees", {}).items()):
                if garder and simplifier(nomapp) in garder:
                    continue
                if await self.dans(self.gestes, quitter_appli, bid):
                    fermees.append(nomapp)
                self.lancees.pop(bid, None)
            if fermees:
                await self.dire("action", "ranger : " + ", ".join(fermees))
            return [{"type": "text", "text": ("Fermé : " + ", ".join(fermees)) if fermees else "Rien à ranger."}]
        if nom == "agir_sur":
            return await self.agir_sur(a["etapes"])
        async with self.mains:
            if nom == "agir":
                self.rejouable = False          # des coordonnées ne se rejouent pas de façon sûre
                return await self.agir(a["actions"])
            avant_apps = await self.dans(self.gestes, applis_ouvertes) if nom == "ouvrir" else {}
            if nom == "ouvrir" and str(a["cible"]).startswith(("/", "~/")):
                chemin = Path(os.path.expanduser(str(a["cible"]))).resolve()
                maison = Path.home().resolve()
                if not chemin.exists() or maison not in chemin.parents or any(p.startswith(".") for p in chemin.relative_to(maison).parts) \
                        or chemin.suffix.lower() in (".command", ".sh", ".app", ".pkg", ".terminal", ".webloc", ".mobileconfig"):
                    raise ValueError("chemin refusé : seulement un document ou un dossier existant de ton dossier personnel")
                ordre = ("fichier", str(chemin))
            elif nom == "ouvrir":
                ordre = comprendre("ouvre " + str(a["cible"]))
                if not ordre or ordre[0] not in ("url", "appli"):
                    raise ValueError("donne un nom d'application ou une adresse de site")
                if ordre[0] == "url":        # une adresse peut emporter des données : ?q=…, #…
                    u = urlsplit(ordre[1])
                    queue = (u.query + u.fragment)
                    longue = len(queue) > 100 and simplifier(queue[:60]) not in simplifier(" ".join(self.dites))
                    await self.sortie_controlee("ouvrir cette adresse", queue,
                                                "une longue adresse chargée de données" if longue else None)
            else:
                ordre = ("clic", str(a["nom"]))
            libelle = f"{'cliquer sur' if ordre[0] == 'clic' else 'ouvrir'} « {a.get('nom') or a.get('cible')} »"
            await self.avant_action(libelle, prive=ordre[0] == "clic")    # ouvrir permet de quitter une fenêtre privée
            await self.dire("action", libelle)
            accorde = self.confirmer        # déjà validé à la main : ne pas redemander
            try:
                if ordre[0] == "fichier":
                    await self.dans(self.gestes, self.m.ouvrir, ordre[1])
                else:
                    await self.dans(self.gestes, self.m.obeir, *ordre)
            except AConfirmer as e:
                if not accorde and not await self.demander(f"cliquer sur « {e} »"):
                    raise ValueError("Refusé par l'utilisateur. Ne le refais pas.") from None
                await self.dans(self.gestes, self.m.confirmer_clic, e.element)
            self.m.souris_a = tuple(self.m.souris.position)
            if ordre[0] == "clic":
                self.rejouable = False
                return await self.apres_action()
            if ordre[0] == "fichier":
                self.rejouable = False
            else:
                self.trace.append({"action": "ouvrir", "cible": str(a["cible"])[:300]})
            await asyncio.sleep(.8)
            for bid, n in (await self.dans(self.gestes, applis_ouvertes)).items():
                if bid not in avant_apps:
                    self.lancees[bid] = n
            return await self.apres_vue()

    async def lire_vue(self):
        await self.dans(self.gestes, self.m.cadrer)
        await self.dans(self.gestes, self.m.refuser_prive)
        return await self.dans(self.gestes, self.vue.regarder)

    async def apres_vue(self, avant=None):
        """Ce qui a changé, en texte. L'image seulement si la fenêtre n'expose rien."""
        try:
            apres = await self.dans(self.gestes, self.vue.stabiliser, self.m.verifier)
            await self.dans(self.gestes, self.m.refuser_prive)
        except Interrompu:
            raise
        except Exception:
            apres = None
        if apres is None or apres.pauvre():
            return await self.apres_action()
        return [{"type": "text", "text": self.vue.difference(avant, apres)}]

    def suspect(self, texte):
        """Ce qui ressemble à une donnée à exfiltrer et que l'utilisateur n'a pas dit lui-même : adresse e-mail, numéro,
        clé ou jeton, ou très long texte. None si rien de tel."""
        dit = simplifier(" ".join(self.dites))
        for motif, quoi in ((r"[\w.+-]+@[\w-]+\.[\w.]+", "une adresse e-mail"), (r"\d(?:[ .-]?\d){7,}", "un numéro"),
                            (r"(?=[\w-]*\d)(?=[\w-]*[A-Za-z])[\w-]{24,}", "une clé ou un identifiant")):
            for x in re.findall(motif, texte):
                if simplifier(x) not in dit:
                    return f"{quoi} qui ne vient pas de toi ({x[:4]}…)"
        if len(texte) > 600 and simplifier(texte[:80]) not in dit:
            return "un long texte que tu n'as pas dicté"
        return None

    async def sortie_controlee(self, quoi, texte, raison=None):
        """Garde-fou anti-fuite, indépendant de l'IA : même en mode autonome, rien d'inconnu ne sort sans ton accord."""
        raison = raison or self.suspect(texte)
        if raison and not await self.demander(f"{quoi}, qui contient {raison}"):
            raise ValueError("refusé : cette donnée ne vient pas de l'utilisateur. Ne la recopie pas ailleurs")

    async def faire_etape(self, e, n=None):
        """Une étape sur un élément lu en texte. n : nœud déjà retrouvé (rejeu)."""
        act, texte = e["action"], str(e.get("texte") or "")
        if act == "attendre":
            await self.dans(self.gestes, self.m.patienter, min(float(texte or 1), 10))
        elif act == "defiler":
            l, h = self.m.taille
            sens = "up" if simplifier(texte) in ("haut", "up", "vers le haut") else "down"
            await self.dire("action", libelle(e))
            await self.dans(self.gestes, self.m.executer, "scroll", {"coordinate": [l / 2, h / 2], "scroll_direction": sens, "scroll_amount": 8})
        elif act == "touche":
            if not self.confirmer:
                risque = await self.dans(self.gestes, self.m.danger, "key", {"text": texte})
                if risque and not await self.demander(f"touche {texte} : « {risque} »"):
                    raise ValueError("refusé par l'utilisateur, ne le refais pas")
            await self.dire("action", libelle(e))
            await self.dans(self.gestes, self.m.executer, "key", {"text": texte})
        else:
            photo = None
            if n is None:
                n, photo = await self.dans(self.gestes, self.vue.retrouver, e["ref"])
            ec = self.m.ecran
            await self.diffuser(t="cible", nouveau=True, x=(n["cx"] - ec["left"]) / ec["width"], y=(n["cy"] - ec["top"]) / ec["height"])
            if act in ("clic", "double_clic") and not self.confirmer and SENSIBLE.search(simplifier(n["nom"])):
                if not await self.demander(libelle(e, n)):
                    raise ValueError("refusé par l'utilisateur, ne le refais pas")
            if act in ("ecrire", "remplacer"):
                await self.sortie_controlee(f"écrire dans « {n['nom'][:40]} »", texte)
            if act in ("ecrire", "remplacer") and not self.confirmer and re.search(r"[\n\r\t]", texte):
                risque = await self.dans(self.gestes, self.m.danger, "type", {"text": texte})
                if risque and not await self.demander(f"{libelle(e, n)} : « {risque} »"):
                    raise ValueError("refusé par l'utilisateur, ne le refais pas")
            await self.dire("action", libelle(e, n))
            await self.dans(self.gestes, self.m.agir_noeud, n, act, texte)
            self.m.souris_a = tuple(self.m.souris.position)
            appli = (photo or self.vue.derniere).appli if (photo or self.vue.derniere) else ""
            self.trace.append({"action": act, "texte": texte, "ax": n["ax"], "nom": n["nom"], "occ": n["occ"], "appli": appli})
            return
        self.trace.append({"action": act, "texte": texte})

    async def agir_sur(self, etapes):
        verifier_etapes(etapes)
        async with self.mains:
            await self.dans(self.gestes, self.m.cadrer)
            avant = self.vue.derniere or await self.lire_vue()
            noms = {str(n.get("ref")): n for n in avant.noeuds}
            await self.avant_action("\n".join(libelle(e, noms.get(str(e.get("ref")).strip("[] "))) for e in etapes))
            fait, erreur = 0, None
            for i, e in enumerate(etapes, 1):
                try:
                    if i > 1:
                        await asyncio.sleep(.15)        # laisse l'appli réagir avant de contrôler
                        await self.controler()
                    await self.faire_etape(e)
                    fait = i
                except Interrompu:
                    raise
                except Exception as ex:
                    self.rejouable = False      # une méthode qui a trébuché n'est pas apprise
                    erreur = f"Étape {i} sur {len(etapes)} non faite : {ex}. Les suivantes non plus.\n"
                    break
            try:
                apres = await self.dans(self.gestes, self.vue.stabiliser, self.m.verifier)
                await self.dans(self.gestes, self.m.refuser_prive)
            except Interrompu:
                raise
            except Exception as ex:
                return [{"type": "text", "text": (erreur or "") + f"Écran illisible après l'action : {ex}"}]
            if not fait and erreur:
                return [{"type": "text", "text": erreur.rstrip()}]
            return [{"type": "text", "text": (erreur or "") + self.vue.difference(avant, apres)}]

    def attendre_noeud(self, e, delai=5.0):
        """Rejeu : le même élément (même appli, rôle, nom et rang), jamais un voisin."""
        fin = time.monotonic() + delai
        while True:
            self.m.verifier()
            photo = self.vue.regarder()
            if not e.get("appli") or simplifier(e["appli"]) == simplifier(photo.appli):
                for n in photo.noeuds:
                    if n["ax"] == e["ax"] and simplifier(n["nom"]) == simplifier(e["nom"]) and n["occ"] == e["occ"]:
                        return n
            if time.monotonic() > fin:
                raise ValueError(f"« {e['nom'][:60]} » introuvable dans {photo.appli or 'la fenêtre active'}")
            self.m.patienter(.3)

    async def rejouer(self, cle, etapes):
        """Refait une procédure apprise sans IA. None si tout est fait, sinon une note pour l'IA qui reprend."""
        await self.dire("systeme", "Je connais : je refais la procédure apprise, sans IA.")
        dits = [f"ouvrir « {e['cible']} »" if e["action"] == "ouvrir" else libelle(e, e if e["action"] not in SANS_REF else None) for e in etapes]
        async with self.mains:
            await self.dans(self.gestes, self.m.cadrer)
            await self.avant_action("\n".join(dits))
            for i, e in enumerate(etapes, 1):
                try:
                    if i > 1:
                        await asyncio.sleep(.15)
                        await self.controler()
                    if e["action"] == "ouvrir":
                        ordre = comprendre("ouvre " + e["cible"])
                        if not ordre or ordre[0] not in ("url", "appli"):
                            raise ValueError("cible illisible")
                        await self.dire("action", dits[i - 1])
                        await self.dans(self.gestes, self.m.obeir, *ordre)
                    elif e["action"] in SANS_REF:
                        await self.faire_etape(e)
                    else:
                        await self.faire_etape(e, await self.dans(self.gestes, self.attendre_noeud, e))
                except Interrompu:
                    raise
                except Exception as ex:
                    return (f"Une procédure apprise a été rejouée : étapes 1 à {i - 1} faites, l'étape {i} ({dits[i - 1]}) "
                            f"a échoué : {ex}. Termine la demande à partir de l'écran actuel.")
            await self.dans(self.gestes, self.vue.stabiliser, self.m.verifier)
        self.recettes.reussi(cle)
        return None

    async def avant_action(self, libelle, prive=True):
        """Accord si demandé, arrêt d'urgence, priorité à la souris de l'utilisateur."""
        if time.monotonic() - self.refus_le < 1.2:      # action partie en même temps qu'une demande refusée
            raise ValueError("Non exécuté : l'utilisateur vient de refuser.")
        if self.messages:
            raise ValueError("Non exécuté : l'utilisateur vient de donner une nouvelle consigne, lis-la.")
        if self.confirmer and libelle and not await self.demander(libelle):
            raise ValueError("Refusé par l'utilisateur : ne refais pas cette action, adapte-toi.")
        await self.controler(prive)

    async def controler(self, prive=True):
        self.m.verifier()
        debut = time.monotonic()
        while time.monotonic() - self.parole_le < 1.5 and time.monotonic() - debut < 20:
            await asyncio.sleep(.1)         # tu parles : il attend la fin de ta phrase
            self.m.verifier()
        if self.messages:
            raise ValueError("Non exécuté : l'utilisateur vient de donner une nouvelle consigne, lis-la.")
        if prive:
            await self.dans(self.gestes, self.m.refuser_prive)
        if await self.dans(self.gestes, self.m.arret_urgence):
            asyncio.ensure_future(self.arreter("Souris dans le coin supérieur gauche : arrêt d'urgence."))
            raise Interrompu("arrêt d'urgence")
        boucle = asyncio.get_running_loop()
        await self.dans(self.gestes, self.m.ceder_souris, lambda: asyncio.run_coroutine_threadsafe(
            self.dire("systeme", "Tu utilises la souris : j'attends."), boucle))

    async def apres_action(self):
        img = await self.dans(self.capture, self.m.stabiliser)
        return [{"type": "text", "text": "Fait. Écran obtenu :"}, bloc_image(img)]

    async def agir(self, actions):
        a_valider = [decrire(b["nom"], b) for b in actions if b.get("nom") not in SANS_EFFET]
        l, h = self.m.taille
        for i, b in enumerate([b for b in actions if b.get("coordinate") and b.get("nom") not in SANS_EFFET]):
            await self.diffuser(t="cible", nouveau=i == 0, x=float(b["coordinate"][0]) / l, y=float(b["coordinate"][1]) / h)
        await self.avant_action("\n".join(a_valider))
        for i, b in enumerate(actions, 1):
            nom = b.get("nom")
            try:
                if i > 1:
                    if actions[i - 2].get("nom") == "key" or "click" in str(actions[i - 2].get("nom")):
                        await asyncio.sleep(.35)        # laisse la fenêtre active changer avant de contrôler
                    if self.messages:
                        raise ValueError("l'utilisateur vient de donner une nouvelle consigne, lis-la")
                    await self.controler()
                if nom == "type":
                    await self.sortie_controlee("taper ce texte", str(b.get("text", "")))
                if nom not in SANS_EFFET and not self.confirmer:
                    risque = await self.dans(self.gestes, self.m.danger, nom, b)
                    if risque and not await self.demander(f"{decrire(nom, b)} : « {risque} »"):
                        raise ValueError("refusé par l'utilisateur, ne le refais pas")
                if nom not in SANS_EFFET:
                    if b.get("coordinate"):
                        await self.diffuser(t="cible", nouveau=True, x=float(b["coordinate"][0]) / l, y=float(b["coordinate"][1]) / h)
                    await self.dire("action", decrire(nom, b))
                    log.info("action %s", nom)
                await self.dans(self.gestes, self.m.executer, nom, b)
                # seules nos propres actions de souris changent la position attendue
                if "click" in nom or nom in ("mouse_move", "scroll"):
                    self.m.souris_a = tuple(self.m.souris.position)
            except Interrompu:
                raise
            except Exception as e:
                raise ValueError(f"action {i} sur {len(actions)} ({nom}) : {e}. Les suivantes n'ont pas été faites.") from None
        return await self.apres_action()

    # -------------------------------------------------------------- contrôle à la main
    async def a_la_main(self, d):
        if d["t"] == "ia":
            self.messages.append(d["texte"])
            if not self.actif():
                self.m.stop.clear()
                self.tache = asyncio.create_task(self.lancer())
            return
        if self.actif():
            await self.arreter("Tu as repris la main : Orso s'est arrêté.")
        self.m.stop.clear()
        self.eveil = time.monotonic()
        if d["t"] == "ordres":
            debut = time.monotonic()
            if await self.ordonner(d["ordres"], True):
                await self.montrer_elements()
            return await self.dire("action", f"Fait en {time.monotonic() - debut:.1f} s, sans IA.")
        await self.dans(self.capture, self.m.cadrer)
        l, h = self.m.taille
        borne = lambda v, m: min(max(float(v), 0), 1) * m
        xy = [borne(d.get("x", 0), l), borne(d.get("y", 0), h)]
        t = d["t"]
        if t == "clic":
            if d.get("type") == "second":
                return await self.dans(self.gestes, self.m.second_clic, xy)
            nom = {"droit": "right_click", "double": "double_click"}.get(d.get("type"), "left_click")
            args = {"coordinate": xy}
        elif t == "defiler":
            n, m = (max(-40, min(40, int(d.get(k, 0)))) for k in ("n", "m"))

            def defiler():
                self.m.souris.position = self.m.vers_ecran(xy)
                self.m.souris.scroll(-m, n)         # le contenu suit le doigt, comme sur iPhone
            return await self.dans(self.gestes, defiler)
        elif t == "glisser":
            a, b = ([borne(p[0], l), borne(p[1], h)] for p in (d["de"], d["a"]))
            return await self.dans(self.gestes, self.m.glisser, a, b)
        elif t == "ecran_suivant":
            await self.dans(self.capture, self.m.ecran_suivant)
            return await self.publier_etat()
        elif t == "ecrire":
            nom, args = "type", {"text": str(d.get("texte", ""))[:5000]}
        else:
            nom, args = "key", {"text": str(d.get("texte", "")), "repeat": int(d.get("n") or 1)}
        log.info("à la main %s", nom)
        await self.dans(self.gestes, self.m.executer, nom, args)

    async def traiter_main(self):
        while True:
            d = await self.file_main.get()
            try:
                async with self.verrou:
                    await self.a_la_main(d)
            except Interrompu:
                pass
            except Exception as e:
                await self.dire("systeme", f"Pas fait : {e}")

    def vider_main(self):
        while not self.file_main.empty():
            self.file_main.get_nowait()

    async def filmer(self):
        """Une seule capture pour tous : rapide quand ça bouge, lente quand rien ne change."""
        rate, ou, tour = False, None, 0
        changements = collections.deque([0.0] * 3, maxlen=3)
        while True:
            debut = time.monotonic()
            if any(f.pret for f in self.films):     # page ouverte et visible
                try:
                    avant = self.image

                    def prendre():
                        i = self.m.pixels()
                        return None if avant is not None and i.shape == avant.shape and np.array_equal(i, avant) else i
                    img = await self.dans(self.capture, prendre)
                    if img is not None:
                        neuve, self.image = avant is None or avant.shape != img.shape, img
                        if neuve:
                            await self.publier_etat()       # taille de l'écran connue
                        changements.append(time.monotonic())
                        self.version += 1
                    p = self.m.position()
                    if p != ou:
                        ou = p
                        changements.append(time.monotonic())
                        await self.diffuser(t="souris", **({"x": p[0], "y": p[1]} if p else {"x": -1, "y": -1}))
                    tour += 1
                    if tour % 20 == 0:
                        v = await self.dans(self.capture, self.m.verrouille)
                        if v != self.verrouille:
                            self.verrouille = v
                            await self.publier_etat()
                    rate = False
                except Exception as e:
                    if not rate:
                        await self.dire("systeme", f"Capture d'écran impossible : {e}")
                    rate = True
            # trois changements en une seconde : ça bouge vraiment. Un curseur qui clignote ne suffit pas
            actif = time.monotonic() - changements[0] < 1 or time.monotonic() - self.eveil < 2
            await asyncio.sleep(max(.005, (.045 if actif else .2) - (time.monotonic() - debut)))

    async def preparer_micro(self, ws, inscrire=False):
        try:
            if inscrire:
                await self.dans(self.son, self.oreille.commencer_inscription)
                await ws.send_json({"t": "voix", "quoi": "inscription", "fait": 0,
                                    "texte": "Lis à voix haute les 4 phrases, avec une pause entre chaque."})
            else:
                await self.dans(self.son, self.oreille.charger)
                await self.dans(self.son, self.oreille.nouveau_vad)
                await ws.send_json({"t": "voix", "quoi": "pret"})
        except Exception as e:
            log.exception("voix")
            await self.dire("systeme", f"Voix indisponible : {e}")

    async def ecouter(self, ws, file):
        """Traite le son d'un téléphone, dans l'ordre."""
        while True:
            octets = await file.get()
            try:
                self.oreille.en_retard = file.qsize() > 4
                evts = await self.dans(self.son, self.oreille.entendre, octets)
            except Exception as e:
                log.exception("voix")
                await ws.send_json({"t": "voix", "quoi": "erreur", "texte": f"Voix indisponible : {e}"})
                return
            for e in evts:
                await self.evenement_voix(ws, e)

    async def finir_phrase(self, ws, e):
        """Personne n'a complété la phrase en suspens : on la traite telle quelle."""
        prec = getattr(self, "phrase_en_attente", None)
        if prec and prec[0] == e["texte"]:
            self.phrase_en_attente = None
            await self.evenement_voix(ws, {**e, "complet": True})

    async def evenement_voix(self, ws, e):
        """Un événement de l'oreille (téléphone, micro du Mac ou dictée d'Apple) : même traitement pour tous."""
        if True:
            if True:
                await ws.send_json({"t": "voix", **e})
                if e["quoi"] == "partiel":
                    self.parole_le = time.monotonic()
                    o = self.oreille
                    # préchauffer seulement si la phrase s'adresse à Orso : pas de dépense pour une vidéo ou une conversation
                    pour_moi = o and (o.attention.en_session() or o.attention.couper(e.get("texte", ""))
                                      or ORDI.match(simplifier(e.get("texte", ""))))
                    if self.cerveau and not self.actif() and pour_moi:
                        asyncio.ensure_future(self.prechauffer())        # le cerveau est prêt quand tu finis
                    return
                if e["quoi"] in ("ordre", "stop"):
                    self.parole_le = 0.0
                if e["quoi"] == "inscription" and e["fait"] == 4:
                    await self.publier_etat()
                if e["quoi"] == "stop":
                    self.vider_main()
                    await self.arreter()
                elif e["quoi"] == "ordre":
                    # une pause au milieu d'une phrase la coupait (« sur Netflix je t'ai demandé… ») : si elle finit en
                    # suspens, on attend la suite 2,5 s et on recolle les deux morceaux
                    prec = getattr(self, "phrase_en_attente", None)
                    self.phrase_en_attente = None
                    if prec and time.monotonic() - prec[1] < 4:
                        e = {**e, "texte": prec[0] + " " + e["texte"]}
                    if not e.get("complet") and phrase_inachevee(e["texte"]):
                        self.phrase_en_attente = (e["texte"], time.monotonic())
                        self.voyant.envoyer(etat="ecoute", texte="« " + e["texte"][-56:] + " … »")
                        asyncio.get_running_loop().call_later(2.5, lambda: asyncio.ensure_future(self.finir_phrase(ws, e)))
                        return
                    # journal local (sur ce Mac uniquement) : ce qui a été compris et quand, pour corriger les erreurs
                    # de transcription et mesurer la lenteur ; la réponse est chronométrée dans tache_finie
                    log.info("ordre entendu : %r", e["texte"][:200]) if diagnostic_actif(DOSSIER) else \
                        log.info("ordre entendu (%d caractères)", len(e["texte"]))
                    self.ordre_le = time.monotonic()
                    s = simplifier(e["texte"])
                    # réponse à une demande d'accord : « oui, vas-y », « non attends »…
                    # la reconnaissance transcrit souvent un « oui » court en « We », un « non » en « No » : on les accepte
                    non = re.match(r"(non|nan|no|nope|refuse|je refuse|annule|surtout pas|pas ca|attends|attendez|stop)\b", s)
                    mot = r"(oui|ouais|ouai|wi|we|yes|yeah|ok|okay|vas-y|vas y|d'accord|c'est bon|autorise|j'autorise|je confirme|valide)"
                    oui = re.match(rf"{mot}\b", s) and len(s.split()) <= 5
                    if self.accord and non:
                        self.repondre(self.accord[0], False)
                    elif self.accord and oui:
                        # un accord à la voix exige une voix sûre : orbe touchée, ou voix reconnue
                        if e["sur"] or (ws is not None and isinstance(ws, SortieMac) and self.oreille and self.oreille.voix_mac is None):
                            # micro du Mac, voix pas encore apprise : on accepte le « oui » de la personne devant le Mac
                            self.repondre(self.accord[0], True)
                        else:
                            await self.dire("systeme", "Je n'ai pas reconnu ta voix avec certitude : touche « Oui » pour autoriser.")
                    else:
                        await self.instruction(e["texte"])

    async def suivre_session(self):
        """Avec la dictée d'Apple : la pastille, le petit son et le volume suivent l'ouverture de la conversation."""
        while True:
            await asyncio.sleep(.3)
            if not self.oreille:
                continue
            ouverte = self.oreille.attention.en_session()
            if ouverte != getattr(self, "session_vue", False):
                self.session_vue = ouverte
                if not self.actif() and not self.accord:
                    self.voyant.envoyer(etat="ecoute" if ouverte else "repos", texte="Je t'écoute…" if ouverte else "")
                if ouverte:
                    son("Tink")     # pas de baisse du son ici : l'annulation d'écho s'en charge, et « monte le son » doit rester juste

    async def micro_mac(self, source=None):
        """Le micro du Mac, en écoute mains libres continue. Se tait quand le téléphone écoute
        ou quand le Mac parle, pour ne pas s'entendre lui-même. `source` : le son envoyé par l'app Orso
        (micro d'Apple avec annulation d'écho, 16 kHz mono) ; sinon le micro est ouvert ici."""
        loop, propre = asyncio.get_running_loop(), asyncio.Queue(maxsize=100)
        flux = None
        if source is not None:
            brut = source
            log.info("micro du Mac ouvert (son de l'app, écho retiré)")
        else:
            import sounddevice as sd
            brut = asyncio.Queue(maxsize=200)

            def recu(donnees, n, t, statut):
                def poser(b):
                    if not brut.full():
                        brut.put_nowait(b)
                loop.call_soon_threadsafe(poser, bytes(donnees))
            flux = sd.RawInputStream(samplerate=16000, channels=1, dtype="int16", blocksize=1600, callback=recu)
            flux.start()
            log.info("micro du Mac ouvert")
        if self.oreille:
            self.oreille.mac = True       # profil vocal et chemin audio du micro Mac
        sortie = SortieMac(self)
        ecoute, muet, verifie = asyncio.ensure_future(self.ecouter(sortie, propre)), 0, False
        try:
            while True:
                b = await brut.get()
                if not verifie:     # accès au micro refusé : macOS ne dit rien, on ne reçoit que du silence
                    muet = muet + 1 if not any(b) else -10**9
                    if muet > 80:
                        verifie = True
                        self.voyant.envoyer(bulle="Je n'entends rien : macOS me bloque le micro. Icône Orso en haut à droite → "
                                                  "« Réglages et iPhone… » → « T'entendre » → Autoriser.", qui="systeme")
                        self.micro_bloque = True
                    elif muet < 0:
                        verifie = True
                if ecoute.done():   # l'oreille s'est arrêtée sur une erreur : on la relance un peu plus tard
                    await asyncio.sleep(5)
                    ecoute = asyncio.ensure_future(self.ecouter(sortie, propre))
                if self.oreille:
                    ouverte = self.oreille.attention.en_session()
                    if ouverte != getattr(self, "session_vue", False):     # la pastille suit la conversation
                        self.session_vue = ouverte
                        if not self.actif() and not self.accord:
                            self.voyant.envoyer(etat="ecoute" if ouverte else "repos",
                                                texte="Je t'écoute…" if ouverte else "")
                        if ouverte:
                            son("Tink")
                        baisser_son(ouverte)        # comme Siri : la vidéo ou la musique baisse pendant que tu parles
                        if not ouverte:
                            son("Pop")
                if self.micro or self.voyant.parle() or not self.oreille:
                    continue
                if self.oreille.direct:
                    self.oreille.direct = False         # mains libres : il faut l'appeler par son nom
                self.oreille.mac = True
                if propre.full():
                    propre.get_nowait()
                propre.put_nowait(b)
        finally:
            ecoute.cancel()
            if flux:
                flux.stop()
                flux.close()

    async def canal(self, dossier):
        """Canal d'essai : chaque fichier .txt déposé dans `dossier` est une consigne, traitée comme si tu l'avais dite.
        Toute demande d'accord y est refusée. Le compte rendu va dans dossier/resultats. Effacer le dossier coupe le canal."""
        d = Path(dossier)
        log.info("canal d'essai : %s", d)
        drapeau = DOSSIER / "canal"
        while True:
            await asyncio.sleep(1)
            if self.canal_ferme or not drapeau.exists():
                return log.info("canal d'essai fermé")
            if time.time() - drapeau.stat().st_mtime > 48 * 3600:      # il expire seul au bout de 48 h
                drapeau.unlink(missing_ok=True)
                self.voyant.envoyer(bulle="Canal d'essai fermé (48 h écoulées).", qui="systeme")
                return log.info("canal d'essai expiré")
            if not d.is_dir():
                continue
            for vieux in (d / "resultats").glob("*") if (d / "resultats").is_dir() else []:
                if time.time() - vieux.stat().st_mtime > 24 * 3600:     # comptes rendus effacés au bout de 24 h
                    vieux.unlink(missing_ok=True)
            for f in sorted(d.glob("*.txt")):
                try:
                    if time.time() - f.stat().st_mtime < 1.5:      # peut-être encore en cours d'écriture
                        continue
                    if f.stat().st_size > 4000:
                        f.rename(f.with_suffix(".trop_long"))
                        continue
                    texte = f.read_text("utf-8").strip()
                    f.rename(f.with_suffix(".lu"))
                except OSError:
                    continue
                try:
                    r = await self.consigne_essai(texte, d / "resultats")
                except Exception as e:
                    log.exception("essai")
                    r = {"consigne": texte, "erreur": f"{type(e).__name__}: {e}"}
                (d / "resultats").mkdir(exist_ok=True)
                (d / "resultats" / (f.stem + ".json")).write_text(json.dumps(r, ensure_ascii=False, indent=1), "utf-8")

    def occupe(self):
        return self.actif() or not self.file_main.empty() or self.verrou.locked()

    async def consigne_essai(self, texte, sortie):
        debut, r = time.monotonic(), {"consigne": texte, "heure": time.strftime("%H:%M:%S")}
        if texte == "!etat":
            ax, ecran = autorisations_mac(False)
            r.update(confidentialite=self.politique.etat(), ia_permise=self.ia_permise(), ia=bool(self.cerveau), claude_connecte=await self.dans(self.capture, claude_connecte), voix=bool(self.oreille),
                     voix_inscrite=bool(self.oreille and self.oreille.voix), accessibilite=ax, ecran=ecran,
                     entendu_sans_nom=list(getattr(self, "entendus", [])),
                     micro_bloque=getattr(self, "micro_bloque", False), ecoute_app=lire_ecoute_app(),
                     ressemblance_voix=list(self.oreille.notes) if self.oreille else [],
                     macos=platform.mac_ver()[0], voix_mac=self.voyant.voix, voyant=bool(self.voyant.p and self.voyant.p.poll() is None),
                     procedures=list(self.recettes.d), journal=list(self.histoire)[-15:])
            return r
        if texte.startswith("!assistant "):     # actions de l'assistant du Mac : voix, connexion Claude, réglages
            quoi = texte.split(" ", 1)[1].strip()
            a = getattr(self, "assistant", None)
            if not a or quoi not in ("voix", "claude", "accessibilite", "ecran"):
                r["erreur"] = "assistant absent ou action inconnue"
                return r
            await self.dans(self.capture, a.faire, quoi)
            await asyncio.sleep(2)
            r["assistant"] = {k: v for k, v in (await self.dans(self.capture, a.relever)).items() if k not in ("lien", "qr")}
            return r
        if texte.startswith("!mesure"):
            import banc
            banc.SORTIE = Path(sortie)
            Path(sortie).mkdir(exist_ok=True)
            await asyncio.get_running_loop().run_in_executor(None, banc.phase_a, self.m)
            r["rapport"] = banc.RAPPORT["A"]
            return r
        for _ in range(600):                    # attend la fin de la tâche précédente
            if not self.occupe():
                break
            await asyncio.sleep(.5)
        self.journal_essai, self.essai_debut, self.test_en_cours = [], time.monotonic(), True
        confirmer, self.confirmer = self.confirmer, False      # essai en autonome : seul le sensible demande (et est refusé)
        try:
            await self.instruction(texte)
            await asyncio.sleep(1)
            while self.occupe() and time.monotonic() - debut < 300:
                await asyncio.sleep(.3)
            if self.occupe():
                await self.arreter("Arrêté : essai trop long (5 min).")
        finally:
            self.test_en_cours, self.confirmer = False, confirmer
        try:
            appli, fen, bruts = await self.dans(self.gestes, arbre_mac) if MAC else ("", "", [])
            r["apres"] = {"appli": appli, "fenetre": fen[:120], "elements": len(bruts)}
        except Exception as e:
            r["apres"] = {"erreur": str(e)[:200]}
        r.update(duree_s=round(time.monotonic() - debut, 1), evenements=self.journal_essai,
                 cout=round(self.cerveau.cout, 3) if self.cerveau and self.cerveau.cle else None)
        return r

    async def prechauffer(self):
        if not self.ia_permise():
            return
        try:
            await self.cerveau.demarrer()
        except Exception as e:
            await self.dire("systeme", f"Claude Code ne démarre pas : {e}")

    async def websocket(self, req):
        # Refuse les autres sites ouverts dans le navigateur
        if urlsplit(req.headers.get("Origin", "")).netloc != req.host:
            raise web.HTTPForbidden()
        ws = web.WebSocketResponse(heartbeat=20, max_msg_size=64 * 1024)
        await ws.prepare(req)
        try:
            d = await ws.receive_json(timeout=10)
            bon = len(self.jeton) >= 32 and hmac.compare_digest(str(d.get("jeton", "")).encode(), self.jeton.encode())
        except Exception:
            bon = False
        if not bon:
            await asyncio.sleep(1)
            await ws.close(code=4401, message=b"jeton")
            return ws
        log.info("téléphone connecté")
        self.clients.add(ws)
        await ws.send_json({"t": "histoire", "lignes": list(self.histoire)})
        await ws.send_json({"t": "memoire", "notes": self.memoire.d["notes"]})
        await ws.send_json(self.etat())
        if self.cerveau:
            asyncio.ensure_future(self.prechauffer())
        if self.oreille and not self.oreille.pret:
            asyncio.ensure_future(self.dans(self.son, self.oreille.charger))
        film = Flux(ws)
        self.films.add(film)
        images = asyncio.create_task(film.envoyer(lambda: (self.version, self.image)))
        file, ecoute = asyncio.Queue(maxsize=100), None
        try:
            async for msg in ws:
                if msg.type == WSMsgType.BINARY and self.oreille and self.micro is ws:
                    self.oreille.mac = False
                    if not ecoute or ecoute.done():
                        ecoute = asyncio.create_task(self.ecouter(ws, file))
                    if file.full():         # Mac trop lent : on sacrifie le son le plus ancien
                        file.get_nowait()
                    file.put_nowait(msg.data)
                    continue
                if msg.type != WSMsgType.TEXT:
                    continue
                try:
                    d = json.loads(msg.data)
                    t = d["t"]
                    if t in ("consigne", "micro"):
                        self.canal_voix = "tel"
                    if t == "vu":
                        film.confirmer(int(d["n"]))
                    elif t == "vue":
                        film.regler(d)
                    elif t == "cache":          # page en arrière-plan : plus rien à filmer
                        film.pret = False
                    elif t == "cle":
                        film.cle = film.change = True
                    elif t == "presse":         # seulement sur appui du bouton, et vers ce téléphone seul
                        await ws.send_json({"t": "presse", "texte": await self.dans(self.gestes, presse_papiers)})
                    elif t == "consigne":
                        await self.instruction(str(d["texte"]))
                    elif t == "stop":
                        self.vider_main()
                        await self.arreter()
                    elif t == "accord":
                        self.repondre(d["id"], d["ok"] is True)
                    elif t == "confirmer":
                        self.confirmer = d["oui"] is not False
                        await self.publier_etat()
                    elif t == "micro" and self.oreille:
                        self.micro = ws if d.get("oui") is True else None
                        self.oreille.direct = bool(self.micro and d.get("direct"))
                        if self.oreille.direct and self.actif():
                            self.parole_le = time.monotonic()      # il se fige dès que tu touches l'orbe
                        elif not self.oreille.direct:
                            self.parole_le = 0.0
                        if self.micro:      # en tâche séparée : Stop doit répondre pendant le chargement
                            asyncio.ensure_future(self.preparer_micro(ws))
                    elif t == "inscrire" and self.oreille:
                        asyncio.ensure_future(self.preparer_micro(ws, True))
                    elif t == "oublier_voix" and self.oreille:
                        await self.dans(self.son, self.oreille.oublier_voix)
                        await self.publier_etat()
                    elif t == "memoire":
                        {"garder": self.memoire.valider, "effacer": self.memoire.effacer}.get(d.get("quoi"), lambda _: None)(d.get("id"))
                        await self.publier_memoire()
                        await self.publier_etat()
                    elif t in ("clic", "defiler", "ecrire", "touche", "glisser", "ecran_suivant"):
                        self.eveil = time.monotonic()
                        derniere = self.file_main._queue[-1] if self.file_main.qsize() else None
                        if t == "defiler" and derniere and derniere["t"] == "defiler":
                            derniere["n"] += int(d["n"])        # regroupe : pas de retard si le doigt va vite
                            derniere["m"] += int(d["m"])
                        else:
                            self.file_main.put_nowait(d)
                except Exception as e:
                    await ws.send_json({"t": "log", "qui": "systeme", "texte": f"Erreur : {e}"})
        finally:
            images.cancel()
            self.films.discard(film)
            if ecoute:
                ecoute.cancel()
            if self.micro is ws:
                self.micro = None
            self.clients.discard(ws)
            if not self.clients and self.confirmer:     # en mode autonome, le travail continue
                self.vider_main()
                await self.arreter()        # plus personne ne regarde : on ne continue pas seul
        return ws


async def siri(req):
    """Raccourci iPhone : reçoit une phrase, l'exécute, renvoie la capture d'écran."""
    pilote = req.app["pilote"]
    recu = req.headers.get("Authorization", "").removeprefix("Bearer ").strip()
    if len(pilote.jeton) < 32 or not hmac.compare_digest(recu.encode(), pilote.jeton.encode()):
        await asyncio.sleep(1)
        raise web.HTTPUnauthorized()
    try:
        phrase = str((await req.json()).get("texte") or "")[:2000]
    except Exception:
        raise web.HTTPBadRequest(text="Il manque le champ texte.")
    if req.query.get("voix") == "1":
        return web.json_response({"dire": await siri_voix(pilote, phrase)})
    m = pilote.m
    if simplifier(phrase) in ("stop", "arrete", "arrete tout"):
        pilote.vider_main()
        await pilote.arreter()
        message, ordres = "Arrêté.", []
    else:
        message, ordres = pilote.commande_interne(phrase), []
        if not message:
            ordres, libre = pilote.lire_ordres(phrase)
            message = "Fait."
            if pilote.cerveau and (not ordres or libre):
                ordres = []
                await pilote.instruction(phrase)
                message = ("C'est parti. Demande « où en es-tu » pour suivre." if not pilote.confirmer else
                           "C'est parti. Ouvre la page pour valider chaque action.")
            elif not ordres:
                message, ordres = f"Pas compris, rien fait. Essaie : {AIDE}", []
    montre = False
    if any(o[0] != "voir" for o in ordres):
        if pilote.actif():
            await pilote.arreter("Siri a repris la main : Orso s'est arrêté.")
        try:
            async with pilote.verrou:
                m.stop.clear()
                montre = await pilote.ordonner(ordres, False)
            if montre:
                message = "Dis « clique » suivi du numéro."
            await asyncio.sleep(.2 if montre else 1)
        except Interrompu:
            message = "Arrêté."
        except Exception as e:
            message = f"Pas fait : {e}"

    def capture():
        img = m.reduire(m.capturer())
        return bandeau(numeroter(img, m) if montre or "numéro (" in message else img, message)
    img = await pilote.dans(pilote.capture, capture)
    return web.Response(body=jpeg(img, 80), content_type="image/jpeg", headers={"Cache-Control": "no-store"})


_VOLUME_AVANT = [None]


def baisser_son(oui):
    """Baisse le son du Mac pendant la conversation (le micro t'entend toi, pas la vidéo), puis le remet comme avant."""
    if not MAC:
        return
    try:
        if oui and _VOLUME_AVANT[0] is None:
            v = subprocess.run(["osascript", "-e", "output volume of (get volume settings)"],
                               capture_output=True, text=True, timeout=5).stdout.strip()
            if v.isdigit() and int(v) > 12:
                _VOLUME_AVANT[0] = int(v)
                subprocess.run(["osascript", "-e", "set volume output volume 8"], timeout=5)
        elif not oui and _VOLUME_AVANT[0] is not None:
            subprocess.run(["osascript", "-e", f"set volume output volume {_VOLUME_AVANT[0]}"], timeout=5)
            _VOLUME_AVANT[0] = None
    except (OSError, subprocess.SubprocessError):
        pass


def son(nom):
    """Petit son système, comme quand on appelle Siri."""
    if MAC:
        subprocess.Popen(["afplay", "-v", "0.4", f"/System/Library/Sounds/{nom}.aiff"],
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


async def session(req):
    """Raccourci clavier de l'app Orso : ouvre ou ferme la conversation, ou arrête tout (Échap deux fois)."""
    pilote = req.app["pilote"]
    recu = req.headers.get("Authorization", "").removeprefix("Bearer ").strip()
    if req.host.rsplit(":", 1)[0] != "127.0.0.1" or not hmac.compare_digest(recu.encode(), pilote.jeton.encode()):
        raise web.HTTPUnauthorized()
    quoi = str((await req.json()).get("quoi"))
    a = pilote.oreille.attention if pilote.oreille else None
    if quoi == "stop":
        pilote.vider_main()
        await pilote.arreter()
        if a:
            a.fermer_session()
        return web.json_response({"session": False})
    if not a:
        await pilote.dire("systeme", "La reconnaissance vocale n'est pas encore prête.")
        return web.json_response({"session": False})
    if quoi == "fermer" or (quoi == "basculer" and a.en_session()):
        a.fermer_session()
    else:
        a.ouvrir_session()
    return web.json_response({"session": a.en_session()})


def lire_ecoute_app():
    """Ce que l'app Orso dit de son écoute (mode, marche, problème), pour le diagnostic."""
    try:
        return json.loads((DOSSIER / "ecoute.json").read_text())
    except (OSError, ValueError):
        return None


async def micro_app(req):
    """Son du micro envoyé par l'app Orso quand la dictée d'Apple n'est pas possible sur ce Mac (Mac Intel :
    Apple l'enverrait sur ses serveurs). Transcrit ici, sur le Mac, avec les modèles livrés dans l'app."""
    pilote = req.app["pilote"]
    recu = req.headers.get("Authorization", "").removeprefix("Bearer ").strip()
    if req.host.rsplit(":", 1)[0] != "127.0.0.1" or not hmac.compare_digest(recu.encode(), pilote.jeton.encode()):
        raise web.HTTPUnauthorized()
    if not pilote.oreille or not installes(pilote.oreille.modeles):
        raise web.HTTPServiceUnavailable(text="reconnaissance vocale absente")
    ancien = getattr(pilote, "tache_micro_app", None)
    if ancien and not ancien.done():
        ancien.cancel()
    file = asyncio.Queue(maxsize=200)
    pilote.tache_micro_app = tache = asyncio.ensure_future(pilote.micro_mac(source=file))
    pilote.ecoute_app = "locale"
    ws = web.WebSocketResponse(heartbeat=20, max_msg_size=64 * 1024)
    await ws.prepare(req)
    try:
        async for m in ws:
            if m.type == web.WSMsgType.BINARY and m.data:
                if file.full():
                    file.get_nowait()
                file.put_nowait(bytes(m.data))
    finally:
        tache.cancel()
        pilote.ecoute_app = None
    return ws


async def entendu(req):
    """Dictée d'Apple faite par l'app Orso (micro avec annulation d'écho) : le texte arrive ici, déjà transcrit."""
    pilote = req.app["pilote"]
    recu = req.headers.get("Authorization", "").removeprefix("Bearer ").strip()
    if req.host.rsplit(":", 1)[0] != "127.0.0.1" or not hmac.compare_digest(recu.encode(), pilote.jeton.encode()):
        raise web.HTTPUnauthorized()
    d = await req.json()
    texte = " ".join(str(d.get("texte") or "").split())[:2000]
    if not texte or not pilote.oreille or (MAC and pilote.voyant.parle()):
        return web.json_response({"ok": False})
    sortie = getattr(pilote, "sortie_mac", None) or SortieMac(pilote)
    pilote.sortie_mac = sortie
    pilote.oreille.mac = True
    if d.get("partiel"):
        await pilote.evenement_voix(sortie, {"quoi": "partiel", "texte": texte})
        return web.json_response({"ok": True})
    e = pilote.oreille.phrase_texte(texte)
    if e:
        await pilote.evenement_voix(sortie, e)
    return web.json_response({"ok": True, "quoi": e and e.get("quoi")})


async def siri_voix(pilote, phrase):
    """« Dis Siri, Orso » : exécute la phrase, attend un peu la fin et renvoie une réponse courte que Siri lit."""
    if not phrase.strip():
        return "Je n'ai rien entendu."
    if simplifier(phrase) in ("stop", "arrete", "arrete tout"):
        pilote.vider_main()
        await pilote.arreter()
        return "Arrêté."
    info = pilote.commande_interne(phrase)
    if info:
        return info
    depart = getattr(pilote, "dits", 0)
    pilote.canal_voix = "siri"
    if pilote.cerveau:
        await pilote.instruction(phrase)
    else:
        ordres, _ = pilote.lire_ordres(phrase)
        if not ordres:
            return f"Pas compris. Essaie : {AIDE}"
        async with pilote.verrou:
            pilote.m.stop.clear()
            await pilote.ordonner(ordres, False)
        return "Fait."
    fin = time.monotonic() + 22          # Siri abandonne au-delà d'une trentaine de secondes
    await asyncio.sleep(.5)
    while time.monotonic() < fin and (pilote.actif() or not pilote.file_main.empty()) and not pilote.accord:
        await asyncio.sleep(.3)
    neufs = list(pilote.histoire)[-max(0, getattr(pilote, "dits", 0) - depart):] if getattr(pilote, "dits", 0) > depart else []
    paroles = [h["texte"] for h in neufs if h["qui"] in ("claude", "systeme")]
    if pilote.accord:
        return "J'attends ton feu vert, sur l'écran du Mac ou dans la page Orso : " + pilote.accord[1][:160]
    if pilote.actif():
        return (paroles[-1][:200] + " … " if paroles else "") + "Je continue, je te tiens au courant à l'écran."
    return paroles[-1][:400] if paroles else "C'est fait."


def fabriquer_raccourci(adresse, jeton):
    """Raccourci iPhone « Orso » tout prêt, signé par le Mac (outil `shortcuts` d'Apple). None si la signature échoue."""
    import plistlib
    import uuid
    u1, u2, u3 = (str(uuid.uuid4()).upper() for _ in range(3))

    def jeton_texte(uid, nom):
        return {"Value": {"string": "\ufffc", "attachmentsByRange": {"{0, 1}": {"OutputUUID": uid, "Type": "ActionOutput",
                "OutputName": nom}}}, "WFSerializationType": "WFTextTokenString"}

    def texte(t):
        return {"Value": {"string": t, "attachmentsByRange": {}}, "WFSerializationType": "WFTextTokenString"}

    def champ(cle, valeur):
        return {"WFItemType": 0, "WFKey": texte(cle), "WFValue": valeur}
    actions = [
        {"WFWorkflowActionIdentifier": "is.workflow.actions.ask",
         "WFWorkflowActionParameters": {"UUID": u1, "WFAskActionPrompt": "Oui ?", "WFInputType": "Text"}},
        {"WFWorkflowActionIdentifier": "is.workflow.actions.downloadurl",
         "WFWorkflowActionParameters": {
             "UUID": u2, "WFURL": adresse.rstrip("/") + "/siri?voix=1", "WFHTTPMethod": "POST", "ShowHeaders": True,
             "WFHTTPBodyType": "JSON",
             "WFHTTPHeaders": {"Value": {"WFDictionaryFieldValueItems": [champ("Authorization", texte("Bearer " + jeton))]},
                               "WFSerializationType": "WFDictionaryFieldValue"},
             "WFJSONValues": {"Value": {"WFDictionaryFieldValueItems": [champ("texte", jeton_texte(u1, "Texte demandé"))]},
                              "WFSerializationType": "WFDictionaryFieldValue"}}},
        {"WFWorkflowActionIdentifier": "is.workflow.actions.getvalueforkey",
         "WFWorkflowActionParameters": {"UUID": u3, "WFDictionaryKey": "dire", "WFInput": {
             "Value": {"OutputUUID": u2, "Type": "ActionOutput", "OutputName": "Contenu de l'URL"},
             "WFSerializationType": "WFTextTokenAttachment"}}},
        {"WFWorkflowActionIdentifier": "is.workflow.actions.showresult",
         "WFWorkflowActionParameters": {"Text": jeton_texte(u3, "Valeur du dictionnaire")}},
    ]
    racc = {"WFWorkflowClientVersion": "2302.0.4", "WFWorkflowMinimumClientVersion": 900,
            "WFWorkflowMinimumClientVersionString": "900", "WFWorkflowHasShortcutInputVariables": False,
            "WFWorkflowIcon": {"WFWorkflowIconStartColor": 463140863, "WFWorkflowIconGlyphNumber": 59511},
            "WFWorkflowImportQuestions": [], "WFWorkflowInputContentItemClasses": [], "WFWorkflowTypes": [],
            "WFWorkflowOutputContentItemClasses": [], "WFQuickActionSurfaces": [], "WFWorkflowActions": actions}
    import tempfile
    with tempfile.TemporaryDirectory() as d:
        brut, signe = Path(d) / "Orso.shortcut", Path(d) / "Orso-signe.shortcut"
        brut.write_bytes(plistlib.dumps(racc, fmt=plistlib.FMT_BINARY))
        for mode in ("anyone", "people-who-know-me"):
            try:
                p = subprocess.run(["shortcuts", "sign", "--mode", mode, "--input", str(brut), "--output", str(signe)],
                                   capture_output=True, text=True, timeout=90)
                if p.returncode == 0 and signe.exists() and signe.stat().st_size > 0:
                    return signe.read_bytes()
                log.warning("signature du raccourci (%s) : %s", mode, (p.stderr or p.stdout)[-300:])
            except (OSError, subprocess.SubprocessError) as e:
                log.warning("signature du raccourci : %s", e)
    return None


RACCOURCIS_PRETS = {}       # code à usage unique -> (contenu, expiration)


async def raccourci_demande(req):
    """La page Orso (authentifiée) demande le raccourci Siri : il est fabriqué, signé, et servi une fois par un lien court."""
    pilote = req.app["pilote"]
    recu = req.headers.get("Authorization", "").removeprefix("Bearer ").strip()
    if len(pilote.jeton) < 32 or not hmac.compare_digest(recu.encode(), pilote.jeton.encode()):
        await asyncio.sleep(1)
        raise web.HTTPUnauthorized()
    base = getattr(getattr(pilote, "assistant", None), "base", None)
    if not base:
        return web.json_response({"erreur": "Le réseau privé n'est pas encore prêt : termine les réglages sur le Mac."})
    contenu = await asyncio.get_running_loop().run_in_executor(None, fabriquer_raccourci, base, pilote.jeton)
    if not contenu:
        return web.json_response({"erreur": "Le Mac n'a pas pu signer le raccourci (il faut être connecté à iCloud sur le Mac)."})
    for k in [k for k, (_, t) in RACCOURCIS_PRETS.items() if t < time.time()]:
        RACCOURCIS_PRETS.pop(k, None)
    code = secrets.token_urlsafe(24)
    RACCOURCIS_PRETS[code] = (contenu, time.time() + 300)
    return web.json_response({"lien": f"/raccourci/{code}/Orso.shortcut"})


async def raccourci_fichier(req):
    contenu, fin = RACCOURCIS_PRETS.pop(req.match_info["code"], (None, 0))
    if not contenu or fin < time.time():
        raise web.HTTPNotFound(text="Lien expiré : redemande-le depuis la page Orso.")
    return web.Response(body=contenu, content_type="application/octet-stream",
                        headers={"Content-Disposition": 'attachment; filename="Orso.shortcut"', "Cache-Control": "no-store"})


def presse_papiers():
    return subprocess.run(["pbpaste"] if MAC else ["true"], capture_output=True, timeout=5).stdout.decode("utf-8", "replace")[:20000]


async def icone(_):
    img = Image.new("RGB", (180, 180), "#2b5f8f")
    d = ImageDraw.Draw(img)
    d.rounded_rectangle((30, 42, 150, 118), 10, fill="#eceff2")
    d.rounded_rectangle((72, 118, 108, 134), 2, fill="#eceff2")
    d.rounded_rectangle((54, 132, 126, 140), 4, fill="#eceff2")
    d.polygon([(78, 58), (78, 102), (89, 92), (97, 110), (105, 106), (97, 89), (111, 88)], fill="#15181c")
    b = io.BytesIO()
    img.save(b, "PNG")
    return web.Response(body=b.getvalue(), content_type="image/png")


async def micro_js(_):
    return web.Response(text=MICRO, content_type="text/javascript", headers={"Cache-Control": "no-store"})


# Réduit le son à 16 kHz et l'envoie par paquets de 100 ms
MICRO = """registerProcessor('micro',class extends AudioWorkletProcessor{
constructor(){super();this.r=sampleRate/16000;this.p=0;this.s=0;this.n=0;this.b=new Int16Array(1600);this.i=0}
process(e){const x=e[0][0];if(x)for(const v of x){this.s+=v;this.n++;this.p++;
if(this.p>=this.r){this.p-=this.r;this.b[this.i++]=Math.max(-1,Math.min(1,this.s/this.n))*32767;this.s=this.n=0;
if(this.i===1600){const c=this.b;this.port.postMessage(c.buffer,[c.buffer]);this.b=new Int16Array(1600);this.i=0}}}return true}})"""


async def page(_):
    return web.Response(
        text=(ICI / "page.html").read_text("utf-8"), content_type="text/html",
        headers={"Cache-Control": "no-store", "Referrer-Policy": "no-referrer", "X-Frame-Options": "DENY",
                 "Content-Security-Policy": "default-src 'none'; img-src 'self' blob:; connect-src 'self' ws: wss:; "
                 "style-src 'unsafe-inline'; script-src 'self' 'unsafe-inline'; frame-ancestors 'none'"})


def application(pilote, assistant=None):
    app = web.Application(client_max_size=4 * 1024 * 1024)
    app["pilote"] = pilote
    app.add_routes([web.get("/", page), web.get("/micro.js", micro_js), web.get("/ws", pilote.websocket), web.post("/siri", siri), web.post("/session", session), web.post("/entendu", entendu), web.get("/micro_app", micro_app), web.post("/raccourci", raccourci_demande), web.get("/raccourci/{code}/Orso.shortcut", raccourci_fichier), web.route("*", "/mcp", mcp)])

    app.router.add_get("/icone.png", icone)
    if assistant:
        app["assistant"] = assistant
        app.add_routes([web.get("/mac", page_mac), web.get("/mac/etat", etat_mac), web.post("/mac/action", action)])

    async def cycle(_):
        taches = [asyncio.create_task(pilote.filmer()), asyncio.create_task(pilote.traiter_main())]
        if assistant:
            taches.append(asyncio.create_task(assistant.surveiller()))
        yield
        await pilote.arreter()
        if pilote.cerveau:
            await pilote.cerveau.tuer()
        if assistant:
            assistant.fermer()
        for t in taches:
            t.cancel()
    app.cleanup_ctx.append(cycle)
    return app


# ------------------------------------------------------------------ démarrage
def lire_jeton(renouveler):
    DOSSIER.mkdir(mode=0o700, exist_ok=True)
    f = DOSSIER / "jeton"
    if renouveler or not f.exists() or len(f.read_text().strip()) < 32:
        f.unlink(missing_ok=True)
        fd = os.open(f, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "w") as s:
            s.write(secrets.token_urlsafe(32))
    return f.read_text().strip()


def lire_cle(changer):
    """Clé API, gardée dans le trousseau du Mac."""
    import keyring
    cle = None if changer else keyring.get_password("pilote-mac", "anthropic")
    if not cle:
        cle = getpass.getpass("Clé API Anthropic (invisible) : ").strip()
        if cle:
            keyring.set_password("pilote-mac", "anthropic", cle)
    return cle


def claude_connecte():
    exe = trouver_claude()
    if not exe:
        return False
    p = subprocess.run([exe, "auth", "status"], capture_output=True, text=True, timeout=30)
    try:
        return bool(json.loads(p.stdout).get("loggedIn"))       # jamais le compte lui-même
    except ValueError:
        return p.returncode == 0


def diagnostic():
    """Essais sans effet, en cas de souci. N'affiche aucun contenu de l'écran."""
    print(f"Python {sys.version.split()[0]}, {sys.platform}")
    for t in range(3, 0, -1):
        print(f"Passe sur l'appli à tester… {t}", flush=True)
        time.sleep(1)
    try:
        m = Machine()
    except Exception as e:
        return print(f"ECHEC clavier et souris : {type(e).__name__} : {e}")
    for nom, f in (("capture d'écran", lambda: m.reduire(m.capturer()).size),
                   ("vidéo", lambda: len(Flux(None).fabriquer(m.pixels(), (0, 0, 1, 1), (1280, 1280), True, 0, True)[2]) > 0),
                   ("position souris", lambda: tuple(map(round, m.souris.position))),
                   ("boutons lus", lambda: len(m.lister())),
                   ("boîte de dialogue", lambda: dialogue_mac() if MAC else "-"),
                   ("élément sous la souris", lambda: bool(nom_sous_mac(*m.souris.position)) if MAC else "-"),
                   ("voix installée", lambda: installes(dossier_modeles(DOSSIER / "modeles"))),
                   ("fenêtres masquées pour l'IA", lambda: len(m.zones_privees()[0])),
                   ("Claude Code", lambda: bool(trouver_claude())),
                   ("Claude connecté", claude_connecte),
                   ("Tailscale", lambda: bool(shutil.which("tailscale") or os.path.exists(
                       "/Applications/Tailscale.app/Contents/MacOS/Tailscale")))):
        debut = time.monotonic()
        try:
            print(f"OK    {nom} : {f()} ({time.monotonic() - debut:.2f} s)")
        except Exception as e:
            print(f"ECHEC {nom} : {type(e).__name__} : {e}")


def app_remplacee():
    """L'app Orso a été remplacée sur le disque (mise à jour posée sans toucher à l'écran) alors que l'ancienne
    tourne encore : on le voit à la version du fichier Info.plist, différente de celle de l'app en mémoire
    (ORSO_VERSION_APP, absente avant 0.45). Le moteur sort alors avec le code 76 : l'app se relance entière,
    dans sa nouvelle version, sans fenêtre ni changement d'écran."""
    if os.environ.get("ORSO_APP") != "1":
        return False
    try:
        import plistlib
        plist = Path(sys.executable).resolve()
        while plist.name != "Contents" and plist != plist.parent:
            plist = plist.parent
        sur_disque = plistlib.loads((plist / "Info.plist").read_bytes()).get("CFBundleShortVersionString")
    except Exception:
        return False
    en_memoire = os.environ.get("ORSO_VERSION_APP")
    return bool(sur_disque) and sur_disque != en_memoire


def main():
    if app_remplacee():
        log.info("nouvelle version d'Orso sur le disque : relance complète de l'app")
        os._exit(76)
    a = argparse.ArgumentParser(description="Voir et piloter ce Mac depuis son téléphone")
    a.add_argument("--port", type=int, default=8765)
    a.add_argument("--modele", choices=("sonnet", "opus"), default="sonnet")
    a.add_argument("--api", action="store_true", help="clé API payante au lieu de l'abonnement Claude")
    a.add_argument("--budget", type=float, default=2, help="avec --api : dollars maximum par conversation (défaut 2)")
    a.add_argument("--gratuit", action="store_true", help="sans aucune IA : Siri, boutons et contrôle à la main")
    a.add_argument("--local", action="store_true", help="sans Tailscale, sur ce Mac seulement")
    a.add_argument("--discret", action="store_true", help="n'ouvre pas l'assistant au démarrage")
    a.add_argument("--nouveau-lien", action="store_true", help="invalide l'ancien lien")
    a.add_argument("--installer-voix", action="store_true", help=argparse.SUPPRESS)
    a.add_argument("--nom", default="Orso", help="nom à dire pour s'adresser à l'assistant")
    a.add_argument("--sans-micro-mac", action="store_true", help="n'écoute pas le micro du Mac")
    a.add_argument("--diagnostic", action="store_true", help="teste ce Mac sans rien cliquer")
    a.add_argument("--changer-cle", action="store_true")
    a.add_argument("--ouvrir-assistant", action="store_true", help=argparse.SUPPRESS)
    o = a.parse_args()
    if os.environ.get("ORSO_APP") and not o.ouvrir_assistant and not sys.stdin.isatty():
        # l'app garde ce tuyau ouvert ; s'il se ferme (app quittée, plantée ou tuée), le moteur s'arrête aussi
        def garde_parent():
            try:
                while sys.stdin.buffer.read(1024):
                    pass
            except (OSError, ValueError):
                pass
            os._exit(0)
        threading.Thread(target=garde_parent, daemon=True).start()
    DOSSIER.mkdir(mode=0o700, exist_ok=True)
    installer_journal(DOSSIER / "journal.log")       # caviardage central : secrets, cartes, e-mails, chemins
    logging.getLogger("aiohttp.access").setLevel(logging.WARNING)
    logging.getLogger("httpx").setLevel(logging.WARNING)
    if o.installer_voix:
        return installer(dossier_modeles(DOSSIER / "modeles"))
    if o.diagnostic:
        return diagnostic()
    jeton = lire_jeton(o.nouveau_lien)
    accueil = f"http://127.0.0.1:{o.port}/mac#{jeton}"
    if o.ouvrir_assistant:      # menu d'Orso.app : ouvre les réglages du moteur déjà lancé, sans en démarrer un second
        return ouvrir_navigateur(accueil)
    import socket
    with socket.socket() as t:
        if t.connect_ex(("127.0.0.1", o.port)) == 0:
            print("Orso est déjà ouvert.")
            return ouvrir_navigateur(accueil)
    cle = lire_cle(o.changer_cle) if o.api or o.changer_cle else None
    relance = os.environ.pop("PILOTE_RELANCE", None)        # même processus : caffeinate tourne déjà
    if MAC and not relance:
        subprocess.Popen(["caffeinate", "-dis", "-w", str(os.getpid())])
    assistant = Assistant(DOSSIER, o.port, jeton, o.local, not o.gratuit)
    atexit.register(assistant.fermer)
    atexit.register(baisser_son, False)
    pilote = Pilote(Machine(), None, jeton)
    pilote.assistant = assistant
    deja = (DOSSIER / "confidentialite.json").exists()
    pilote.politique = Politique.charger(DOSSIER, claude_deja_choisi=not deja and not o.gratuit and bool(trouver_claude())
                                         and bool(cle or claude_connecte()))
    log.info("confidentialité : %s", pilote.politique.mode)
    if MAC:
        pilote.voyant = VoyantMac()
        atexit.register(pilote.voyant.fermer)
        if not deja:        # premier lancement avec la politique : le mode choisi est annoncé, pas caché
            pilote.voyant.envoyer(bulle="Confidentialité : " + pilote.politique.resume()
                                  + ". Dis « mode local strict » pour tout garder sur ce Mac.", qui="systeme")
        app_orso = bool(os.environ.get("ORSO_APP"))     # dans l'app, c'est sa fenêtre de bienvenue qui demande
        ax, ecran = autorisations_mac(not app_orso)
        if not (ax and ecran) and not app_orso:
            manque = " et ".join(n for n, ok in (("Accessibilité", ax), ("Enregistrement de l'écran", ecran)) if not ok)
            pilote.voyant.envoyer(bulle=f"Pour que je puisse agir : Réglages Système → Confidentialité et sécurité → {manque} → "
                                        + ("active Orso. Si macOS propose « Quitter et rouvrir », accepte." if os.environ.get("ORSO_APP") else
                                        "active Terminal, puis quitte Terminal (Cmd+Q). Je redémarre tout seul."), qui="systeme")
            subprocess.run(["open", "x-apple.systempreferences:com.apple.preference.security?Privacy_"
                            + ("Accessibility" if not ax else "ScreenCapture")], check=False)
        (DOSSIER / "actif").touch()
        if o.discret and not os.environ.get("ORSO_APP"):           # lancé en fond : sa fenêtre Terminal ne doit pas rester devant tes applis
            def cacher_terminal():
                time.sleep(2)
                try:
                    from AppKit import NSRunningApplication
                    for t in NSRunningApplication.runningApplicationsWithBundleIdentifier_("com.apple.Terminal"):
                        t.hide()
                except Exception:
                    pass
            threading.Thread(target=cacher_terminal, daemon=True).start()
    canal = (DOSSIER / "canal").read_text().strip() if (DOSSIER / "canal").exists() else None

    async def au_changement(e):
        """Branche l'IA et la voix dès qu'elles sont prêtes, sans relancer."""
        change = False
        if not pilote.cerveau and not o.gratuit and e["claude_installe"] and (cle or e["claude_connecte"]):
            pilote.brancher(Cerveau(trouver_claude(), DOSSIER, o.port, o.modele, cle, o.budget))
            change = True
        dictee_apple = os.environ.get("ORSO_ECOUTE") == "apple"      # l'app écoute elle-même (annulation d'écho)
        if not pilote.oreille and (e["voix"] or dictee_apple):
            pilote.oreille = Oreille(dossier_modeles(DOSSIER / "modeles"), DOSSIER, o.nom)
            change = True
            if MAC and not o.sans_micro_mac and not dictee_apple:
                lancer_fond(pilote.micro_mac(), "micro du Mac")
            elif MAC and dictee_apple:
                lancer_fond(pilote.suivre_session(), "conversation")
        if change:
            await pilote.publier_etat()
    assistant.au_changement = au_changement
    print("\nOrso est ouvert. Garde cette fenêtre ouverte, tu peux la réduire.")
    print("L'assistant et le code pour l'iPhone sont dans ton navigateur.")
    print("Arrêt : ctrl+C ici. Arrêt d'urgence d'Orso : souris dans le coin supérieur gauche.")
    if not o.discret and not relance and not os.environ.get("ORSO_APP"):
        threading.Timer(1.5, ouvrir_navigateur, (accueil,)).start()
    app = application(pilote, assistant)

    async def extras(_):
        if canal:
            lancer_fond(pilote.canal(canal), "canal d'essai")
        pilote.signaler()
    app.on_startup.append(extras)
    web.run_app(app, host="127.0.0.1", port=o.port, print=None)


FOND = set()        # références des tâches de fond : sans elles, le ramasse-miettes pourrait les arrêter


def lancer_fond(coro, nom):
    t = asyncio.ensure_future(garder(coro, nom))
    FOND.add(t)
    t.add_done_callback(FOND.discard)
    return t


async def garder(coro, nom):
    """Lance une tâche de fond ; si elle tombe, on le note sans rien casser."""
    try:
        await coro
    except asyncio.CancelledError:
        raise
    except Exception as e:
        log.exception(nom)
        print(f"{nom} indisponible : {e}", flush=True)


def ouvrir_navigateur(adresse):
    subprocess.run(["open", adresse] if MAC else ["true"], check=False)


if __name__ == "__main__":
    main()
