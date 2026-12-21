import asyncio
import os
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "app"))
from multi_cerveaux import BrainRouter, Message, ModelReply, ProviderError
from confidentialite import D1, D2, Politique


def cloud(*noms):
    return Politique(mode="cloud_autorise", fournisseurs={n: {"classes": [D1, D2], "captures": False} for n in noms})


class FakeProvider:
    def __init__(self, name, free, result=None, error=False, tokens=()):
        self.name, self.model, self.free = name, name + "-model", free
        self.result, self.error, self.tokens = result, error, tokens

    async def complete(self, messages, temperature=0.2):
        if self.error:
            raise ProviderError("indisponible")
        return ModelReply(self.name, self.model, self.result or "ok")

    async def stream(self, messages, temperature=0.2):
        if self.error:
            raise ProviderError("indisponible")
        for token in self.tokens:
            yield token


class RouterTests(unittest.TestCase):
    def test_free_provider_is_preferred(self):
        paid, local = FakeProvider("api", False), FakeProvider("local", True)
        router = BrainRouter([paid, local])
        self.assertEqual(router.ordered()[0].name, "local")

    def test_fallback_before_response(self):
        router = BrainRouter([FakeProvider("local", True, error=True),
                              FakeProvider("api", False, result="answer")], politique=cloud("api"))
        result = asyncio.run(router.complete([Message("user", "hello")]))
        self.assertEqual(result.text, "answer")
        self.assertTrue(result.fallback)

    def test_no_provider_is_explicit(self):
        with self.assertRaisesRegex(ProviderError, "Aucun cerveau configuré"):
            asyncio.run(BrainRouter([]).complete([Message("user", "hello")]))

    def test_stream_does_not_duplicate_after_partial_output(self):
        router = BrainRouter([FakeProvider("local", True, error=True),
                              FakeProvider("api", False, tokens=["first"])], politique=cloud("api"))
        async def run():
            return [token async for token in router.stream([Message("user", "hello")])]
        self.assertEqual(asyncio.run(run()), ["first"])

    def test_strict_mode_never_calls_remote_even_as_fallback(self):
        api = FakeProvider("api", False, result="answer")
        api.appels = 0
        orig = api.complete
        async def compte(messages, temperature=0.2):
            api.appels += 1
            return await orig(messages, temperature)
        api.complete = compte
        router = BrainRouter([FakeProvider("local", True, error=True), api])      # aucune politique : Local strict
        with self.assertRaisesRegex(ProviderError, "bloqué"):
            asyncio.run(router.complete([Message("user", "hello")]))
        self.assertEqual(api.appels, 0)

    def test_unlisted_remote_provider_is_blocked_in_cloud_mode(self):
        router = BrainRouter([FakeProvider("grok", False, result="x")], politique=cloud("openai"))
        with self.assertRaisesRegex(ProviderError, "bloqué"):
            asyncio.run(router.complete([Message("user", "hello")]))

    def test_message_serialization(self):
        self.assertEqual(Message("user", "salut").as_dict(), {"role": "user", "content": "salut"})


if __name__ == "__main__":
    unittest.main()
