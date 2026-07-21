import json
import subprocess
import sys

from sidecar import STARTUP_ERROR_PREFIX, parser, settings_for
from asr.catalog import load_catalog


def test_catalog_tuning_drives_sidecar_without_backend_conditionals():
    args = parser().parse_args(["--backend", "parakeet-mlx"])
    spec = load_catalog("config/asr-backends.json").backend("parakeet-mlx")
    settings = settings_for(spec, args)
    assert settings.interim_every == spec.tuning.interim_every
    assert settings.commit_lag == spec.tuning.commit_lag


def test_startup_failure_is_structured_before_model_loading(tmp_path):
    missing_catalog = tmp_path / "missing.json"
    completed = subprocess.run(
        [sys.executable, "sidecar.py", "--catalog", str(missing_catalog)],
        text=True,
        capture_output=True,
        check=False,
    )
    assert completed.returncode == 1
    line = next(
        line for line in completed.stderr.splitlines()
        if line.startswith(STARTUP_ERROR_PREFIX)
    )
    payload = json.loads(line.removeprefix(STARTUP_ERROR_PREFIX))
    assert payload["type"] == "startup_error"
    assert payload["stage"] == "loading the speech model"
    assert payload["backend"] == "nemotron-mlx"
