"""Phrases réelles entendues chez l'utilisateur : le nom d'appel et le filtre « on parle de lui » (journal du 21/12)."""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "app"))
from oreille import Attention  # noqa: E402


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


if __name__ == "__main__":
    unittest.main()
