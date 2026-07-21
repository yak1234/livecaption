import pytest

from asr.types import Sentence, Token, TranscriptResult


def test_normalized_result_is_immutable_and_flattens_tokens():
    first = Token("Hello", 0.0, 0.3)
    second = Token(" world.", 0.31, 0.8)
    result = TranscriptResult(
        "Hello world.", "en",
        (Sentence("Hello world.", (first, second)),),
    )
    assert result.tokens == (first, second)
    with pytest.raises(AttributeError):
        result.text = "changed"


@pytest.mark.parametrize("start,end", [(-0.1, 0.2), (0.3, 0.2), (float("nan"), 1.0)])
def test_token_rejects_invalid_timestamps(start, end):
    with pytest.raises(ValueError):
        Token("bad", start, end)


def test_sentence_rejects_out_of_order_tokens():
    with pytest.raises(ValueError):
        Sentence("bad", (Token("late", 1.0, 1.1), Token("early", 0.1, 0.2)))


def test_backend_without_timestamps_has_empty_sentences():
    result = TranscriptResult("whole window", "en")
    assert result.tokens == ()
