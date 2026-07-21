"""Opt-in installed-model smoke tests; excluded from the fast contract suite."""

import os

import numpy as np
import pytest

from asr.catalog import load_catalog
from asr.assets import resolve_installed_asset
from asr.registry import BackendRegistry

pytestmark = pytest.mark.skipif(
    os.environ.get("LIVECAPTION_MODEL_SMOKE") != "1",
    reason="set LIVECAPTION_MODEL_SMOKE=1 to test installed model assets",
)


@pytest.mark.parametrize("backend_id", ["nemotron-mlx", "parakeet-mlx"])
def test_installed_backend_load_warm_transcribe_close(backend_id):
    catalog = load_catalog("config/asr-backends.json")
    backend = BackendRegistry(catalog).create(backend_id, ".")
    try:
        backend.load(str(resolve_installed_asset(backend.spec.model_asset, ".")), None)
        backend.warm_up()
        result = backend.transcribe(np.zeros(16_000, dtype=np.float32))
        assert isinstance(result.text, str)
        starts = [token.start for token in result.tokens]
        assert starts == sorted(starts)
    finally:
        backend.close()
