"""Orchestrateur multi-fournisseurs d'Orso.

Aucun fournisseur n'est obligatoire : Ollama fonctionne en local sans clé ni coût par requête.
Les API distantes sont opt-in et facturées par leur fournisseur. Les abonnements web ne sont
jamais assimilés à un accès API. Ce module est volontairement indépendant du contrôleur Mac.
"""
from __future__ import annotations

import asyncio
import json
import os
from dataclasses import dataclass, field
from typing import Any, AsyncIterator, Protocol

import aiohttp

from confidentialite import D1, D2, DataTransferRequest, Politique


class ProviderError(RuntimeError):
    """Erreur exploitable pour décider d'un basculement."""


@dataclass
class Message:
    role: str
    content: str
    name: str | None = None

    def as_dict(self) -> dict[str, str]:
        value = {"role": self.role, "content": self.content}
        if self.name:
            value["name"] = self.name
        return value


@dataclass
class ModelReply:
    provider: str
    model: str
    text: str
    usage: dict[str, int] = field(default_factory=dict)
    fallback: bool = False


class Provider(Protocol):
    name: str
    model: str
    free: bool

    async def complete(self, messages: list[Message], *, temperature: float = 0.2) -> ModelReply: ...
    async def stream(self, messages: list[Message], *, temperature: float = 0.2) -> AsyncIterator[str]: ...


class OllamaProvider:
    """Modèles locaux servis par Ollama ; aucun compte ni paiement requis."""

    name = "ollama"
    free = True
    remote = False

    def __init__(self, model: str = "qwen2.5:7b", base_url: str = "http://127.0.0.1:11434", timeout: int = 180):
        self.model, self.base_url, self.timeout = model, base_url.rstrip("/"), timeout

    async def complete(self, messages: list[Message], *, temperature: float = 0.2) -> ModelReply:
        payload = {"model": self.model, "messages": [m.as_dict() for m in messages],
                   "stream": False, "options": {"temperature": temperature}}
        try:
            async with aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=self.timeout)) as session:
                async with session.post(self.base_url + "/api/chat", json=payload) as response:
                    if response.status != 200:
                        raise ProviderError(f"Ollama HTTP {response.status}: {(await response.text())[:300]}")
                    data = await response.json()
            return ModelReply(self.name, self.model, data.get("message", {}).get("content", ""),
                              {"prompt_tokens": data.get("prompt_eval_count", 0),
                               "completion_tokens": data.get("eval_count", 0)})
        except (aiohttp.ClientError, asyncio.TimeoutError) as exc:
            raise ProviderError(f"Ollama indisponible : {exc}") from exc

    async def stream(self, messages: list[Message], *, temperature: float = 0.2) -> AsyncIterator[str]:
        payload = {"model": self.model, "messages": [m.as_dict() for m in messages],
                   "stream": True, "options": {"temperature": temperature}}
        try:
            async with aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=self.timeout)) as session:
                async with session.post(self.base_url + "/api/chat", json=payload) as response:
                    if response.status != 200:
                        raise ProviderError(f"Ollama HTTP {response.status}: {(await response.text())[:300]}")
                    async for raw in response.content:
                        if not raw.strip():
                            continue
                        try:
                            event = json.loads(raw)
                        except ValueError:
                            continue
                        token = (event.get("message") or {}).get("content", "")
                        if token:
                            yield token
        except (aiohttp.ClientError, asyncio.TimeoutError) as exc:
            raise ProviderError(f"Ollama indisponible : {exc}") from exc


class OpenAICompatibleProvider:
    """Connecteur API standard. Clé facultative ; aucune authentification d'abonnement simulée."""

    free = False
    remote = True

    def __init__(self, name: str, model: str, base_url: str, api_key: str, timeout: int = 120):
        if not api_key:
            raise ValueError("Clé API absente")
        self.name, self.model = name, model
        self.base_url, self.api_key, self.timeout = base_url.rstrip("/"), api_key, timeout

    async def complete(self, messages: list[Message], *, temperature: float = 0.2) -> ModelReply:
        payload = {"model": self.model, "messages": [m.as_dict() for m in messages],
                   "temperature": temperature, "stream": False}
        try:
            async with aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=self.timeout)) as session:
                async with session.post(self.base_url + "/chat/completions", json=payload,
                    headers={"Authorization": "Bearer " + self.api_key}) as response:
                    if response.status != 200:
                        raise ProviderError(f"{self.name} HTTP {response.status}: {(await response.text())[:300]}")
                    data = await response.json()
            choice = (data.get("choices") or [{}])[0]
            usage = data.get("usage") or {}
            return ModelReply(self.name, self.model, (choice.get("message") or {}).get("content") or "",
                              {"prompt_tokens": usage.get("prompt_tokens", 0),
                               "completion_tokens": usage.get("completion_tokens", 0)})
        except (aiohttp.ClientError, asyncio.TimeoutError) as exc:
            raise ProviderError(f"{self.name} indisponible : {exc}") from exc

    async def stream(self, messages: list[Message], *, temperature: float = 0.2) -> AsyncIterator[str]:
        payload = {"model": self.model, "messages": [m.as_dict() for m in messages],
                   "temperature": temperature, "stream": True}
        try:
            async with aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=self.timeout)) as session:
                async with session.post(self.base_url + "/chat/completions", json=payload,
                    headers={"Authorization": "Bearer " + self.api_key}) as response:
                    if response.status != 200:
                        raise ProviderError(f"{self.name} HTTP {response.status}: {(await response.text())[:300]}")
                    async for raw in response.content:
                        line = raw.decode("utf-8", "replace").strip()
                        if not line.startswith("data:") or line == "data: [DONE]":
                            continue
                        try:
                            event = json.loads(line[5:].strip())
                            token = (event.get("choices") or [{}])[0].get("delta", {}).get("content")
                        except (ValueError, IndexError, AttributeError):
                            continue
                        if token:
                            yield token
        except (aiohttp.ClientError, asyncio.TimeoutError) as exc:
            raise ProviderError(f"{self.name} indisponible : {exc}") from exc


class BrainRouter:
    """Routage par disponibilité, priorité et coût, avec basculement sur erreur."""

    def __init__(self, providers: list[Provider], *, prefer_free: bool = True, politique: Politique | None = None,
                 classes=(D1, D2), tache: str | None = None):
        self.providers = list(providers)
        self.prefer_free = prefer_free
        self.last_provider: str | None = None
        # Sans politique fournie : Local strict. La confidentialité filtre AVANT le routage ;
        # un fournisseur distant refusé n'est jamais appelé, même en repli.
        self.politique = politique or Politique()
        self.classes, self.tache = frozenset(classes), tache

    def permis(self, provider) -> tuple[bool, str]:
        distant = getattr(provider, "remote", not getattr(provider, "free", False))
        d = self.politique.decider(DataTransferRequest(provider.name, self.classes, "multi-cerveaux", self.tache, distant))
        return d.ok, d.raison

    @classmethod
    def from_environment(cls) -> "BrainRouter":
        providers: list[Provider] = []
        # Local d'abord : aucune dépense implicite.
        if os.getenv("ORSO_OLLAMA_ENABLED", "1").lower() not in ("0", "false", "no"):
            providers.append(OllamaProvider(
                os.getenv("ORSO_OLLAMA_MODEL", "qwen2.5:7b"),
                os.getenv("ORSO_OLLAMA_URL", "http://127.0.0.1:11434")))
        # Les connecteurs distants ne sont activés que si une clé API est explicitement fournie.
        if os.getenv("OPENAI_API_KEY"):
            providers.append(OpenAICompatibleProvider("openai", os.getenv("ORSO_OPENAI_MODEL", "gpt-4.1-mini"),
                os.getenv("ORSO_OPENAI_BASE_URL", "https://api.openai.com/v1"), os.environ["OPENAI_API_KEY"]))
        if os.getenv("GROK_API_KEY"):
            providers.append(OpenAICompatibleProvider("grok", os.getenv("ORSO_GROK_MODEL", "grok-3-mini"),
                os.getenv("ORSO_GROK_BASE_URL", "https://api.x.ai/v1"), os.environ["GROK_API_KEY"]))
        return cls(providers)

    def ordered(self) -> list[Provider]:
        return sorted(self.providers, key=lambda p: (not p.free if self.prefer_free else p.free))

    async def complete(self, messages: list[Message], *, temperature: float = 0.2) -> ModelReply:
        if not self.providers:
            raise ProviderError("Aucun cerveau configuré. Installe Ollama ou configure explicitement un connecteur API.")
        errors = []
        for provider in self.ordered():
            ok, raison = self.permis(provider)
            if not ok:
                errors.append(f"{provider.name}: bloqué ({raison})")
                continue
            try:
                result = await provider.complete(messages, temperature=temperature)
                self.last_provider = provider.name
                result.fallback = bool(errors)
                return result
            except ProviderError as exc:
                errors.append(f"{provider.name}: {exc}")
        raise ProviderError("Tous les cerveaux sont indisponibles : " + " | ".join(errors))

    async def stream(self, messages: list[Message], *, temperature: float = 0.2) -> AsyncIterator[str]:
        """Le basculement n'a lieu qu'avant le premier token : pas de réponse doublée après émission."""
        errors = []
        for provider in self.ordered():
            ok, raison = self.permis(provider)
            if not ok:
                errors.append(f"{provider.name}: bloqué ({raison})")
                continue
            emitted = False
            try:
                async for token in provider.stream(messages, temperature=temperature):
                    emitted = True
                    self.last_provider = provider.name
                    yield token
                if not emitted:
                    raise ProviderError(f"{provider.name} n'a renvoyé aucun contenu")
                return
            except ProviderError as exc:
                if emitted:
                    raise ProviderError(f"{provider.name} a interrompu le flux après émission ; reprise automatique annulée pour éviter un doublon.") from exc
                errors.append(f"{provider.name}: {exc}")
        raise ProviderError("Aucun cerveau disponible : " + " | ".join(errors))


def available_providers() -> list[dict[str, Any]]:
    """État non sensible, sans exposer les clés."""
    router = BrainRouter.from_environment()
    return [{"name": p.name, "model": p.model, "free": p.free} for p in router.ordered()]
