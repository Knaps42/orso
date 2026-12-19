"""Provider-neutral orchestration primitives for ORSO.

No vendor authentication, HTTP client, or API key handling lives here.
Concrete adapters must use each provider's documented integration path.
"""
from __future__ import annotations

from dataclasses import dataclass, field
from enum import Enum
from typing import Any, Protocol, Sequence
import uuid


class FailureKind(str, Enum):
    QUOTA = "quota"
    RATE_LIMIT = "rate_limit"
    UNAVAILABLE = "unavailable"
    AUTH = "auth"
    INVALID_REQUEST = "invalid_request"
    POLICY = "policy"
    UNKNOWN = "unknown"


FALLBACK_FAILURES = {
    FailureKind.QUOTA, FailureKind.RATE_LIMIT,
    FailureKind.UNAVAILABLE, FailureKind.AUTH,
}


@dataclass(frozen=True)
class Model:
    provider: str
    model_id: str
    capabilities: frozenset[str] = frozenset({"text"})
    subscription_auth: bool = False
    api_billing: bool = True
    priority: int = 100


@dataclass
class TaskContext:
    """Portable task state; never stores hidden model reasoning."""
    task_id: str = field(default_factory=lambda: str(uuid.uuid4()))
    messages: list[dict[str, str]] = field(default_factory=list)
    metadata: dict[str, Any] = field(default_factory=dict)

    def snapshot(self) -> tuple[dict[str, str], ...]:
        return tuple(dict(message) for message in self.messages)


@dataclass(frozen=True)
class Completion:
    text: str
    provider: str
    model_id: str
    usage: dict[str, Any] = field(default_factory=dict)


class ProviderFailure(Exception):
    def __init__(self, kind: FailureKind, message: str = "") -> None:
        super().__init__(message or kind.value)
        self.kind = kind


class Provider(Protocol):
    name: str

    def models(self) -> Sequence[Model]: ...

    async def complete(
        self, model: Model, messages: Sequence[dict[str, str]]
    ) -> Completion: ...


class NoEligibleProvider(RuntimeError):
    pass


class AllProvidersFailed(RuntimeError):
    def __init__(self, failures: Sequence[tuple[str, FailureKind, str]]) -> None:
        self.failures = tuple(failures)
        summary = "; ".join(f"{name}: {kind.value} ({message})"
                            for name, kind, message in failures)
        super().__init__(summary or "No provider could complete the task")


class Orchestrator:
    """Select eligible models and fall back only on classified provider failures."""

    def __init__(self, providers: Sequence[Provider]) -> None:
        self._providers = {provider.name: provider for provider in providers}

    def available_models(self, required: frozenset[str] = frozenset({"text"})) -> list[Model]:
        models = [
            model
            for provider in self._providers.values()
            for model in provider.models()
            if required.issubset(model.capabilities)
        ]
        return sorted(models, key=lambda model: (model.priority, model.provider, model.model_id))

    async def run(
        self,
        context: TaskContext,
        required: frozenset[str] = frozenset({"text"}),
        preferred_provider: str | None = None,
    ) -> Completion:
        candidates = self.available_models(required)
        if preferred_provider:
            candidates.sort(key=lambda model: (model.provider != preferred_provider, model.priority))
        if not candidates:
            raise NoEligibleProvider(f"No model supports: {', '.join(sorted(required))}")

        # Freeze input for the whole attempt chain. Failed providers cannot advance
        # or mutate the shared task history.
        input_messages = context.snapshot()
        failures: list[tuple[str, FailureKind, str]] = []
        for model in candidates:
            provider = self._providers[model.provider]
            try:
                result = await provider.complete(model, input_messages)
            except ProviderFailure as exc:
                failures.append((model.provider, exc.kind, str(exc)))
                if exc.kind not in FALLBACK_FAILURES:
                    raise
                continue

            context.messages.append({"role": "assistant", "content": result.text})
            context.metadata["last_provider"] = result.provider
            context.metadata["last_model"] = result.model_id
            context.metadata["last_usage"] = dict(result.usage)
            return result

        raise AllProvidersFailed(failures)
