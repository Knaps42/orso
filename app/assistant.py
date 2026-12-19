"""Assistant d'installation : une page sur le Mac, avec l'état de chaque étape et un bouton pour la faire.

Accessible seulement depuis ce Mac, avec le jeton. Les actions possibles sont une liste fixe.
"""
import asyncio, hmac, io, json, logging, os, plistlib, re, shutil, subprocess, sys, threading, time
from pathlib import Path

from aiohttp import web

from cerveau import trouver_claude
from oreille import dossier_modeles, installer, installes

log = logging.getLogger("pilote")
MAC = sys.platform == "darwin"
REGLAGES = "x-apple.systempreferences:com.apple.preference.security?Privacy_"
APPLI_IPHONE = "https://apps.apple.com/app/tailscale/id1470499037"
LANCEUR = Path.home() / "Applications" / "Pilote Mac.command"
AGENT = Path.home() / "Library" / "LaunchAgents" / "local.pilote-mac.plist"


APP = bool(os.environ.get("ORSO_APP"))                     # lancé par Orso.app (et non par les scripts)
RESEAU = os.environ.get("ORSO_RESEAU_ETAT")                 # état du réseau privé intégré à l'app


def lire_reseau():
    try:
        return json.loads(Path(RESEAU).read_text()) if RESEAU else {}
    except (OSError, ValueError):
        return {}


def trouver_tailscale():
    # d'abord la version sans droits administrateur installée avec Pilote (~/.pilote-mac/bin/tailscale)
    for c in (Path.home() / ".pilote-mac" / "bin" / "tailscale", shutil.which("tailscale"),
              "/Applications/Tailscale.app/Contents/MacOS/Tailscale", "/usr/local/bin/tailscale"):
        if c and os.path.exists(c):
            return str(c)
    return None


def permissions():
    """(écran, accessibilité). Lu dans un processus neuf : macOS garde l'ancienne réponse dans le nôtre."""
    if not MAC:
        return True, True
    code = ("import Quartz,ApplicationServices as A;"
            "print(int(Quartz.CGPreflightScreenCaptureAccess()),int(A.AXIsProcessTrusted()))")
    try:
        a, b = subprocess.run([sys.executable, "-c", code], capture_output=True, text=True, timeout=20).stdout.split()
        return a == "1", b == "1"
    except (ValueError, subprocess.SubprocessError):
        return False, False


class Assistant:
    def __init__(self, dossier, port, jeton, local=False, avec_ia=True):
        self.dossier, self.port, self.jeton = Path(dossier), port, jeton
        self.local, self.avec_ia = local, avec_ia
        self.base, self.partage, self.lien_https, self.souci = None, None, None, ""
        self.etapes = {}
        self.voix = None            # avancement du téléchargement
        self.demarre_avec = permissions()
        self.au_changement = None

    # ---------------------------------------------------------- états
    def relever(self):
        """État réel de chaque étape. Appelé hors de la boucle principale."""
        ecran, acces = permissions()
        self.lier()
        exe = trouver_claude()
        connecte = False
        if exe and self.avec_ia:
            connecte = self.etapes.get("claude_connecte") or self.claude_connecte(exe)
        self.etapes = {
            "ecran": ecran, "accessibilite": acces,
            "relancer": ecran and not self.demarre_avec[0],
            "tailscale_installe": bool(trouver_tailscale()), "tailscale": bool(self.base), "https": self.lien_https,
            "souci": self.souci, "claude_installe": bool(exe), "claude_connecte": bool(connecte), "ia": self.avec_ia,
            "voix": installes(dossier_modeles(self.dossier / "modeles")), "voix_avance": self.voix,
            "demarrage": AGENT.exists(), "lanceur": LANCEUR.exists() and not APP,
            "app": APP, "connexion": getattr(self, "connexion", None), "claude_avance": getattr(self, "claude_avance", None)}
        if APP:
            self.etapes["tailscale_installe"] = True
        return self.etapes

    @staticmethod
    def claude_connecte(exe):
        try:
            p = subprocess.run([exe, "auth", "status"], capture_output=True, text=True, timeout=30)
            return bool(json.loads(p.stdout).get("loggedIn"))       # jamais le compte lui-même
        except (ValueError, subprocess.SubprocessError, OSError):
            return False

    def lier(self):
        """Partage l'outil sur le réseau privé Tailscale, dès que Tailscale est prêt."""
        if RESEAU:          # dans l'app, le réseau privé est intégré : on lit simplement son état
            r = lire_reseau()
            self.connexion = r.get("lien") if r.get("etat") == "NeedsLogin" else None
            self.base = f"https://{r['nom']}" if r.get("https") and r.get("nom") else None
            self.lien_https = r.get("reglage") or None
            self.souci = ("Connecte Orso à ton compte Tailscale." if self.connexion else r.get("souci") or
                          ("" if self.base else "Démarrage du réseau privé…"))
            return
        if self.local or (self.partage and self.partage.poll() is None):
            return
        self.base = None
        exe = trouver_tailscale()
        if not exe:
            self.souci = "Tailscale n'est pas encore installé."
            return
        try:
            s = json.loads(subprocess.run([exe, "status", "--json"], capture_output=True, text=True, timeout=15).stdout)
            nom = ((s.get("Self") or {}).get("DNSName") or "").rstrip(".")
        except (ValueError, subprocess.SubprocessError, OSError):
            nom = ""
        if not nom or s.get("BackendState") != "Running":
            self.souci = "Ouvre Tailscale et connecte-toi."
            return
        # au premier plan : le partage disparaît quand l'outil s'arrête
        p = subprocess.Popen([exe, "serve", str(self.port)], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        lignes = []
        threading.Thread(target=lambda: [lignes.append(x) for x in p.stdout], daemon=True).start()
        for _ in range(16):
            time.sleep(.25)
            m = re.search(r"https://login\.tailscale\.com/\S+", "".join(lignes))
            if m:           # HTTPS pas encore autorisé : Tailscale donne le lien pour le faire
                self.lien_https, self.souci = m[0], "Autorise HTTPS sur ton compte Tailscale."
                p.terminate()
                return
            if p.poll() is not None:
                self.souci = "Tailscale a refusé le partage : " + "".join(lignes).strip()[-200:]
                return
        self.partage, self.base, self.lien_https, self.souci = p, f"https://{nom}", None, ""

    def fermer(self):
        if self.partage and self.partage.poll() is None:
            self.partage.terminate()

    # ---------------------------------------------------------- actions (liste fixe)
    def faire(self, quoi):
        ouvrir = lambda *a: subprocess.run(["open", *a], check=False, timeout=15)
        if quoi == "ecran":
            if MAC:
                import Quartz
                Quartz.CGRequestScreenCaptureAccess()
                ouvrir(REGLAGES + "ScreenCapture")
        elif quoi == "accessibilite":
            if MAC:
                from ApplicationServices import AXIsProcessTrustedWithOptions, kAXTrustedCheckOptionPrompt
                AXIsProcessTrustedWithOptions({kAXTrustedCheckOptionPrompt: True})
                ouvrir(REGLAGES + "Accessibility")
        elif quoi == "tailscale" and APP:
            if getattr(self, "connexion", None):        # page de connexion officielle de Tailscale
                ouvrir(self.connexion)
        elif quoi == "tailscale":
            if trouver_tailscale():
                ouvrir("-a", "Tailscale")
            else:
                ouvrir("https://tailscale.com/download/mac")
        elif quoi == "https":
            if self.lien_https:
                ouvrir(self.lien_https)
        elif quoi == "claude" and not trouver_claude():
            # installé par le programme officiel d'Anthropic, sans modification : chacun se connecte avec son propre compte
            if not getattr(self, "claude_avance", None):
                self.claude_avance = "Installation de Claude Code…"
                threading.Thread(target=self.installer_claude, daemon=True).start()
        elif quoi == "claude":
            exe = trouver_claude()
            if exe:         # ouvre la page de connexion officielle dans le navigateur
                subprocess.Popen([exe, "auth", "login"], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        elif quoi == "voix":
            if self.voix is None or self.voix.startswith("Échec"):
                self.voix = "Téléchargement…"
                threading.Thread(target=self.telecharger, daemon=True).start()
        elif quoi == "demarrage":
            if AGENT.exists():
                AGENT.unlink()
            elif LANCEUR.exists():
                AGENT.parent.mkdir(parents=True, exist_ok=True)
                AGENT.write_bytes(plistlib.dumps({"Label": "local.pilote-mac", "RunAtLoad": True,
                                                  "ProgramArguments": ["/usr/bin/open", str(LANCEUR)]}))
        elif quoi == "relancer" and APP:
            self.fermer()       # l'app se relance entière : macOS n'applique l'autorisation d'écran qu'à ce prix
            threading.Timer(.5, lambda: os._exit(76)).start()
        elif quoi == "relancer":
            self.fermer()
            os.environ["PILOTE_RELANCE"] = "1"
            threading.Timer(.5, lambda: os.execv(sys.executable, [sys.executable, *sys.argv])).start()
        else:
            raise ValueError("action inconnue")

    def installer_claude(self):
        try:
            p = subprocess.run(["/bin/bash", "-c", "curl -fsSL https://claude.ai/install.sh | bash"],
                               capture_output=True, text=True, timeout=600)
            self.claude_avance = None if p.returncode == 0 and trouver_claude() else f"Échec : {(p.stderr or p.stdout)[-150:]}"
            if self.claude_avance is None and trouver_claude():
                self.faire("claude")        # enchaîne sur la connexion
        except Exception as e:
            self.claude_avance = f"Échec : {str(e)[:150]}"

    def telecharger(self):
        try:
            installer(dossier_modeles(self.dossier / "modeles"), lambda t: setattr(self, "voix", t))
            self.voix = None
        except BaseException as e:
            log.exception("voix")
            self.voix = f"Échec : {str(e)[:150]}"

    async def surveiller(self):
        """Refait le point régulièrement : souvent pendant l'installation, rarement ensuite."""
        boucle = asyncio.get_running_loop()
        while True:
            try:
                e = await boucle.run_in_executor(None, self.relever)
                if self.au_changement:
                    await self.au_changement(e)
                fini = all(e[k] for k in ("ecran", "accessibilite", "tailscale")) and (e["claude_connecte"] or not e["ia"])
            except Exception:
                log.exception("assistant")
                fini = False
            await asyncio.sleep(30 if fini and self.voix is None else 3)

    def lien(self):
        return f"{self.base or f'http://127.0.0.1:{self.port}'}/#{self.jeton}"


def qr(texte):
    import segno
    b = io.BytesIO()
    segno.make(texte, error="m").save(b, kind="svg", scale=5, border=3, dark="#15181c", light="#fff", xmldecl=False)
    return b.getvalue().decode()


def _autoriser(req):
    """Jeton, et seulement depuis ce Mac : le nom d'hôte est différent quand on vient de Tailscale."""
    a = req.app["assistant"]
    hote = req.host.rsplit(":", 1)[0]
    recu = req.headers.get("Authorization", "").removeprefix("Bearer ")
    if hote != "127.0.0.1" or req.headers.get("Tailscale-User-Login") or not hmac.compare_digest(recu.encode(), a.jeton.encode()):
        raise web.HTTPUnauthorized()
    return a


async def etat(req):
    a = _autoriser(req)
    e = dict(a.etapes)
    if e.get("tailscale"):
        e["qr"] = qr(a.lien())
        e["lien_iphone"] = a.lien()         # l'app Orso dessine le code elle-même
    e["qr_appli"] = qr(APPLI_IPHONE)
    e["telephones"] = len(req.app["pilote"].clients)
    return web.json_response(e, headers={"Cache-Control": "no-store"})


async def action(req):
    a = _autoriser(req)
    quoi = str((await req.json()).get("quoi"))
    await asyncio.get_running_loop().run_in_executor(None, a.faire, quoi)
    return web.json_response({"ok": True})


async def page_mac(req):
    if req.host.rsplit(":", 1)[0] != "127.0.0.1":
        raise web.HTTPNotFound()
    return web.Response(text=(Path(__file__).resolve().parent / "mac.html").read_text("utf-8"), content_type="text/html", headers={
        "Cache-Control": "no-store", "Referrer-Policy": "no-referrer", "X-Frame-Options": "DENY",
        "Content-Security-Policy": "default-src 'none'; connect-src 'self'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; frame-ancestors 'none'"})
