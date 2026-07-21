"""Pinned model manifests, integrity checks, profiles, and atomic acquisition."""

from __future__ import annotations

import hashlib
import json
import os
import platform
import shutil
import tempfile
from dataclasses import dataclass
from pathlib import Path, PurePosixPath
from typing import Any

MODEL_MANIFEST_SCHEMA_VERSION = 1
PACKAGE_PROFILE_SCHEMA_VERSION = 1


class AssetError(ValueError):
    pass


@dataclass(frozen=True, slots=True)
class AssetFile:
    path: str
    bytes: int
    sha256: str


@dataclass(frozen=True, slots=True)
class ModelAssetManifest:
    asset_id: str
    repository: str
    revision: str
    local_path: str
    environment: str
    architecture: str
    minimum_macos: str
    license_identifier: str
    license_url: str
    attribution: str
    notices: tuple[str, ...]
    files: tuple[AssetFile, ...]
    raw: dict[str, Any]

    @property
    def total_bytes(self) -> int:
        return sum(item.bytes for item in self.files)


@dataclass(frozen=True, slots=True)
class PackageProfile:
    id: str
    backends: tuple[str, ...]
    runtimes: tuple[str, ...]
    model_assets: tuple[str, ...]


def _string(value: Any, context: str) -> str:
    if not isinstance(value, str) or not value.strip():
        raise AssetError(f"{context} must be a non-empty string")
    return value.strip()


def _object(value: Any, context: str) -> dict[str, Any]:
    if not isinstance(value, dict):
        raise AssetError(f"{context} must be an object")
    return value


def _safe_relative(value: Any, context: str) -> str:
    path = _string(value, context)
    pure = PurePosixPath(path)
    if pure.is_absolute() or ".." in pure.parts:
        raise AssetError(f"{context} must be a safe relative path")
    return path


def parse_model_manifest(raw: dict[str, Any]) -> ModelAssetManifest:
    if raw.get("schemaVersion") != MODEL_MANIFEST_SCHEMA_VERSION:
        raise AssetError(f"unsupported model manifest schema: {raw.get('schemaVersion')}")
    upstream = _object(raw.get("upstream"), "manifest.upstream")
    runtime = _object(raw.get("runtime"), "manifest.runtime")
    license_spec = _object(raw.get("license"), "manifest.license")
    raw_files = raw.get("files")
    if not isinstance(raw_files, list) or not raw_files:
        raise AssetError("manifest.files must be a non-empty array")
    files: list[AssetFile] = []
    seen: set[str] = set()
    for index, value in enumerate(raw_files):
        item = _object(value, f"manifest.files[{index}]")
        path = _safe_relative(item.get("path"), f"manifest.files[{index}].path")
        if path in seen:
            raise AssetError(f"duplicate manifest file: {path}")
        seen.add(path)
        size = item.get("bytes")
        digest = _string(item.get("sha256"), f"manifest.files[{index}].sha256")
        if not isinstance(size, int) or isinstance(size, bool) or size < 0:
            raise AssetError(f"manifest.files[{index}].bytes must be non-negative")
        if len(digest) != 64 or any(ch not in "0123456789abcdef" for ch in digest):
            raise AssetError(f"manifest.files[{index}].sha256 must be lowercase SHA-256")
        files.append(AssetFile(path, size, digest))
    notices = raw.get("notices")
    if not isinstance(notices, list) or not notices:
        raise AssetError("manifest.notices must be a non-empty array")
    return ModelAssetManifest(
        asset_id=_string(raw.get("assetID"), "manifest.assetID"),
        repository=_string(upstream.get("repository"), "manifest.upstream.repository"),
        revision=_string(upstream.get("revision"), "manifest.upstream.revision"),
        local_path=_safe_relative(raw.get("localPath"), "manifest.localPath"),
        environment=_string(runtime.get("environment"), "manifest.runtime.environment"),
        architecture=_string(runtime.get("architecture"), "manifest.runtime.architecture"),
        minimum_macos=_string(runtime.get("minimumMacOS"), "manifest.runtime.minimumMacOS"),
        license_identifier=_string(license_spec.get("identifier"), "manifest.license.identifier"),
        license_url=_string(license_spec.get("url"), "manifest.license.url"),
        attribution=_string(raw.get("attribution"), "manifest.attribution"),
        notices=tuple(_safe_relative(value, "manifest.notices[]") for value in notices),
        files=tuple(files), raw=raw)


def load_model_manifest(path: str | Path) -> ModelAssetManifest:
    try:
        raw = json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        raise AssetError(f"cannot load model manifest {path}: {exc}") from exc
    return parse_model_manifest(_object(raw, "manifest"))


def load_manifests(directory: str | Path) -> dict[str, ModelAssetManifest]:
    manifests: dict[str, ModelAssetManifest] = {}
    for path in sorted(Path(directory).glob("*.json")):
        manifest = load_model_manifest(path)
        if manifest.asset_id in manifests:
            raise AssetError(f"duplicate model asset ID: {manifest.asset_id}")
        manifests[manifest.asset_id] = manifest
    return manifests


def verify_asset(manifest: ModelAssetManifest, project_dir: str | Path,
                 *, asset_dir: str | Path | None = None) -> list[str]:
    root = Path(asset_dir) if asset_dir is not None else Path(project_dir) / manifest.local_path
    failures: list[str] = []
    for expected in manifest.files:
        path = root / expected.path
        if not path.is_file():
            failures.append(f"missing {expected.path}")
            continue
        size = path.stat().st_size
        if size != expected.bytes:
            failures.append(f"size mismatch for {expected.path}: {size} != {expected.bytes}")
            continue
        digest = hashlib.sha256(path.read_bytes()).hexdigest()
        if digest != expected.sha256:
            failures.append(f"checksum mismatch for {expected.path}")
    return failures


def resolve_installed_asset(asset_id: str, project_dir: str | Path) -> Path:
    """Resolve a declared asset only after full manifest verification."""
    project = Path(project_dir).resolve()
    manifest_path = project / f"models/manifests/{asset_id}.json"
    manifest = load_model_manifest(manifest_path)
    failures = verify_asset(manifest, project)
    if failures:
        raise AssetError(
            f"model asset {asset_id} is unavailable: {'; '.join(failures)}; "
            f"run scripts/model-assets.py acquire {asset_id}")
    return project / manifest.local_path


def acquire_asset(manifest: ModelAssetManifest, project_dir: str | Path) -> Path:
    """Download a pinned revision to staging, verify it, then atomically activate it."""
    from huggingface_hub import snapshot_download

    project = Path(project_dir).resolve()
    target = project / manifest.local_path
    target.parent.mkdir(parents=True, exist_ok=True)
    staging = Path(tempfile.mkdtemp(prefix=f".{manifest.asset_id}.stage-", dir=target.parent))
    backup = target.with_name(f".{target.name}.previous")
    try:
        snapshot_download(
            repo_id=manifest.repository,
            revision=manifest.revision,
            local_dir=staging,
            allow_patterns=[item.path for item in manifest.files],
        )
        failures = verify_asset(manifest, project, asset_dir=staging)
        if failures:
            raise AssetError("download verification failed: " + "; ".join(failures))
        if target.exists():
            if backup.exists():
                shutil.rmtree(backup)
            os.replace(target, backup)
        try:
            os.replace(staging, target)
        except Exception:
            if backup.exists() and not target.exists():
                os.replace(backup, target)
            raise
        if backup.exists():
            shutil.rmtree(backup)
        return target
    finally:
        if staging.exists():
            shutil.rmtree(staging)


def load_profile(path: str | Path) -> PackageProfile:
    try:
        raw = json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        raise AssetError(f"cannot load package profile {path}: {exc}") from exc
    raw = _object(raw, "profile")
    if raw.get("schemaVersion") != PACKAGE_PROFILE_SCHEMA_VERSION:
        raise AssetError(f"unsupported package profile schema: {raw.get('schemaVersion')}")

    def strings(key: str) -> tuple[str, ...]:
        values = raw.get(key)
        if not isinstance(values, list) or not values:
            raise AssetError(f"profile.{key} must be a non-empty array")
        result = tuple(_string(value, f"profile.{key}[]") for value in values)
        if len(result) != len(set(result)):
            raise AssetError(f"profile.{key} contains duplicates")
        return result

    return PackageProfile(
        id=_string(raw.get("id"), "profile.id"),
        backends=strings("backends"), runtimes=strings("runtimes"),
        model_assets=strings("modelAssets"))


def validate_host(manifest: ModelAssetManifest) -> list[str]:
    failures: list[str] = []
    machine = platform.machine()
    if machine != manifest.architecture:
        failures.append(f"requires {manifest.architecture}, host is {machine}")
    if platform.system() != "Darwin":
        failures.append("model runtime requires macOS")
    return failures
