import sys
from types import ModuleType, SimpleNamespace

import numpy as np

from asr.backends.parakeet_mlx import ParakeetMLXBackend
from asr.catalog import load_catalog


class FakeModel:
    def generate(self, audio):
        del audio
        return SimpleNamespace(
            text="Hello, world!",
            sentences=[SimpleNamespace(
                text="Hello, world!",
                tokens=[
                    SimpleNamespace(text="Hello,", start=0.0, end=0.3),
                    SimpleNamespace(text=" world!", start=0.31, end=0.7),
                ],
            )],
        )


def install_fake_mlx(monkeypatch, model, cleared):
    mlx = ModuleType("mlx")
    core = ModuleType("mlx.core")
    core.array = np.asarray
    core.clear_cache = lambda: cleared.append(True)
    mlx.core = core
    mlx_audio = ModuleType("mlx_audio")
    stt = ModuleType("mlx_audio.stt")
    stt.load = lambda path: model
    mlx_audio.stt = stt
    monkeypatch.setitem(sys.modules, "mlx", mlx)
    monkeypatch.setitem(sys.modules, "mlx.core", core)
    monkeypatch.setitem(sys.modules, "mlx_audio", mlx_audio)
    monkeypatch.setitem(sys.modules, "mlx_audio.stt", stt)


def test_parakeet_contract_punctuation_timestamps_and_cleanup(monkeypatch, tmp_path):
    model_dir = tmp_path / "model"
    model_dir.mkdir()
    cleared = []
    install_fake_mlx(monkeypatch, FakeModel(), cleared)
    spec = load_catalog("config/asr-backends.json").backend("parakeet-mlx")
    backend = ParakeetMLXBackend(spec, str(tmp_path))
    backend.load(str(model_dir), "this-must-be-ignored")
    result = backend.transcribe(np.zeros(16_000, dtype=np.float32))
    assert result.text == "Hello, world!"
    assert [(token.text, token.start, token.end) for token in result.tokens] == [
        ("Hello,", 0.0, 0.3), (" world!", 0.31, 0.7)]
    assert result.detected_language is None
    backend.close()
    assert backend.model is None
    assert cleared == [True]


def test_parakeet_declares_exact_language_scope_and_automatic_only():
    spec = load_catalog("config/asr-backends.json").backend("parakeet-mlx")
    codes = {language.code for language in spec.capabilities.supported_languages}
    assert spec.capabilities.language_selection == "automatic-only"
    assert len(codes - {"auto"}) == 25
    assert {"en", "fr", "es", "de", "ru"} <= codes
    assert "ar" not in codes
