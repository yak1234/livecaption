"""Parakeet TDT 0.6B v3 adapter for MLX Audio."""

from __future__ import annotations

import time
from pathlib import Path

import numpy as np

from asr.catalog import BackendSpec
from asr.types import TranscriptResult

from .common import normalize_aligned_result, resolve_model_path

SAMPLE_RATE = 16_000


class ParakeetMLXBackend:
    def __init__(self, spec: BackendSpec, project_dir: str) -> None:
        self.spec = spec
        self.project_dir = Path(project_dir)
        self.model = None
        self._mx = None
        self.model_path: str | None = None

    def load(self, model_path: str | None, language: str | None) -> None:
        del language  # v3 performs automatic language detection; it cannot be forced.
        import mlx.core as mx
        from mlx_audio.stt import load

        self._mx = mx
        self.model_path = resolve_model_path(
            model_path,
            "PARAKEET_MLX_MODEL",
            self.project_dir / "experiments/mlx/parakeet-tdt-0.6b-v3-mlx",
            "mlx-community/parakeet-tdt-0.6b-v3",
        )
        print(f"[sidecar] [{self.spec.id}] loading {self.model_path} ...", flush=True)
        started = time.time()
        self.model = load(self.model_path)
        print(f"[sidecar] [{self.spec.id}] loaded in {time.time() - started:.1f}s",
              flush=True)

    def warm_up(self) -> None:
        self.transcribe(np.zeros(SAMPLE_RATE // 2, dtype=np.float32))
        print(f"[sidecar] [{self.spec.id}] warm and ready", flush=True)

    def transcribe(self, audio: np.ndarray) -> TranscriptResult:
        if self.model is None or self._mx is None:
            raise RuntimeError("Parakeet backend is not loaded")
        result = self.model.generate(self._mx.array(audio.astype(np.float32)))
        # mlx-audio currently removes Parakeet's special language token from its
        # aligned result, so detected_language remains unknown rather than guessed.
        return normalize_aligned_result(result)

    def close(self) -> None:
        self.model = None
        if self._mx is not None:
            self._mx.clear_cache()
        self._mx = None
