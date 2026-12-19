"""Détection des capacités matérielles et Apple d'Orso.

La détection matérielle ne remplace jamais le contrôle d disponibilité natif
de Foundation Models : seul le compagnon Swift peut confirmer le modèle Apple
effectivement chargé, sa variante et son état de disponibilité.
"""
from __future__ import annotations

import platform
import sys
from dataclasses import asdict, dataclass
from typing import Any


def _version_tuple(value: str) -> tuple[int, ...]:
    parts = []
    for part in value.split("."):
        digits = "".join(c for c in part if c.isdigit())
        if not digits:
            break
        parts.append(int(digits))
    return tuple(parts)


@dataclass(frozen=True)
class HostCapabilities:
    platform: str
    architecture: str
    os_version: str
    apple_silicon: bool
    intel_mac: bool
    apple_intelligence_hardware_eligible: bool
    siri_ai_os_eligible: bool
    ollama_candidate: bool
    notes: tuple[str, ...]

    def as_dict(self) -> dict[str, Any]:
        data = asdict(self)
        data["notes"] = list(self.notes)
        return data


def detect_host(
    system: str | None = None,
    machine: str | None = None,
    release: str | None = None,
) -> HostCapabilities:
    """Décrit le poste local sans prétendre qu'un framework Apple est disponible."""
    system = system or platform.system()
    machine = (machine or platform.machine()).lower()
    release = release or platform.mac_ver()[0] or platform.release()
    version = _version_tuple(release)
    mac = system == "Darwin"
    intel = mac and machine in {"x86_64", "amd64", "i386", "i686"}
    arm = mac and machine in {"arm64", "aarch64"}
    # Apple Intelligence exige Apple silicon et macOS 15.1 minimum.
    afm_hardware = arm and version >= (15, 1)
    # Siri AI (nouvelle génération) exige le système macOS 27 sur matériel compatible.
    siri_os = arm and version >= (27, 0)
    notes: list[str] = []
    if intel:
        notes.append("Mac Intel : Apple Intelligence et Apple Foundation Models ne sont pas disponibles.")
        notes.append("Utiliser Ollama si les ressources CPU/RAM le permettent, ou un agent/cloud connecté.")
    elif arm:
        notes.append("Mac Apple silicon : vérifier l'éligibilité et la disponibilité réelle via Foundation Models.")
        if not afm_hardware:
            notes.append("Mettre à jour macOS vers une version compatible pour Apple Intelligence.")
        if not siri_os:
            notes.append("La nouvelle Siri AI dépend d'une version de macOS et d'un appareil compatibles.")
    else:
        notes.append("Plateforme non-Mac : utiliser les connecteurs adaptés à cette plateforme.")
    return HostCapabilities(
        platform=system,
        architecture=machine,
        os_version=release,
        apple_silicon=arm,
        intel_mac=intel,
        apple_intelligence_hardware_eligible=bool(afm_hardware),
        siri_ai_os_eligible=bool(siri_os),
        ollama_candidate=(system in {"Darwin", "Linux", "Windows"}),
        notes=tuple(notes),
    )


def merge_companion_capabilities(host: dict[str, Any], companion: dict[str, Any] | None) -> dict[str, Any]:
    """Ajoute les capacités déclarées par un compagnon authentifié (ex. iPhone).

    Le client doit envoyer un manifeste signé/authentifié par le canal privé Orso.
    Les valeurs du compagnon ne sont jamais déduites du Mac hôte.
    """
    result = dict(host)
    if not companion:
        result["companion"] = None
        return result
    allowed = {
        "device_type", "os_version", "apple_intelligence_enabled",
        "foundation_models_available", "foundation_model_variant",
        "app_intents_available", "siri_ai_available", "locale",
    }
    result["companion"] = {key: companion[key] for key in allowed if key in companion}
    return result
