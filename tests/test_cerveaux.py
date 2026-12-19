import unittest

from app.cerveaux import (
    Completion, FailureKind, Model, Orchestrator, ProviderFailure, TaskContext,
)


class FakeProvider:
    def __init__(self, name, model, outcome):
        self.name = name
        self._model = model
        self.outcome = outcome
        self.received = []

    def models(self):
        return [self._model]

    async def complete(self, model, messages):
        self.received.append(tuple(dict(m) for m in messages))
        if isinstance(self.outcome, Exception):
            raise self.outcome
        return Completion(self.outcome, self.name, model.model_id, {"input_tokens": 3})


class OrchestratorTests(unittest.IsolatedAsyncioTestCase):
    async def test_quota_fallback_keeps_same_task_context(self):
        first = FakeProvider("first", Model("first", "model-a", priority=1),
                             ProviderFailure(FailureKind.QUOTA, "limit reached"))
        second = FakeProvider("second", Model("second", "model-b", priority=2), "done")
        context = TaskContext(messages=[{"role": "user", "content": "continue this task"}])

        result = await Orchestrator([first, second]).run(context)

        self.assertEqual(result.provider, "second")
        self.assertEqual(first.received, second.received)
        self.assertEqual(context.messages[-1], {"role": "assistant", "content": "done"})
        self.assertEqual(context.metadata["last_provider"], "second")

    async def test_policy_failure_does_not_fall_back(self):
        first = FakeProvider("first", Model("first", "model-a", priority=1),
                             ProviderFailure(FailureKind.POLICY, "blocked"))
        second = FakeProvider("second", Model("second", "model-b", priority=2), "must not run")
        context = TaskContext(messages=[{"role": "user", "content": "request"}])

        with self.assertRaises(ProviderFailure):
            await Orchestrator([first, second]).run(context)

        self.assertEqual(second.received, [])
        self.assertEqual(len(context.messages), 1)

    async def test_capability_filter(self):
        text = FakeProvider("text", Model("text", "t", frozenset({"text"})), "ok")
        vision = FakeProvider("vision", Model("vision", "v", frozenset({"text", "vision"})), "ok")
        models = Orchestrator([text, vision]).available_models(frozenset({"text", "vision"}))
        self.assertEqual([model.provider for model in models], ["vision"])


if __name__ == "__main__":
    unittest.main()
