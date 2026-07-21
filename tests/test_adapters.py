from types import SimpleNamespace

from asr.backends.common import normalize_aligned_result


def test_mlx_aligned_result_normalizes_for_shared_chunker():
    source = SimpleNamespace(
        text="Hello world.",
        sentences=[SimpleNamespace(
            text="Hello world.",
            tokens=[
                SimpleNamespace(text="Hello", start=0.0, end=0.3),
                SimpleNamespace(text=" world.", start=0.31, end=0.8),
            ],
        )],
    )
    result = normalize_aligned_result(source, "en-US")
    assert result.text == "Hello world."
    assert result.detected_language == "en-US"
    assert [(token.text, token.start, token.end) for token in result.tokens] == [
        ("Hello", 0.0, 0.3),
        (" world.", 0.31, 0.8),
    ]
