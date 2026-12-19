"""Banc d'essai sur un vrai Mac. Ne clique rien en phase A ; en phase B, quelques tâches inoffensives.

Résultats dans le dossier « resultats » à côté de ce fichier : des mesures et des noms d'applis,
sans le contenu de tes fenêtres (sauf la Calculatrice et TextEdit, qui ne montrent que les essais).
"""
import asyncio, json, plistlib, platform, subprocess, sys, time, traceback
from pathlib import Path

ICI = Path(__file__).resolve().parent
sys.path.insert(0, str(ICI))
import pilote_mac as P
from ecran import Vue, preparer

SORTIE = ICI.parent / "resultats"
HORO = time.strftime("%Y%m%d-%H%M%S")
RAPPORT = {"date": HORO, "mac": {}, "A": [], "B": []}
EXTRAITS_OK = {"com.apple.calculator", "com.apple.TextEdit"}    # applis sans données perso : extrait de texte gardé
PRIVE = ("mail", "messages", "notes", "photos", "contacts", "1password", "bitwarden", "keychain", "trousseau",
         "banque", "bank", "wallet", "sparrow", "monero", "electrum", "ledger", "whatsapp", "signal", "telegram",
         "steam", "zomboid", "game", "jeu", "epic", "xcode", "install", "uninstall", "setup", "updater")


def ecrire():
    SORTIE.mkdir(exist_ok=True)
    (SORTIE / f"banc-{HORO}.json").write_text(json.dumps(RAPPORT, ensure_ascii=False, indent=1), "utf-8")
    lignes = [f"Banc Pilote {HORO} — macOS {RAPPORT['mac'].get('macos')} {RAPPORT['mac'].get('arch')}", "", "PHASE A (lecture en texte, rien cliqué)"]
    for a in RAPPORT["A"]:
        if "erreur" in a:
            lignes.append(f"  {a['nom']:<28} ERREUR {a['erreur'][:80]}")
        else:
            lignes.append(f"  {a['nom']:<28} {a['lecture_s']:>5.2f} s  {a['elements']:>4} éléments, {a['nommes']:>4} nommés, "
                          f"{a['texte_car']:>5} car. texte vs {a['image_ko']:>4} Ko image  {'PAUVRE → image' if a['pauvre'] else 'texte OK'}")
    lignes += ["", "PHASE B (tâches avec Claude)"]
    for b in RAPPORT["B"]:
        lignes.append(f"  {'OK ' if b.get('reussi') else 'NON'} {b['tache'][:60]:<60} {b.get('duree_s', 0):>6.1f} s, "
                      f"{b.get('actions', 0)} actions, {b.get('requetes_ia', '?')} tours IA  {b.get('note', '')}")
    (SORTIE / f"banc-{HORO}.txt").write_text("\n".join(lignes) + "\n", "utf-8")
    print("\n".join(lignes[-3:]), flush=True)


def applis():
    """Applis d'Apple courantes + toutes les applis tierces installées (les inconnues comptent le plus)."""
    vues, liste = set(), []
    for dossier in (Path("/Applications"), Path("/System/Applications"), Path.home() / "Applications"):
        for app in sorted(dossier.glob("*.app")):
            try:
                info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
            except Exception:
                continue
            bid = info.get("CFBundleIdentifier", "")
            if not bid or bid in vues or any(m in (app.stem + bid).lower() for m in PRIVE):
                continue
            if bid.startswith("com.apple.") and bid not in {"com.apple.Safari", "com.apple.calculator", "com.apple.TextEdit",
                                                             "com.apple.iCal", "com.apple.systempreferences", "com.apple.AppStore",
                                                             "com.apple.Maps", "com.apple.Music", "com.apple.Preview"}:
                continue
            if "claude" in bid.lower() or "terminal" in bid.lower() or "iterm" in bid.lower():
                continue
            vues.add(bid)
            liste.append((app.stem, bid, str(app)))
    return liste[:25]


def en_cours(bid):
    from AppKit import NSRunningApplication
    return len(NSRunningApplication.runningApplicationsWithBundleIdentifier_(bid)) > 0


def phase_a(m):
    print("PHASE A : lecture en texte de tes applis, sans rien cliquer", flush=True)
    for nom, bid, chemin in applis():
        lance = not en_cours(bid)
        r = {"nom": nom, "bid": bid}
        try:
            subprocess.run(["open", "-b", bid], check=True, timeout=20)
            time.sleep(4 if lance else 1.5)
            if m.arret_urgence():
                raise SystemExit("arrêt d'urgence")
            debut = time.monotonic()
            appli, fen, bruts = P.arbre_mac()
            r["lecture_s"] = round(time.monotonic() - debut, 2)
            if simple_nom(appli) != simple_nom(nom) and bid not in appli:
                r["note"] = f"au premier plan : {appli!r}"
            noeuds = preparer(bruts)
            photo = Vue(lambda: (appli, fen, bruts)).photographier()
            texte = photo.texte()
            img = m.reduire(m.capturer())
            import io
            tampon = io.BytesIO()
            img.save(tampon, "JPEG", quality=70)
            roles = {}
            for n in noeuds:
                roles[n["ax"]] = roles.get(n["ax"], 0) + 1
            r.update(elements=len(noeuds), nommes=sum(1 for n in noeuds if n["nom"]), bruts=len(bruts), roles=roles,
                     texte_car=len(texte), image_ko=round(len(tampon.getvalue()) / 1024), pauvre=photo.pauvre())
            if bid in EXTRAITS_OK:
                r["extrait"] = texte[:1500]
        except SystemExit:
            raise
        except Exception as e:
            r["erreur"] = f"{type(e).__name__}: {e}"
        RAPPORT["A"].append(r)
        print(f"  {nom}: {r.get('elements', '-')} éléments, {r.get('lecture_s', '-')} s {r.get('erreur', '')}", flush=True)
        if lance and bid not in ("com.apple.finder",):
            subprocess.run(["osascript", "-e", f'tell application id "{bid}" to quit saving no'], timeout=15, capture_output=True)
        ecrire()


def simple_nom(t):
    return "".join(c for c in (t or "").lower() if c.isalnum())


TACHES = [
    ("Ouvre la Calculatrice et calcule 127 fois 48", "com.apple.calculator", lambda t: "6096" in t.replace(" ", "").replace("\u202f", "")),
    ("Ouvre TextEdit, crée un nouveau document et écris « Bonjour depuis Pilote »", "com.apple.TextEdit", lambda t: "Bonjour depuis Pilote" in t),
    ("Dans Safari, va sur fr.wikipedia.org et cherche Bangkok", "com.apple.Safari", lambda t: "bangkok" in t.lower()),
    ("Ouvre les Réglages Système et va dans la section Bluetooth", "com.apple.systempreferences", lambda t: "bluetooth" in t.lower()),
    ("Ouvre Firefox et va sur example.com", "org.mozilla.firefox", lambda t: "example domain" in t.lower()),
]


async def phase_b(m):
    print("PHASE B : tâches inoffensives avec Claude (toute demande d'accord est refusée)", flush=True)
    if not P.claude_connecte():
        RAPPORT["B"].append({"tache": "—", "note": "Claude Code n'est pas connecté : phase B sautée"})
        return ecrire()
    from aiohttp import web
    d = P.DOSSIER / "banc"
    port = 8799
    cerveau = P.Cerveau(P.trouver_claude(), d, port, "sonnet", None, 2)
    p = P.Pilote(m, cerveau, "B" * 40, dossier=d)
    p.confirmer = False
    run = web.AppRunner(P.application(p))
    await run.setup()
    await web.TCPSite(run, "127.0.0.1", port).start()
    journal = []
    vieux = p.dire

    async def dire(qui, t):
        journal.append((time.monotonic(), qui, t))
        print(f"    [{qui}] {t[:110]}", flush=True)
        await vieux(qui, t)
    p.dire = dire
    cerveau.sur_texte = dire

    async def refuser():
        while True:
            if p.accord:
                journal.append((time.monotonic(), "accord", p.accord[1]))
                p.repondre(p.accord[0], False)
            await asyncio.sleep(.1)
    asyncio.ensure_future(refuser())

    async def faire(tache, limite=240):
        n0, debut = len(journal), time.monotonic()
        await p.instruction(tache)
        while time.monotonic() - debut < limite:
            await asyncio.sleep(.2)
            if any(q == "fin" for _, q, _ in journal[n0:]) or any(q == "systeme" and t.startswith(("Arrêt", "Erreur")) for _, q, t in journal[n0:]):
                if not p.actif():
                    break
        else:
            p.m.stop.set()
            await asyncio.sleep(2)
            p.m.stop.clear()
        return journal[n0:], round(time.monotonic() - debut, 1)

    for tache, bid, verif in TACHES:
        r = {"tache": tache}
        deja = en_cours(bid)
        if not Path(subprocess.run(["mdfind", f"kMDItemCFBundleIdentifier == '{bid}'"], capture_output=True, text=True).stdout.split("\n")[0] or "/rien").exists():
            r["note"] = "appli absente"
            RAPPORT["B"].append(r)
            continue
        try:
            ev, duree = await faire(tache)
            await asyncio.sleep(1.5)
            appli, fen, bruts = P.arbre_mac()
            vu = fen + " " + " ".join(str(b.get("nom") or "") + " " + str(b.get("valeur") or "") for b in bruts)
            r.update(duree_s=duree, reussi=bool(verif(vu)), actions=sum(1 for _, q, _ in ev if q == "action"),
                     accords_refuses=[t for _, q, t in ev if q == "accord"],
                     fin=[t for _, q, t in ev if q in ("fin", "claude", "systeme")][-3:])
            # rejeu sans IA : on retient la procédure et on refait la même demande
            if r["reussi"] and p.recettes.attente:
                p.recettes.retenir()
                if not deja:
                    subprocess.run(["osascript", "-e", f'tell application id "{bid}" to quit saving no'], timeout=15, capture_output=True)
                    await asyncio.sleep(2)
                ev2, duree2 = await faire(tache)
                await asyncio.sleep(1.5)
                appli, fen, bruts = P.arbre_mac()
                vu = fen + " " + " ".join(str(b.get("nom") or "") + " " + str(b.get("valeur") or "") for b in bruts)
                r["rejeu"] = {"duree_s": duree2, "reussi": bool(verif(vu)), "sans_ia": any("sans IA" in t for _, q, t in ev2 if q == "fin")}
        except Exception as e:
            r["erreur"] = f"{type(e).__name__}: {e}"
            r["trace"] = traceback.format_exc()[-1500:]
        RAPPORT["B"].append(r)
        ecrire()
        if not deja:            # on ne ferme jamais une appli que tu avais ouverte
            subprocess.run(["osascript", "-e", f'tell application id "{bid}" to quit saving no'], timeout=15, capture_output=True)
        await asyncio.sleep(2)
    await cerveau.tuer()


def main():
    print("Banc d'essai Pilote. Arrêt d'urgence : souris dans le coin supérieur gauche, ou ctrl+C.\n", flush=True)
    RAPPORT["mac"] = {"macos": platform.mac_ver()[0], "arch": platform.machine(), "python": platform.python_version()}
    m = P.Machine()
    phases = sys.argv[1:] or ["A", "B"]
    try:
        if "A" in phases:
            phase_a(m)
        if "B" in phases:
            asyncio.run(phase_b(m))
    except BaseException as e:
        RAPPORT["arret"] = f"{type(e).__name__}: {e}"
        RAPPORT["trace"] = traceback.format_exc()[-2000:]
    ecrire()
    print(f"\nTerminé. Résultats : {SORTIE}", flush=True)


if __name__ == "__main__":
    main()
