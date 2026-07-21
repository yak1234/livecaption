"""Qwen3 ASR development adapter."""

from __future__ import annotations

import os
import time
from pathlib import Path

import numpy as np

from asr.catalog import BackendSpec
from asr.types import TranscriptResult

from .common import resolve_model_path

SAMPLE_RATE = 16_000


class QwenBackend:
    def __init__(self, spec: BackendSpec, project_dir: str) -> None:
        self.spec = spec
        self.project_dir = Path(project_dir)
        self.model = None
        self.language: str | None = None

    def load(self, model_path: str | None, language: str | None) -> None:
        os.environ.setdefault("PYTORCH_ENABLE_MPS_FALLBACK", "1")
        import torch
        from qwen_asr import Qwen3ASRModel

        self.language = language
        path = resolve_model_path(
            model_path,
            "QWEN_ASR_MODEL",
            self.project_dir / "models/Qwen3-ASR-0.6B",
            "Qwen/Qwen3-ASR-0.6B",
        )
        print(f"[sidecar] [{self.spec.id}] loading {path} ...", flush=True)
        started = time.time()
        self.model = Qwen3ASRModel.from_pretrained(
            path, dtype=torch.bfloat16, device_map="mps", max_new_tokens=256)
        print(f"[sidecar] [{self.spec.id}] loaded in {time.time() - started:.1f}s",
              flush=True)

    def warm_up(self) -> None:
        self.transcribe(np.zeros(SAMPLE_RATE // 2, dtype=np.float32))
        print(f"[sidecar] [{self.spec.id}] warm and ready", flush=True)

    def transcribe(self, audio: np.ndarray) -> TranscriptResult:
        if self.model is None:
            raise RuntimeError("Qwen backend is not loaded")
        result = self.model.transcribe(
            audio=(audio, SAMPLE_RATE), language=self.language)[0]
        return TranscriptResult(
            text=result.text.strip(), detected_language=result.language, sentences=())

    def close(self) -> None:
        self.model = None
