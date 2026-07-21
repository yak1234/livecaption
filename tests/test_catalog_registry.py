import json

import numpy as np
import pytest

from asr.catalog import CatalogError, load_catalog, parse_catalog
from asr.registry import BackendRegistry
from asr.types import TranscriptResult


class FakeBackend:
    def __init__(self, spec, project_dir):
        self.spec = spec
        self.project_dir = project_dir
        self.loaded = False
        self.closed = False

    def load(self, model_path, language):
        self.loaded = True

    def warm_up(self):
        if not self.loaded:
            raise RuntimeError("not loaded")

    def transcribe(self, audio: np.ndarray) -> TranscriptResult:
        return TranscriptResult("fake", "en")

    def close(self):
        self.closed = True


def minimal_catalog(adapter="fake"):
    return {
        "schemaVersion": 1,
        "contractVersion": 1,
        "backends": [{
            "id": "fake",
            "displayName": "Fake",
            "adapter": adapter,
            "modelAsset": "fake-model",
            "runtime": {"environment": "test", "python": "python"},
            "capabilities": {
                "timestamps": False,
                "punctuation": False,
                "detectedLanguage": True,
                "languageSelection": "automatic-only",
                "supportedLanguages": [{"label": "Automatic", "code": "auto"}],
            },
            "tuning": {
                "hop": 0.2,
                "interimEvery": 0,
                "maxWindow": 10,
                "chunkSoft": 2,
                "chunkHard": 4,
                "pause": 0.3,
                "commitLag": 0.5,
            },
        }],
    }


def test_repository_catalog_is_valid():
    catalog = load_catalog("config/asr-backends.json")
    assert catalog.backend("nemotron-mlx").adapter == "nemotron-mlx"
    assert catalog.backend("parakeet-mlx").capabilities.language_selection == "automatic-only"


def test_registry_constructs_conforming_backend():
    catalog = parse_catalog(minimal_catalog())
    registry = BackendRegistry(catalog, {"fake": FakeBackend})
    backend = registry.create("fake", "/tmp/project")
    backend.load(None, None)
    backend.warm_up()
    assert backend.transcribe(np.zeros(10, dtype=np.float32)).text == "fake"
    backend.close()
    assert backend.closed


def test_catalog_rejects_duplicate_ids():
    raw = minimal_catalog()
    raw["backends"].append(json.loads(json.dumps(raw["backends"][0])))
    with pytest.raises(CatalogError, match="duplicate backend id"):
        parse_catalog(raw)


def test_catalog_rejects_contract_mismatch():
    raw = minimal_catalog()
    raw["contractVersion"] = 99
    with pytest.raises(CatalogError, match="contract version"):
        parse_catalog(raw)


def test_registry_rejects_unknown_adapter():
    catalog = parse_catalog(minimal_catalog("not-registered"))
    with pytest.raises(CatalogError, match="unregistered backend adapters"):
        BackendRegistry(catalog, {"fake": FakeBackend})


def test_catalog_rejects_invalid_language_mode():
    raw = minimal_catalog()
    raw["backends"][0]["capabilities"]["languageSelection"] = "pretend-forced"
    with pytest.raises(CatalogError, match="languageSelection"):
        parse_catalog(raw)
