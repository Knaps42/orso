"""Politique de confidentialité d'Orso : la barrière unique avant toute sortie de données.

Spécification : docs/CAHIER_DES_CHARGES_PRIVACY_FIRST.md. La confidentialité est un filtre
bloquant appliqué AVANT le routage et AVANT toute émission réseau, pas une préférence pondérée.

Classes de données
  D0 public (documentation, modèles publics téléchargés)
  D1 opérationnel (état d'une tâche, nom d'outil, durées)
  D2 personnel (demandes, transcriptions, texte de fenêtre, chemins, souvenirs)
  D3 sensible (audio brut, empreinte vocale, captures d'écran, presse-papiers, fichiers privés, secrets)

Modes
  local_strict    défaut : rien ne part vers un fournisseur distant, pas de repli silencieux
  cloud_ponctuel  chaque tâche demande l'accord, en nommant le fournisseur et ce qui part
  cloud_autorise  fournisseurs activés explicitement, avec les classes permises ; D3 garde
                  un consentement distinct (permanent ou pour une seule tâche)

Les secrets ne sont JAMAIS une classe transmissible, quel que soit le mode.
"""
from __future__ import annotations

import json, logging, os, re, time
from dataclasses import dataclass, field
from pathlib import Path

D0, D1, D2, D3 = "D0", "D1", "D2", "D3"
CLASSES = (D0, D1, D2, D3)
MODES = ("local_strict", "cloud_ponctuel", "cloud_autorise")
NOMS_MODES = {"local_strict": "Local strict", "cloud_ponctuel": "Cloud au cas par cas", "cloud_autorise": "Cloud autorisé"}
ALLOW, DENY, CONFIRM = "allow", "deny", "require_confirmation"

# Destinataires réels connus. Un CLI qui tourne sur le Mac n'est pas une inférence locale :
# Claude Code envoie ses prompts et les résultats d'outils à Anthropic.
FOURNISSEURS = {
    "anthropic": {"nom": "Claude (Anthropic)", "distant": True, "via": "Claude Code (CLI local, inférence chez Anthropic)"},
    "openai": {"nom": "OpenAI", "distant": True, "via": "API"},
    "grok": {"nom": "xAI Grok", "distant": True, "via": "API"},
    "ollama": {"nom": "Ollama", "distant": False, "via": "modèle local"},
}


@dataclass
class DataTransferRequest:
    fournisseur: str
    classes: frozenset
    finalite: str
    tache: str | None = None
    distant: bool | None = None         # None : déduit de FOURNISSEURS (inconnu = distant)

    def est_distant(self):
        if self.distant is not None:
            return self.distant
        return FOURNISSEURS.get(self.fournisseur, {}).get("distant", True)


@dataclass
class Decision:
    verdict: str
    raison: str

    @property
    def ok(self):
        return self.verdict == ALLOW


@dataclass
class Droits:
    """Ce qu'une tâche (ou un agent délégué) a le droit d'envoyer. Une délégation ne peut qu'en retirer."""
    fournisseurs: frozenset = frozenset()
    classes: frozenset = frozenset()

    def deleguer(self, fournisseurs=None, classes=None) -> "Droits":
        f = self.fournisseurs if fournisseurs is None else self.fournisseurs & frozenset(fournisseurs)
        c = self.classes if classes is None else self.classes & frozenset(classes)
        return Droits(f, c)

    def couvre(self, demande: DataTransferRequest):
        return demande.fournisseur in self.fournisseurs and demande.classes <= self.classes


@dataclass
class Politique:
    fichier: Path | None = None
    mode: str = "local_strict"
    fournisseurs: dict = field(default_factory=dict)      # nom -> {"classes": [...], "captures": bool}
    origine: str = "défaut"
    ponctuels: dict = field(default_factory=dict)          # (fournisseur, tache) -> frozenset(classes)

    # ------------------------------------------------------------------ stockage
    @classmethod
    def charger(cls, dossier: Path, claude_deja_choisi: bool = False) -> "Politique":
        """Lit ~/.pilote-mac/confidentialite.json. Sans fichier : Local strict, sauf si l'utilisateur
        a déjà validé l'étape « Claude » de l'installation (consentement explicite à Anthropic,
        limité au texte : D1 et D2 ; les captures restent soumises à un accord distinct)."""
        f = Path(dossier) / "confidentialite.json"
        p = cls(fichier=f)
        try:
            d = json.loads(f.read_text())
            if d.get("mode") in MODES:
                p.mode = d["mode"]
            p.fournisseurs = {k: {"classes": [c for c in v.get("classes", []) if c in (D1, D2, D3)],
                                  "captures": bool(v.get("captures"))}
                              for k, v in (d.get("fournisseurs") or {}).items() if k in FOURNISSEURS}
            p.origine = str(d.get("origine", "fichier"))[:200]
            return p
        except (OSError, ValueError, AttributeError):
            pass
        if claude_deja_choisi:
            p.mode = "cloud_autorise"
            p.fournisseurs = {"anthropic": {"classes": [D1, D2], "captures": False}}
            p.origine = "étape « Claude » de l'installation validée par l'utilisateur"
        p.enregistrer()
        return p

    def enregistrer(self):
        if not self.fichier:
            return
        try:
            self.fichier.parent.mkdir(mode=0o700, exist_ok=True)
            tmp = self.fichier.with_suffix(".tmp")
            tmp.write_text(json.dumps({"mode": self.mode, "fournisseurs": self.fournisseurs,
                                       "origine": self.origine, "modifie": int(time.time())},
                                      ensure_ascii=False, indent=1))
            os.chmod(tmp, 0o600)
            tmp.replace(self.fichier)
        except OSError:
            logging.getLogger("pilote").warning("politique de confidentialité non enregistrée")

    # ------------------------------------------------------------------ réglages (par l'utilisateur uniquement)
    def choisir_mode(self, mode, origine="utilisateur"):
        if mode not in MODES:
            raise ValueError(mode)
        self.mode, self.origine = mode, origine
        self.ponctuels.clear()
        if mode == "cloud_autorise" and not self.fournisseurs:
            self.fournisseurs = {"anthropic": {"classes": [D1, D2], "captures": False}}
        self.enregistrer()

    def autoriser_captures(self, fournisseur="anthropic", oui=True):
        f = self.fournisseurs.setdefault(fournisseur, {"classes": [D1, D2], "captures": False})
        f["captures"] = bool(oui)
        self.origine = "utilisateur"
        self.enregistrer()

    def accorder_ponctuel(self, fournisseur, tache, classes):
        """Accord donné pour UNE tâche (cloud ponctuel, ou capture en cloud autorisé). Jamais persistant."""
        cle = (fournisseur, tache)
        self.ponctuels[cle] = self.ponctuels.get(cle, frozenset()) | frozenset(classes)

    def oublier_tache(self, tache):
        for cle in [k for k in self.ponctuels if k[1] == tache]:
            del self.ponctuels[cle]

    # ------------------------------------------------------------------ décision
    def decider(self, d: DataTransferRequest, droits: Droits | None = None) -> Decision:
        classes = frozenset(d.classes)
        if not d.est_distant():
            return Decision(ALLOW, "traitement local")
        if "secret" in classes:
            return Decision(DENY, "les secrets ne sortent jamais du Mac")
        if droits is not None and not droits.couvre(d):
            return Decision(DENY, "une délégation ne peut pas élargir les droits de la tâche parente")
        if self.mode == "local_strict":
            return Decision(DENY, "mode Local strict : aucun envoi vers un service distant")
        nom = FOURNISSEURS.get(d.fournisseur, {}).get("nom", d.fournisseur)
        accorde = self.ponctuels.get((d.fournisseur, d.tache), frozenset()) if d.tache else frozenset()
        if classes <= accorde:
            return Decision(ALLOW, f"accord donné pour cette tâche ({nom})")
        if self.mode == "cloud_ponctuel":
            return Decision(CONFIRM, f"mode au cas par cas : accord requis pour envoyer à {nom}")
        reglage = self.fournisseurs.get(d.fournisseur)
        if not reglage:
            return Decision(DENY, f"{nom} n'est pas activé dans les réglages de confidentialité")
        permis = set(reglage.get("classes", [])) | ({D3} if reglage.get("captures") else set()) | {D0}
        manque = classes - permis - accorde
        if not manque:
            return Decision(ALLOW, f"{nom} autorisé pour ces données")
        if manque == {D3}:
            return Decision(CONFIRM, f"données sensibles (D3) : accord distinct requis pour {nom}")
        return Decision(DENY, f"{nom} n'est pas autorisé pour {', '.join(sorted(manque))}")

    def resume(self):
        f = ", ".join(f"{FOURNISSEURS[k]['nom']}" + (" + captures" if v.get("captures") else "")
                      for k, v in self.fournisseurs.items()) if self.mode == "cloud_autorise" else ""
        return NOMS_MODES[self.mode] + (f" ({f})" if f else "")

    def etat(self):
        return {"mode": self.mode, "nom": NOMS_MODES[self.mode], "fournisseurs": self.fournisseurs, "origine": self.origine}


# ---------------------------------------------------------------------- caviardage
_MOTIFS = [
    (re.compile(r"\bsk-(?:ant-)?[A-Za-z0-9_\-]{12,}"), "[clé]"),
    (re.compile(r"\b(?:ghp|gho|ghs|ghu|github_pat)_[A-Za-z0-9_]{16,}"), "[jeton]"),
    (re.compile(r"\bxox[abprs]-[A-Za-z0-9\-]{10,}"), "[jeton]"),
    (re.compile(r"\bAKIA[0-9A-Z]{16}\b"), "[clé]"),
    (re.compile(r"(?i)\b(bearer|token|jeton|password|mot de passe|passwd|secret|api[_-]?key|cle)\s*[:=]\s*\S+"), r"\1=[masqué]"),
    (re.compile(r"(?i)\bauthorization:\s*\S+(?:\s+\S+)?"), "authorization: [masqué]"),
    (re.compile(r"eyJ[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{5,}"), "[jeton]"),
    (re.compile(r"\b(?:\d[ \-]?){13,19}\b"), "[numéro]"),
    (re.compile(r"\b[A-Z]{2}\d{2}(?:\s?[A-Z0-9]{4}){3,7}\b"), "[iban]"),
    (re.compile(r"[\w.+\-]+@[\w\-]+\.[\w.\-]+"), "[email]"),
    (re.compile(r"/Users/[^/\s'\"]+"), "~"),
    (re.compile(r"/home/[^/\s'\"]+"), "~"),
    (re.compile(r"\b[A-Fa-f0-9]{40,}\b"), "[empreinte]"),
]


def caviarder(texte) -> str:
    """Retire secrets, numéros de carte ou de compte, e-mails et chemins personnels d'un texte."""
    s = str(texte)
    for motif, remplace in _MOTIFS:
        s = motif.sub(remplace, s)
    return s


class FormatCaviarde(logging.Formatter):
    """Appliqué au texte final de chaque ligne du journal, traces d'exceptions comprises."""

    def format(self, record):
        return caviarder(super().format(record))


def diagnostic_actif(dossier: Path, duree=48 * 3600) -> bool:
    """Contenu (transcriptions, réponses) au journal seulement sur activation explicite et temporaire :
    fichier `diagnostic` ou canal d'essai ouvert par l'utilisateur, tous deux périmés au bout de 48 h."""
    for nom in ("diagnostic", "canal"):
        f = Path(dossier) / nom
        try:
            if time.time() - f.stat().st_mtime < duree:
                return True
        except OSError:
            pass
    return False


def installer_journal(fichier: Path, niveau=logging.INFO):
    h = logging.FileHandler(fichier)
    h.setFormatter(FormatCaviarde("%(asctime)s %(levelname)s %(message)s"))
    racine = logging.getLogger()
    racine.handlers[:] = [h]
    racine.setLevel(niveau)
    try:
        os.chmod(fichier, 0o600)
    except OSError:
        pass
    return h
