"""L'écran en texte, et les procédures apprises.

Vue : lit la fenêtre active par l'API Accessibilité de macOS (celle des lecteurs d'écran)
et la présente à l'IA en lignes courtes, une par élément, avec une référence stable [n].
C'est plus rapide, plus précis et bien moins coûteux qu'une capture d'écran. Après une
action, seule la différence est renvoyée.

Recettes : quand une tâche réussit par ces actions-là, ses étapes sont gardées sur le Mac.
La même demande est ensuite refaite sans IA, en vérifiant chaque élément avant d'agir.
"""
import json, re, time
from pathlib import Path

from cerveau import simple

ROLES = {"AXButton": "bouton", "AXLink": "lien", "AXTextField": "champ", "AXTextArea": "zone de texte",
         "AXSearchField": "recherche", "AXSecureTextField": "mot de passe", "AXComboBox": "liste",
         "AXPopUpButton": "menu déroulant", "AXCheckBox": "case", "AXRadioButton": "choix", "AXMenuItem": "menu",
         "AXMenuButton": "menu", "AXMenuBarItem": "menu", "AXTab": "onglet", "AXDisclosureTriangle": "flèche",
         "AXSlider": "curseur", "AXIncrementor": "compteur", "AXCell": "cellule", "AXRow": "ligne",
         "AXStaticText": "texte", "AXHeading": "titre", "AXImage": "image"}
LECTURE = {"AXStaticText", "AXHeading", "AXImage"}           # lus, mais on n'agit pas dessus
CHAMPS = {"AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXSecureTextField"}
COCHES = {"AXCheckBox", "AXRadioButton"}
# numéros de carte, de compte, IBAN : masqués avant tout envoi, même s'ils sont affichés
NUMERO = re.compile(r"\b(?:[A-Z]{2}\d{2}(?:[ ]?[A-Z0-9]{4}){3,7}|\d(?:[ -]?\d){11,22})\b")
# un champ ainsi nommé est traité comme un mot de passe : sa valeur n'est jamais lue, et l'IA n'y écrit pas
CHAMP_SECRET = re.compile(r"(?i)mot de passe|password|passcode|\bcode\b|\bpin\b|\botp\b|cvv|cvc|cryptogramme|\bcarte\b|card|iban|"
                          r"\bbic\b|expiration|secur|s[ée]curit[ée]")
ACTIONS = {"clic", "double_clic", "ecrire", "remplacer", "menu", "touche", "attendre", "defiler"}
SANS_REF = {"touche", "attendre", "defiler"}
MAX_CAR = 7000
NAVIGATEUR = re.compile(r"(?i)safari|chrome|brave|firefox|edge|arc|opera|vivaldi|chromium")


def masquer(t):
    return NUMERO.sub("•••", t) if t else t


class Photo:
    """Ce que montre la fenêtre active à un instant donné."""

    def __init__(self, appli, fenetre, noeuds):
        self.appli, self.fenetre, self.noeuds = masquer(appli or ""), masquer(fenetre or ""), noeuds
        self.cle = (simple(appli), simple(fenetre))

    @property
    def actifs(self):
        return [n for n in self.noeuds if n.get("ref")]

    def ligne(self, n):
        if not n.get("ref"):
            return f"· {n['nom'][:200]}"
        t = f"[{n['ref']}] {ROLES.get(n['ax'], 'élément')} « {n['nom'][:100]} »"
        if n["ax"] in COCHES:
            t += " (coché)" if str(n.get("valeur")) in ("1", "True") else " (non coché)"
        elif n.get("secret"):
            t += " (rempli par l'utilisateur seulement)"
        elif n["ax"] in CHAMPS | {"AXSlider", "AXPopUpButton", "AXIncrementor"} and n.get("valeur") not in (None, ""):
            t += f" = « {str(n['valeur'])[:120]} »"
        if n.get("focus"):
            t += " ← curseur ici"
        if n.get("inactif"):
            t += " (grisé)"
        return t

    def lignes(self):
        sortie, avant = [], None
        for n in self.noeuds:
            l = self.ligne(n)
            if l != avant:          # un même texte répété ne sert à rien
                sortie.append((n, l))
            avant = l
        return sortie

    def texte(self, filtre=None, maxi=MAX_CAR):
        tete = f"Appli : {self.appli or '?'}" + (f" — fenêtre « {self.fenetre} »" if self.fenetre else "")
        lignes = [l for _, l in self.lignes()]
        if filtre:
            f = simple(filtre)
            lignes = [l for l in lignes if f in simple(l)] or ["(rien ne correspond à ce filtre)"]
        corps, taille = [], len(tete)
        for i, l in enumerate(lignes):
            if taille + len(l) + 1 > maxi:
                corps.append(f"(… {len(lignes) - i} lignes de plus : relis avec un filtre)")
                break
            corps.append(l)
            taille += len(l) + 1
        if not lignes:
            corps.append("(cette fenêtre n'expose rien en texte : utilise `voir`)")
        return "\n".join([tete, *corps])

    def pauvre(self):
        """Fenêtre « dessinée » (jeu, vidéo, toile), ou navigateur qui ne montre que sa barre d'outils :
        le texte ne suffit pas, il faut l'image."""
        if len([n for n in self.actifs if n["nom"]]) < 4:
            return True
        if NAVIGATEUR.search(self.appli or ""):
            contenu = [n for n in self.noeuds if n["ax"] in ("AXStaticText", "AXHeading", "AXLink")]
            return len(contenu) < 5
        return False


def preparer(bruts):
    """Nœuds bruts -> nœuds utiles. Un texte sans nom pose son nom sur l'élément qui le contient."""
    garde = []
    for i, b in enumerate(bruts):
        b = dict(b)
        b["nom"] = masquer(" ".join(str(b.get("nom") or "").split()))
        if b["ax"] in CHAMPS and CHAMP_SECRET.search(b["nom"]):
            b["secret"] = True
        b["valeur"] = None if b.get("secret") else masquer(b.get("valeur") if isinstance(b.get("valeur"), str) else b.get("valeur"))
        if b["ax"] in ("AXStaticText", "AXHeading") and not b["nom"] and isinstance(b["valeur"], str):
            b["nom"], b["valeur"] = " ".join(b["valeur"].split()), None
        p = b.get("parent")
        if b["ax"] == "AXStaticText" and p is not None and 0 <= p < len(bruts) and not bruts[p].get("nom") \
                and bruts[p]["ax"] in ROLES and bruts[p]["ax"] not in LECTURE:
            bruts[p]["nom"] = b["nom"]
            for g in garde:
                if g["i"] == p and not g["nom"]:
                    g["nom"] = b["nom"]
            continue
        if b["ax"] not in ROLES or (b["ax"] in LECTURE and not b["nom"]):
            continue
        b["i"] = i
        b["cx"], b["cy"] = b.get("x", 0) + b.get("l", 0) / 2, b.get("y", 0) + b.get("h", 0) / 2
        garde.append(b)
    vus = {}
    for b in garde:         # signature : rôle + nom + rang parmi les homonymes, stable d'une lecture à l'autre
        k = (b["ax"], simple(b["nom"]))
        b["occ"] = vus.get(k, 0)
        vus[k] = b["occ"] + 1
        b["sig"] = (*k, b["occ"])
    return garde


class Vue:
    """Références stables pendant une tâche : [12] désigne le même bouton tant qu'il existe."""

    def __init__(self, lire):
        self.lire = lire            # () -> (appli, fenêtre, nœuds bruts)
        self.oublier()

    def oublier(self):
        self.refs, self.sigs, self.suivant, self.derniere, self.vus = {}, {}, 1, None, {}

    def photographier(self):
        appli, fenetre, bruts = self.lire()
        noeuds = preparer(bruts)
        for n in noeuds:
            if n["ax"] in LECTURE:
                continue
            sig = (simple(appli), *n["sig"])
            if sig not in self.refs:
                self.refs[sig], self.sigs[self.suivant] = self.suivant, sig
                self.suivant += 1
            n["ref"] = self.refs[sig]
        return Photo(appli, fenetre, noeuds)

    def montrer(self, photo):
        """Ce que l'IA a vu : la référence vaut pour cet élément, à cet endroit."""
        self.derniere = photo
        for n in photo.actifs:
            self.vus[n["ref"]] = (n["cx"], n["cy"])
        return photo

    def regarder(self):
        return self.montrer(self.photographier())

    def retrouver(self, ref):
        """Le nœud vivant désigné par [ref], relu à l'instant. Jamais un autre à sa place."""
        try:
            ref = int(str(ref).strip("[] "))
        except ValueError:
            raise ValueError("donne la référence entre crochets lue avec `regarder`, par exemple 12") from None
        if ref not in self.sigs:
            raise ValueError(f"référence [{ref}] inconnue : relis l'écran avec `regarder`")
        photo = self.photographier()
        n = next((n for n in photo.noeuds if n.get("ref") == ref), None)
        if n is None:
            raise ValueError(f"l'élément [{ref}] n'est plus à l'écran : relis avec `regarder`")
        vu = self.vus.get(ref)
        if vu and (abs(vu[0] - n["cx"]) > 40 or abs(vu[1] - n["cy"]) > 40):
            raise ValueError(f"l'élément [{ref}] a bougé depuis ta lecture : relis avec `regarder` avant d'agir")
        return n, photo

    def stabiliser(self, verifier=lambda: None, maxi=3.0):
        """Attend que la fenêtre cesse de changer (une page qui charge), puis renvoie ce qu'elle montre."""
        fin, avant = time.monotonic() + maxi, None
        time.sleep(.15)
        while True:
            verifier()
            p = self.photographier()
            emp = (p.cle, tuple(l for _, l in p.lignes()))
            if emp == avant or time.monotonic() > fin:
                return p
            avant = emp
            time.sleep(.25)

    def difference(self, avant, apres):
        """Ce qui a changé, en peu de mots. Une nouvelle fenêtre est montrée en entier."""
        self.montrer(apres)
        if avant is None or avant.cle != apres.cle:
            return "Nouvelle vue.\n" + apres.texte()
        a = {n["sig"]: l for n, l in avant.lignes()}
        b = {n["sig"]: l for n, l in apres.lignes()}
        apparus = [l for k, l in b.items() if k not in a]
        disparus = [l for k, l in a.items() if k not in b]
        changes = [l for k, l in b.items() if k in a and a[k] != l]
        if not (apparus or disparus or changes):
            return "Rien n'a changé dans la fenêtre : l'action n'a peut-être pas eu d'effet. Vérifie avant de continuer."
        if len(apparus) + len(disparus) > 60:
            return "Beaucoup de changements :\n" + apres.texte()
        parts = [f"Appli : {apres.appli} — fenêtre « {apres.fenetre} »"]
        for titre, liste, n in (("Modifié", changes, 30), ("Apparu", apparus, 40), ("Disparu", disparus, 15)):
            if liste:
                parts.append(f"{titre} :\n" + "\n".join(liste[:n]) + (f"\n(… et {len(liste) - n} autres)" if len(liste) > n else ""))
        return "\n".join(parts)


def libelle(e, n=None):
    """Description d'une étape pour l'utilisateur."""
    e = {**e, "texte": str(e.get("texte") or "")}
    nom = f" « {n['nom'][:60]} »" if n else (f" [{e.get('ref')}]" if e.get("ref") is not None else "")
    return {"clic": f"cliquer sur{nom}", "double_clic": f"double-cliquer sur{nom}", "menu": f"ouvrir le menu de{nom}",
            "ecrire": f"écrire « {e.get('texte', '')[:80]} » dans{nom}", "remplacer": f"remplacer{nom} par « {e.get('texte', '')[:80]} »",
            "touche": f"touche {e.get('texte', '')}", "attendre": f"attendre {e.get('texte') or 1} s",
            "ouvrir": f"ouvrir « {e.get('cible', '')} »",
            "defiler": f"défiler {e.get('texte') or 'vers le bas'}"}.get(e.get("action"), str(e.get("action")))


def verifier_etapes(etapes):
    if not isinstance(etapes, list) or not 1 <= len(etapes) <= 15:
        raise ValueError("donne de 1 à 15 étapes")
    for i, e in enumerate(etapes, 1):
        if not isinstance(e, dict) or e.get("action") not in ACTIONS:
            raise ValueError(f"étape {i} : action inconnue (au choix : {', '.join(sorted(ACTIONS))})")
        if e["action"] not in SANS_REF and e.get("ref") is None:
            raise ValueError(f"étape {i} : il faut la référence [n] de l'élément")
        if e["action"] in ("ecrire", "remplacer", "touche") and not str(e.get("texte") or ""):
            raise ValueError(f"étape {i} : il faut un texte")


# ------------------------------------------------------------------ procédures apprises
QUESTION = re.compile(r"^(?:quel|quelle|quels|quelles|combien|est-ce|qu'est|qu est|ou est|ou sont|quand|comment|pourquoi|"
                      r"qui |lis|dis-moi|dis moi|resume|explique|montre|regarde|verifie|cherche)\b|\?\s*$")
DEMANDE_INFO = re.compile(r"\b(?:dis[- ]moi|combien|quel(?:le)?s?|est-ce que|lis[- ]moi|resume[- ]moi|explique[- ]moi|"
                          r"donne[- ]moi|qu'est-ce|que dit|qu'y a-t-il|verifie si)\b")
SECRET = re.compile(r"(?i)mot de passe|password|\bmdp\b|code|\bcvv\b|\biban\b|carte|token|cl[ée]")
FENTES = re.compile(r"«\s*([^»]{1,300}?)\s*»|\"([^\"]{1,300})\"|“([^”]{1,300})”|(\b\d+(?:[.,]\d+)?\b)")


def modele(consigne):
    """« écris « bonjour » à 9 h » -> (« écris ⟦0⟧ à ⟦1⟧ h », [« bonjour », « 9 »])."""
    valeurs = []

    def fente(m):
        valeurs.append(next(g for g in m.groups() if g is not None))
        return "⟦%d⟧" % (len(valeurs) - 1)
    return simple(FENTES.sub(fente, consigne.strip())), valeurs


FENTE = re.compile(r"⟦(\d+)⟧")


def trouer(t, valeurs):
    """Remplace dans t chaque valeur de la demande par sa fente, sur des mots entiers seulement."""
    for i, v in sorted(enumerate(valeurs), key=lambda x: -len(x[1])):
        if v:
            t = re.sub(rf"(?<!\w){re.escape(v)}(?!\w)", "⟦%d⟧" % i, t)
    return t


def remplir(t, valeurs):
    return FENTE.sub(lambda m: valeurs[int(m[1])], t)


class Recettes:
    """Procédures qui ont marché, refaites sans IA une fois validées par l'utilisateur. Gardées sur le Mac."""

    def __init__(self, fichier):
        self.f = Path(fichier)
        try:
            self.d = json.loads(self.f.read_text("utf-8"))
        except (OSError, ValueError):
            self.d = {}
        self.derniere, self.attente = None, None

    def ecrire(self):
        self.f.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        tmp = self.f.with_suffix(".tmp")
        tmp.write_text(json.dumps(self.d, ensure_ascii=False, indent=1), "utf-8")
        tmp.chmod(0o600)
        tmp.replace(self.f)

    def proposer(self, consigne, etapes):
        """Prépare la procédure si elle est rejouable sans risque. Elle n'est gardée qu'après « retiens »."""
        cle, valeurs = modele(consigne)
        self.attente = None
        if not etapes or QUESTION.search(cle) or DEMANDE_INFO.search(cle) or len(cle) < 4 or len(etapes) > 40:
            return None
        sortie = []
        for e in etapes:
            e = dict(e)
            if e["action"] not in ("ouvrir", "touche", "attendre", "defiler"):
                # un élément sans nom, masqué, ou parmi des homonymes ne se retrouve pas de façon sûre
                if not e.get("nom") or "•••" in e["nom"] or e.get("occ", 0) > 0:
                    return None
                e["nom"] = trouer(e["nom"], valeurs)
            if e["action"] == "ouvrir":
                e["cible"] = trouer(e["cible"], valeurs)
            t = e.get("texte")
            if isinstance(t, str) and e["action"] in ("ecrire", "remplacer"):
                if SECRET.search(t):
                    return None
                e["texte"] = trouer(t, valeurs)
            sortie.append(e)
        self.attente = (cle, {"etapes": sortie, "appris": time.strftime("%Y-%m-%d"), "rejoue": 0})
        return cle

    def retenir(self):
        if not self.attente:
            return None
        cle, r = self.attente
        self.d[cle], self.derniere, self.attente = r, cle, None
        self.ecrire()
        return cle

    def trouver(self, consigne):
        cle, valeurs = modele(consigne)
        r = self.d.get(cle)
        if not r:
            return None
        etapes = []
        for e in r["etapes"]:
            e = dict(e)
            for k in ("texte", "nom", "cible"):
                if isinstance(e.get(k), str):
                    if any(int(m) >= len(valeurs) for m in FENTE.findall(e[k])):
                        return None
                    e[k] = remplir(e[k], valeurs)
            etapes.append(e)
        return cle, etapes

    def reussi(self, cle):
        if cle in self.d:
            self.d[cle]["rejoue"] += 1
            self.ecrire()

    def gerer(self, phrase):
        s = simple(phrase)
        if s in ("retiens", "retiens cette procedure", "retiens la procedure", "garde la", "garde-la", "apprends la", "apprends-la"):
            cle = self.retenir()
            return f"Procédure « {cle} » retenue : la prochaine fois, je la refais sans IA." if cle else "Rien à retenir pour l'instant."
        if s in ("oublie cette procedure", "oublie la derniere procedure", "n'apprends pas ca", "oublie ca"):
            if self.derniere and self.d.pop(self.derniere, None) is not None:
                self.ecrire()
                vieux, self.derniere = self.derniere, None
                return f"Procédure « {vieux} » oubliée."
            return "Aucune procédure récente à oublier."
        m = re.match(r"^oublie la procedure (.+)$", s)
        if m:
            cle = modele(m[1])[0]
            if self.d.pop(cle, None) is None:
                return f"Aucune procédure « {cle} »."
            self.ecrire()
            return f"Procédure « {cle} » oubliée."
        if s in ("mes procedures", "liste les procedures", "procedures apprises"):
            return "Procédures apprises : " + ("; ".join(self.d) or "aucune")
        if s in ("oublie toutes les procedures", "efface les procedures"):
            self.d.clear()
            self.ecrire()
            return "Toutes les procédures apprises sont oubliées."
        return None
