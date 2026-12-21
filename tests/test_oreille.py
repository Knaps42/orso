"""Tests des formulations naturelles et de la conversation mains libres."""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "app"))
from oreille import Attention, Oreille  # noqa: E402


class TestNomDAppel(unittest.TestCase):
    def pour_moi(self, texte):
        return Attention("Orso").analyser(texte)[0]

    def test_questions_adressees(self):
        for t in ("Orsault, m'entends-tu?", "Orso, m'entends-tu ?", "Orso tu m'entends ?", "Orso, tu es là ?",
                  "Orsot ouvre la calculette", "Orsaud, ouvre Safari", "Dis Orso, mets de la musique"):
            self.assertTrue(self.pour_moi(t), t)

    def test_on_parle_de_lui(self):
        for t in ("Orso est sympa", "Orso m'a dit non", "Orso il est lent"):
            self.assertFalse(self.pour_moi(t), t)

    def test_sans_nom_hors_conversation(self):
        for t in ("Par seulement tant plus.", "Spicers.", "Alors comme une histoire d'amour"):
            self.assertFalse(self.pour_moi(t), t)

    def test_formulations_naturelles_sans_nom(self):
        for t in (
            "J'aimerais que tu ouvres Safari",
            "Je voudrais que tu lances la calculette",
            "Est-ce que tu pourrais ouvrir Safari",
            "Il faudrait que tu mettes le son un peu plus fort",
            "J'ai besoin que tu recherches mon dernier document",
            "Aide-moi à trouver le fichier",
        ):
            self.assertTrue(self.pour_moi(t), t)

    def test_conversation_prolongee_sans_repetition_du_nom(self):
        a = Attention("Orso")
        self.assertTrue(a.analyser("Ouvre Safari")[0])
        self.assertTrue(a.en_session())
        self.assertTrue(a.analyser("Maintenant va sur le site que je t'ai indiqué puis cherche les horaires et compare les résultats")[0])
        self.assertTrue(a.en_session())

    def test_fin_de_conversation(self):
        a = Attention("Orso")
        self.assertTrue(a.analyser("Orso")[0])
        self.assertFalse(a.analyser("ne m'écoute plus")[0])
        self.assertFalse(a.en_session())
        a.ouvrir_session()
        self.assertFalse(a.analyser("arrête de m'écouter")[0])
        self.assertFalse(a.en_session())


class TestDetecteurReveil(unittest.TestCase):
    class FauxModele:
        def __init__(self):
            self.reinitialisations = 0

        def reset(self):
            self.reinitialisations += 1

    def test_declenchement_independant_de_la_transcription(self):
        import tempfile
        with tempfile.TemporaryDirectory() as d:
            oreille = Oreille(d, d)
            modele = self.FauxModele()
            oreille.wakeword = modele
            oreille.seuil_reveil = .5
            self.assertFalse(oreille.verifier_reveil({"hey_orso": .32}))
            self.assertFalse(oreille.attention.en_session())
            self.assertTrue(oreille.verifier_reveil({"hey_orso": .81}))
            self.assertTrue(oreille.attention.en_session())
            self.assertEqual(modele.reinitialisations, 1)
            self.assertFalse(oreille.verifier_reveil({"hey_orso": .99}))
            self.assertEqual(modele.reinitialisations, 1)


if __name__ == "__main__":
    unittest.main()
