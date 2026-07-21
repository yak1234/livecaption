import hashlib
import json

import pytest

from asr.assets import (
    AssetError, load_model_manifest, load_profile, resolve_installed_asset, verify_asset)


def test_all_checked_in_manifests_and_profiles_parse():
    for path in sorted((__import__("pathlib").Path("models/manifests")).glob("*.json")):
        manifest = load_model_manifest(path)
        assert len(manifest.revision) == 40
        assert manifest.total_bytes > 0
    assert load_profile("models/profiles/nemotron-only.json").id == "nemotron-only"
    assert load_profile("models/profiles/multi-asr.json").id == "multi-asr"


def test_verify_asset_reports_missing_and_checksum(tmp_path):
    payload = b"known"
    digest = hashlib.sha256(payload).hexdigest()
    raw = {
        "schemaVersion": 1,
        "assetID": "fixture",
        "upstream": {"repository": "example/model", "revision": "a" * 40},
        "localPath": "models/fixture",
        "runtime": {"environment": "test", "architecture": "arm64", "minimumMacOS": "14.0"},
        "license": {"identifier": "CC0-1.0", "url": "https://example.invalid/license"},
        "attribution": "Test fixture",
        "notices": ["notices/test.txt"],
        "files": [{"path": "weight.bin", "bytes": len(payload), "sha256": digest}],
    }
    manifest_path = tmp_path / "manifest.json"
    manifest_path.write_text(json.dumps(raw))
    manifest = load_model_manifest(manifest_path)
    assert verify_asset(manifest, tmp_path) == ["missing weight.bin"]
    target = tmp_path / "models/fixture"
    target.mkdir(parents=True)
    (target / "weight.bin").write_bytes(b"bad")
    assert "size mismatch" in verify_asset(manifest, tmp_path)[0]
    (target / "weight.bin").write_bytes(b"other")
    assert "checksum mismatch" in verify_asset(manifest, tmp_path)[0]
    (target / "weight.bin").write_bytes(payload)
    assert verify_asset(manifest, tmp_path) == []
    manifests = tmp_path / "models/manifests"
    manifests.mkdir(parents=True)
    (manifests / "fixture.json").write_text(json.dumps(raw))
    assert resolve_installed_asset("fixture", tmp_path) == target


def test_manifest_rejects_unsafe_paths(tmp_path):
    path = tmp_path / "bad.json"
    path.write_text(json.dumps({"schemaVersion": 1, "files": [{"path": "../bad"}]}))
    with pytest.raises(AssetError):
        load_model_manifest(path)
