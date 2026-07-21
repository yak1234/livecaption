#!/usr/bin/env python3
"""Validate packaging profiles, produce filtered catalogs, and emit build reports."""

from __future__ import annotations

import argparse
import json
import platform
import sys
from pathlib import Path

PROJECT_ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(PROJECT_ROOT))

from asr.assets import (  # noqa: E402
    AssetError,
    load_manifests,
    load_profile,
    validate_host,
    verify_asset,
)
from asr.catalog import load_catalog  # noqa: E402


def validate_profile(project: Path, profile_id: str) -> dict[str, object]:
    profile = load_profile(project / f"models/profiles/{profile_id}.json")
    if profile.id != profile_id:
        raise AssetError(f"profile ID {profile.id} does not match file name {profile_id}")
    catalog = load_catalog(project / "config/asr-backends.json")
    manifests = load_manifests(project / "models/manifests")
    backends = []
    expected_assets: set[str] = set()
    for backend_id in profile.backends:
        backend = catalog.backend(backend_id)
        if backend.runtime.environment not in profile.runtimes:
            raise AssetError(
                f"backend {backend_id} requires undeclared runtime {backend.runtime.environment}")
        if backend.model_asset not in profile.model_assets:
            raise AssetError(
                f"backend {backend_id} requires undeclared model {backend.model_asset}")
        expected_assets.add(backend.model_asset)
        runtime = project / backend.runtime.python
        if not runtime.is_file() or not runtime.stat().st_mode & 0o111:
            raise AssetError(f"runtime is missing or not executable: {runtime}")
        backends.append(backend)
    if expected_assets != set(profile.model_assets):
        extras = sorted(set(profile.model_assets) - expected_assets)
        raise AssetError(f"profile contains model assets unused by its backends: {extras}")

    assets = []
    for asset_id in profile.model_assets:
        try:
            manifest = manifests[asset_id]
        except KeyError as exc:
            raise AssetError(f"profile references missing model manifest: {asset_id}") from exc
        host_failures = validate_host(manifest)
        if host_failures:
            raise AssetError(f"{asset_id}: " + "; ".join(host_failures))
        failures = verify_asset(manifest, project)
        if failures:
            raise AssetError(f"{asset_id}: " + "; ".join(failures))
        for notice in manifest.notices:
            if not (project / notice).is_file():
                raise AssetError(f"{asset_id}: required notice is missing: {notice}")
        assets.append(manifest)

    raw_catalog = json.loads((project / "config/asr-backends.json").read_text())
    raw_catalog["backends"] = [
        raw for raw in raw_catalog["backends"] if raw["id"] in profile.backends]
    return {
        "profile": profile,
        "catalog": catalog,
        "filteredCatalog": raw_catalog,
        "backends": backends,
        "assets": assets,
    }


def prepare(project: Path, profile_id: str, output: Path) -> None:
    validated = validate_profile(project, profile_id)
    output.mkdir(parents=True, exist_ok=True)
    (output / "asr-backends.json").write_text(
        json.dumps(validated["filteredCatalog"], indent=2) + "\n", encoding="utf-8")
    plan = {
        "profile": profile_id,
        "catalogSchemaVersion": validated["catalog"].schema_version,
        "contractVersion": validated["catalog"].contract_version,
        "backends": [backend.id for backend in validated["backends"]],
        "assets": [{
            "id": asset.asset_id,
            "repository": asset.repository,
            "revision": asset.revision,
            "localPath": asset.local_path,
            "manifest": f"models/manifests/{asset.asset_id}.json",
            "notices": list(asset.notices),
            "license": asset.license_identifier,
            "bytes": asset.total_bytes,
        } for asset in validated["assets"]],
    }
    (output / "package-plan.json").write_text(
        json.dumps(plan, indent=2, sort_keys=True) + "\n", encoding="utf-8")


def directory_size(path: Path) -> int:
    return sum(item.stat().st_size for item in path.rglob("*") if item.is_file())


def report(project: Path, profile_id: str, app: Path, output: Path) -> None:
    validated = validate_profile(project, profile_id)
    if not app.is_dir():
        raise AssetError(f"packaged application is missing: {app}")
    runtime = app / "Contents/Resources/livecaption"
    catalog = load_catalog(runtime / "config/asr-backends.json")
    if tuple(backend.id for backend in catalog.backends) != validated["profile"].backends:
        raise AssetError("packaged catalog does not match the selected profile")
    declared_paths = {asset.local_path for asset in validated["assets"]}
    model_roots = (runtime / "models", runtime / "experiments/mlx")
    detected = set()
    for root in model_roots:
        if root.is_dir():
            for candidate in root.iterdir():
                if candidate.is_dir() and candidate.name not in (".venv", "manifests"):
                    detected.add(str(candidate.relative_to(runtime)))
    unexpected = sorted(detected - declared_paths)
    if unexpected:
        raise AssetError(f"package contains undeclared model directories: {unexpected}")
    result = {
        "profile": profile_id,
        "hostArchitecture": platform.machine(),
        "minimumMacOS": "14.0",
        "catalogSchemaVersion": catalog.schema_version,
        "contractVersion": catalog.contract_version,
        "applicationBytes": directory_size(app),
        "backends": [backend.id for backend in catalog.backends],
        "models": [{
            "assetID": asset.asset_id,
            "repository": asset.repository,
            "revision": asset.revision,
            "license": asset.license_identifier,
            "declaredBytes": asset.total_bytes,
            "files": [{
                "path": item.path, "bytes": item.bytes, "sha256": item.sha256,
            } for item in asset.files],
        } for asset in validated["assets"]],
    }
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(result, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    print(json.dumps(result, indent=2, sort_keys=True))


def main() -> int:
    parser = argparse.ArgumentParser()
    subparsers = parser.add_subparsers(dest="command", required=True)
    prepare_parser = subparsers.add_parser("prepare")
    prepare_parser.add_argument("--profile", required=True)
    prepare_parser.add_argument("--output", required=True)
    report_parser = subparsers.add_parser("report")
    report_parser.add_argument("--profile", required=True)
    report_parser.add_argument("--app", required=True)
    report_parser.add_argument("--output", required=True)
    args = parser.parse_args()
    try:
        if args.command == "prepare":
            prepare(PROJECT_ROOT, args.profile, Path(args.output))
        else:
            report(PROJECT_ROOT, args.profile, Path(args.app), Path(args.output))
    except (AssetError, OSError, KeyError, ValueError) as exc:
        parser.error(str(exc))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
