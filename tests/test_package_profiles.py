import json

import pytest

from asr.assets import AssetError, load_profile


def test_profiles_name_exact_backend_and_asset_sets():
    nemotron = load_profile("models/profiles/nemotron-only.json")
    assert nemotron.backends == ("nemotron-mlx",)
    assert nemotron.model_assets == ("nemotron-mlx-8bit",)
    multi = load_profile("models/profiles/multi-asr.json")
    assert multi.backends == ("nemotron-mlx", "parakeet-mlx")
    assert multi.model_assets == (
        "nemotron-mlx-8bit", "parakeet-tdt-0.6b-v3-mlx-8bit")


def test_profile_rejects_duplicate_assets(tmp_path):
    path = tmp_path / "bad.json"
    path.write_text(json.dumps({
        "schemaVersion": 1, "id": "bad", "backends": ["one"],
        "runtimes": ["mlx"], "modelAssets": ["same", "same"],
    }))
    with pytest.raises(AssetError, match="duplicates"):
        load_profile(path)
