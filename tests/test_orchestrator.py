from asr.orchestrator import split_chunks, trailing_silence
from tests.fixtures.synthetic_audio import silence, tone


def test_synthetic_audio_fixture_is_deterministic_and_detectable():
    trailing, has_speech = trailing_silence(tone(), 0.012)
    assert has_speech
    assert trailing == 0
    trailing, has_speech = trailing_silence(silence(), 0.012)
    assert not has_speech
    assert trailing > 0


def test_split_chunks_preserves_existing_strong_boundary_behavior():
    tokens = [
        ("Hello", 0.0, 0.4),
        (" world.", 0.4, 1.0),
        (" Next", 1.1, 1.5),
        (" thought", 1.5, 2.0),
    ]
    chunks, pending = split_chunks(tokens, False, 2.0, 4.0, 0.3, 1.6)
    assert chunks == [("Hello world.", 0.0, 1.0)]
    assert pending == "Next thought"


def test_finalize_commits_remaining_tokens():
    tokens = [("A", 0.0, 0.2), (" sentence", 0.2, 0.8)]
    chunks, pending = split_chunks(tokens, True, 2.0, 4.0, 0.3, 0.0)
    assert chunks == [("A sentence", 0.0, 0.8)]
    assert pending == ""
