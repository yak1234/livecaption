"""Strict parsing for the catalog consumed by Python and Swift."""

from __future__ import annotations

import json
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Literal

from .version import CATALOG_SCHEMA_VERSION, CONTRACT_VERSION

LanguageSelection = Literal["forced", "hint", "automatic-only"]


class CatalogError(ValueError):
    pass


@dataclass(frozen=True, slots=True)
class LanguageSpec:
    label: str
    code: str
    prompt: str | None = None


@dataclass(frozen=True, slots=True)
class BackendCapabilities:
    timestamps: bool
    punctuation: bool
    detected_language: bool
    language_selection: LanguageSelection
    supported_languages: tuple[LanguageSpec, ...]

    def as_dict(self) -> dict[str, Any]:
        return {
            "timestamps": self.timestamps,
            "punctuation": self.punctuation,
            "detectedLanguage": self.detected_language,
            "languageSelection": self.language_selection,
            "supportedLanguages": [
                {"label": lang.label, "code": lang.code, "prompt": lang.prompt}
                for lang in self.supported_languages
            ],
        }


@dataclass(frozen=True, slots=True)
class StreamingTuning:
    hop: float
    interim_every: float
    max_window: float
    chunk_soft: float
    chunk_hard: float
    pause: float
    commit_lag: float


@dataclass(frozen=True, slots=True)
class RuntimeSpec:
    environment: str
    python: str


@dataclass(frozen=True, slots=True)
class BackendSpec:
    id: str
    display_name: str
    adapter: str
    model_asset: str
    runtime: RuntimeSpec
    capabilities: BackendCapabilities
    tuning: StreamingTuning


@dataclass(frozen=True, slots=True)
class BackendCatalog:
    schema_version: int
    contract_version: int
    backends: tuple[BackendSpec, ...]

    def backend(self, backend_id: str) -> BackendSpec:
        for backend in self.backends:
            if backend.id == backend_id:
                return backend
        raise CatalogError(f"unknown backend: {backend_id}")


def _required(mapping: dict[str, Any], key: str, expected: type, context: str) -> Any:
    value = mapping.get(key)
    if not isinstance(value, expected):
        raise CatalogError(f"{context}.{key} must be {expected.__name__}")
    return value


def _positive_number(mapping: dict[str, Any], key: str, context: str,
                     *, allow_zero: bool = False) -> float:
    value = mapping.get(key)
    if not isinstance(value, (int, float)) or isinstance(value, bool):
        raise CatalogError(f"{context}.{key} must be a number")
    value = float(value)
    if value < 0 if allow_zero else value <= 0:
        qualifier = "non-negative" if allow_zero else "positive"
        raise CatalogError(f"{context}.{key} must be {qualifier}")
    return value


def _parse_language(raw: Any, context: str) -> LanguageSpec:
    if not isinstance(raw, dict):
        raise CatalogError(f"{context} must be an object")
    label = _required(raw, "label", str, context).strip()
    code = _required(raw, "code", str, context).strip()
    prompt = raw.get("prompt")
    if not label or not code:
        raise CatalogError(f"{context} label and code must not be empty")
    if prompt is not None and not isinstance(prompt, str):
        raise CatalogError(f"{context}.prompt must be a string or null")
    return LanguageSpec(label=label, code=code, prompt=prompt)


def parse_catalog(raw: dict[str, Any]) -> BackendCatalog:
    schema_version = _required(raw, "schemaVersion", int, "catalog")
    contract_version = _required(raw, "contractVersion", int, "catalog")
    if schema_version != CATALOG_SCHEMA_VERSION:
        raise CatalogError(f"unsupported catalog schema version: {schema_version}")
    if contract_version != CONTRACT_VERSION:
        raise CatalogError(f"unsupported backend contract version: {contract_version}")

    raw_backends = _required(raw, "backends", list, "catalog")
    if not raw_backends:
        raise CatalogError("catalog.backends must not be empty")
    backends: list[BackendSpec] = []
    seen: set[str] = set()
    for index, item in enumerate(raw_backends):
        context = f"catalog.backends[{index}]"
        if not isinstance(item, dict):
            raise CatalogError(f"{context} must be an object")
        backend_id = _required(item, "id", str, context).strip()
        if not backend_id:
            raise CatalogError(f"{context}.id must not be empty")
        if backend_id in seen:
            raise CatalogError(f"duplicate backend id: {backend_id}")
        seen.add(backend_id)

        caps_raw = _required(item, "capabilities", dict, context)
        mode = _required(caps_raw, "languageSelection", str, f"{context}.capabilities")
        if mode not in ("forced", "hint", "automatic-only"):
            raise CatalogError(f"{context}.capabilities.languageSelection is invalid")
        language_items = _required(
            caps_raw, "supportedLanguages", list, f"{context}.capabilities")
        languages = tuple(
            _parse_language(value, f"{context}.capabilities.supportedLanguages[{i}]")
            for i, value in enumerate(language_items)
        )
        codes = [language.code for language in languages]
        if len(codes) != len(set(codes)):
            raise CatalogError(f"{context} contains duplicate language codes")

        tuning_raw = _required(item, "tuning", dict, context)
        runtime_raw = _required(item, "runtime", dict, context)
        backends.append(BackendSpec(
            id=backend_id,
            display_name=_required(item, "displayName", str, context).strip(),
            adapter=_required(item, "adapter", str, context).strip(),
            model_asset=_required(item, "modelAsset", str, context).strip(),
            runtime=RuntimeSpec(
                environment=_required(runtime_raw, "environment", str, f"{context}.runtime"),
                python=_required(runtime_raw, "python", str, f"{context}.runtime"),
            ),
            capabilities=BackendCapabilities(
                timestamps=_required(caps_raw, "timestamps", bool, f"{context}.capabilities"),
                punctuation=_required(caps_raw, "punctuation", bool, f"{context}.capabilities"),
                detected_language=_required(
                    caps_raw, "detectedLanguage", bool, f"{context}.capabilities"),
                language_selection=mode,
                supported_languages=languages,
            ),
            tuning=StreamingTuning(
                hop=_positive_number(tuning_raw, "hop", f"{context}.tuning"),
                interim_every=_positive_number(
                    tuning_raw, "interimEvery", f"{context}.tuning", allow_zero=True),
                max_window=_positive_number(tuning_raw, "maxWindow", f"{context}.tuning"),
                chunk_soft=_positive_number(tuning_raw, "chunkSoft", f"{context}.tuning"),
                chunk_hard=_positive_number(tuning_raw, "chunkHard", f"{context}.tuning"),
                pause=_positive_number(tuning_raw, "pause", f"{context}.tuning"),
                commit_lag=_positive_number(tuning_raw, "commitLag", f"{context}.tuning"),
            ),
        ))
        if not all((backends[-1].display_name, backends[-1].adapter,
                    backends[-1].model_asset, backends[-1].runtime.python)):
            raise CatalogError(f"{context} required strings must not be empty")
        if backends[-1].tuning.chunk_hard < backends[-1].tuning.chunk_soft:
            raise CatalogError(f"{context}.tuning.chunkHard must be >= chunkSoft")

    return BackendCatalog(schema_version, contract_version, tuple(backends))


def load_catalog(path: str | Path) -> BackendCatalog:
    catalog_path = Path(path)
    try:
        raw = json.loads(catalog_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        raise CatalogError(f"cannot load backend catalog {catalog_path}: {exc}") from exc
    if not isinstance(raw, dict):
        raise CatalogError("catalog root must be an object")
    return parse_catalog(raw)
