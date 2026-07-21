"""Nemotron 3.5 streaming ASR adapter for MLX Audio."""

from __future__ import annotations

import time
from pathlib import Path

import numpy as np

from asr.catalog import BackendSpec
from asr.types import TranscriptResult

from .common import normalize_aligned_result, resolve_model_path

SAMPLE_RATE = 16_000


class NemotronMLXBackend:
    def __init__(self, spec: BackendSpec, project_dir: str) -> None:
        self.spec = spec
        self.project_dir = Path(project_dir)
        self.model = None
        self._mx = None
        self.language = "auto"
        self.model_path: str | None = None

    def load(self, model_path: str | None, language: str | None) -> None:
        import mlx.core as mx
        from mlx_audio.stt import load

        self._mx = mx
        self.language = language or "auto"
        self.model_path = resolve_model_path(
            model_path,
            "NEMOTRON_MLX_MODEL",
            self.project_dir / "experiments/mlx/nemotron-mlx-8bit",
            "mlx-community/nemotron-3.5-asr-streaming-0.6b-8bit",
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
            raise RuntimeError("Nemotron backend is not loaded")
        result = self.model.generate(
            self._mx.array(audio.astype(np.float32)), language=self.language)
        return normalize_aligned_result(result, detected_language=self.language)

    def close(self) -> None:
        self.model = None
        if self._mx is not None:
            self._mx.clear_cache()
        self._mx = None
