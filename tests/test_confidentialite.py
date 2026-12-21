"""Tests bloquants du cahier des charges privacy-first (docs/CAHIER_DES_CHARGES_PRIVACY_FIRST.md).

Les tests réseau utilisent des faux instrumentés et prouvent qu'AUCUNE émission n'a eu lieu :
tester seulement la valeur d'un réglage ne suffit pas."""
import asyncio, json, logging, os, sys, tempfile, unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "app"))
from confidentialite import (ALLOW, CONFIRM, D1, D2, D3, DENY, DataTransferRequest, Droits, Politique,
                             caviarder, diagnostic_actif, installer_journal)
import cerveau as C


def demande(classes, fournisseur="anthropic", tache=None):
    return DataTransferRequest(fournisseur, frozenset(classes), "test", tache)


class PolitiqueTests(unittest.TestCase):
    def test_default_is_local_strict(self):
        with tempfile.TemporaryDirectory() as d:
            p = Politique.charger(Path(d))
            self.assertEqual(p.mode, "local_strict")
            self.assertEqual(json.loads((Path(d) / "confidentialite.json").read_text())["mode"], "local_strict")
            self.assertEqual(oct((Path(d) / "confidentialite.json").stat().st_mode & 0o777), "0o600")

    def test_strict_denies_every_remote_class(self):
        p = Politique()
        for classes in ((D1,), (D1, D2), (D3,)):
            self.assertEqual(p.decider(demande(classes)).verdict, DENY)
        self.assertEqual(p.decider(demande((D3,), "ollama")).verdict, ALLOW)     # local : toujours permis

    def test_existing_claude_setup_allows_text_but_not_screenshots(self):
        with tempfile.TemporaryDirectory() as d:
            p = Politique.charger(Path(d), claude_deja_choisi=True)
            self.assertEqual(p.decider(demande((D1, D2))).verdict, ALLOW)
            self.assertEqual(p.decider(demande((D1, D2, D3))).verdict, CONFIRM)     # D3 : accord distinct
            self.assertEqual(p.decider(demande((D1, D2), "openai")).verdict, DENY)  # non activé
            # relu tel quel au démarrage suivant (la migration ne se refait pas)
            self.assertEqual(Politique.charger(Path(d), claude_deja_choisi=False).mode, "cloud_autorise")

    def test_ponctuel_requires_consent_and_consent_dies_with_task(self):
        p = Politique(mode="cloud_ponctuel")
        self.assertEqual(p.decider(demande((D1, D2), tache="t1")).verdict, CONFIRM)
        p.accorder_ponctuel("anthropic", "t1", (D1, D2))
        self.assertEqual(p.decider(demande((D1, D2), tache="t1")).verdict, ALLOW)
        self.assertEqual(p.decider(demande((D1, D2), tache="t2")).verdict, CONFIRM)
        self.assertEqual(p.decider(demande((D1, D2, D3), tache="t1")).verdict, CONFIRM)
        p.oublier_tache("t1")
        self.assertEqual(p.decider(demande((D1, D2), tache="t1")).verdict, CONFIRM)

    def test_permanent_capture_consent(self):
        p = Politique(mode="cloud_autorise", fournisseurs={"anthropic": {"classes": [D1, D2], "captures": False}})
        p.autoriser_captures("anthropic", True)
        self.assertEqual(p.decider(demande((D1, D2, D3))).verdict, ALLOW)
        p.autoriser_captures("anthropic", False)
        self.assertEqual(p.decider(demande((D1, D2, D3))).verdict, CONFIRM)

    def test_secrets_never_leave(self):
        p = Politique(mode="cloud_autorise", fournisseurs={"anthropic": {"classes": [D1, D2, D3], "captures": True}})
        self.assertEqual(p.decider(demande((D2, "secret"))).verdict, DENY)

    def test_delegation_cannot_widen_rights(self):
        p = Politique(mode="cloud_autorise", fournisseurs={"anthropic": {"classes": [D1, D2], "captures": True},
                                                           "openai": {"classes": [D1, D2], "captures": False}})
        parent = Droits(frozenset({"anthropic"}), frozenset({D1, D2}))
        enfant = parent.deleguer(fournisseurs={"anthropic", "openai"}, classes={D1, D2, D3})
        self.assertEqual(enfant, parent)                       # l'intersection n'ajoute rien
        self.assertEqual(p.decider(demande((D1,), "openai"), enfant).verdict, DENY)
        self.assertEqual(p.decider(demande((D1, D2, D3)), enfant).verdict, DENY)
        self.assertEqual(p.decider(demande((D1, D2)), enfant).verdict, ALLOW)


class CerveauBarriereTests(unittest.TestCase):
    """Claude Code est un CLI local dont l'inférence a lieu chez Anthropic : en Local strict il n'est
    même pas lancé, et aucun message ne lui est écrit sans décision « allow »."""

    def cerveau(self, politique, tache=None):
        d = tempfile.mkdtemp()
        c = C.Cerveau("/bin/false", d, 8765)
        c.garde = lambda classes: politique.decider(demande(classes, tache=tache))
        return c

    def test_strict_launches_nothing(self):
        c = self.cerveau(Politique())
        with mock.patch("asyncio.create_subprocess_exec") as lancer:
            with self.assertRaisesRegex(C.Erreur, "Local strict"):
                asyncio.run(c.tour("ouvre mes mails"))
            lancer.assert_not_called()

    def test_ponctuel_without_consent_sends_nothing(self):
        c = self.cerveau(Politique(mode="cloud_ponctuel"), tache="t1")
        with mock.patch("asyncio.create_subprocess_exec") as lancer:
            with self.assertRaisesRegex(C.Erreur, "Rien n'a été envoyé"):
                asyncio.run(c.tour("ouvre mes mails"))
            lancer.assert_not_called()

    def test_screenshot_message_blocked_without_capture_consent(self):
        p = Politique(mode="cloud_autorise", fournisseurs={"anthropic": {"classes": [D1, D2], "captures": False}})
        c = self.cerveau(p)
        c.proc = mock.Mock(returncode=None)          # même avec un processus déjà chaud, rien n'est écrit
        image = [{"type": "text", "text": "x"}, {"type": "image", "source": {"type": "base64", "data": "AAAA"}}]
        with self.assertRaisesRegex(C.Erreur, "D3"):
            asyncio.run(c.tour(image))
        c.proc.stdin.write.assert_not_called()

    def test_environment_secrets_absent_from_command_and_child_env(self):
        faux = "sk-ant-FAUXSECRET1234567890"
        c = C.Cerveau("/bin/false", tempfile.mkdtemp(), 8765)
        with mock.patch.dict(os.environ, {"ANTHROPIC_API_KEY": faux, "OPENAI_API_KEY": faux, "GH_TOKEN": faux}):
            commande, _ = c.commande()
            self.assertNotIn(faux, " ".join(commande))
            vu = {}

            async def faux_lancement(*a, env=None, **k):
                vu.update(env)
                raise OSError("pas de lancement réel")
            with mock.patch("asyncio.create_subprocess_exec", faux_lancement):
                with self.assertRaises(OSError):
                    asyncio.run(c.demarrer())
        self.assertNotIn("ANTHROPIC_API_KEY", vu)


class JournalTests(unittest.TestCase):
    def test_redaction(self):
        t = caviarder("clé sk-ant-api03-ABCDEFGHIJKLMNOP token=abc123 carte 4970 1012 3456 7890 "
                      "mail jean.dupont@example.com fichier /Users/knaps/Documents/banque.pdf ghp_ABCDEFGHIJKLMNOPQRSTUV")
        for fuite in ("sk-ant", "abc123", "4970 1012", "jean.dupont", "knaps", "ghp_"):
            self.assertNotIn(fuite, t)
        self.assertIn("~/Documents", t)

    def test_log_file_and_tracebacks_are_redacted(self):
        with tempfile.TemporaryDirectory() as d:
            f = Path(d) / "journal.log"
            ancien = logging.getLogger().handlers[:]
            try:
                installer_journal(f)
                log = logging.getLogger("pilote")
                log.info("clé %s", "sk-ant-FAUX123456789012345")
                try:
                    raise ValueError("password=Hunter2 dans /Users/knaps/secret.txt")
                except ValueError:
                    log.exception("échec")
                for h in logging.getLogger().handlers:
                    h.flush()
                contenu = f.read_text()
            finally:
                for h in logging.getLogger().handlers:
                    h.close()
                logging.getLogger().handlers[:] = ancien
            for fuite in ("sk-ant", "Hunter2", "knaps"):
                self.assertNotIn(fuite, contenu)
            self.assertIn("ValueError", contenu)

    def test_diagnostic_expires(self):
        with tempfile.TemporaryDirectory() as d:
            self.assertFalse(diagnostic_actif(Path(d)))
            f = Path(d) / "diagnostic"
            f.touch()
            self.assertTrue(diagnostic_actif(Path(d)))
            os.utime(f, (0, 0))
            self.assertFalse(diagnostic_actif(Path(d)))


if __name__ == "__main__":
    unittest.main()
