"""
Sentence segmentation for the live-translation pipeline.

The ASR sidecar finalizes audio segments on pauses/timeouts, which do NOT line
up with sentence boundaries. Translation quality is order-sensitive, so the
translator re-segments the running source text into real sentences using
punctuation (which the Nemotron ASR emits) before translating.

Pure-Python, no dependencies, model-agnostic: any ASR that produces punctuated
text can feed this. If a future ASR lacks punctuation, the caller still gets a
growing `trailing` fragment and can fall back to flushing it on the ASR's own
"final"/timeout.

Public API:
    split_sentences(buf) -> (complete: list[str], trailing: str)
        `complete` are finished sentences (terminal punctuation kept);
        `trailing` is the leftover in-progress fragment (no boundary yet).
"""

# Sentence-ending punctuation. CJK terminators end a sentence without needing a
# following space (CJK text is typically unspaced); ASCII ones require a space
# or end-of-text after them, which also rules out decimals and URLs for free.
_TERMINATORS = set(".?!…。？！")          # . ? ! ... CJK. CJK? CJK!
_CJK_TERMINATORS = set("。？！")               # CJK. CJK? CJK!
_CLOSERS = set("\"')]}»’”")                 # quotes/brackets after a terminator

# Lowercased tokens (dots stripped) that take a trailing period but do not end a
# sentence. Extend freely; this is the single place abbreviations live.
_ABBREV = {
    "mr", "mrs", "ms", "dr", "prof", "sr", "jr", "st", "vs", "etc", "inc",
    "ltd", "co", "corp", "e.g", "i.e", "u.s", "u.k", "a.m", "p.m", "no",
    "fig", "gen", "sen", "rep", "gov", "col", "capt", "lt", "sgt", "dept",
    "univ", "approx", "vol", "al",
}


def _word_before(buf: str, i: int) -> str:
    """The alphabetic/dotted token immediately before index i, dots trimmed
    (so "e.g." -> "e.g", "Mr" -> "Mr", "A" -> "A")."""
    j = i - 1
    chars = []
    while j >= 0 and (buf[j].isalpha() or buf[j] == "."):
        chars.append(buf[j])
        j -= 1
    return "".join(reversed(chars)).strip(".")


def _is_boundary(buf: str, i: int, j: int, k: int, n: int) -> bool:
    """Decide whether the terminator run buf[i..j] (then closers up to k) is a
    real sentence end. n is len(buf)."""
    run = buf[i:j + 1]

    # CJK terminators end a sentence on their own.
    if any(c in _CJK_TERMINATORS for c in run):
        return True

    # ASCII terminators need end-of-text or whitespace next. This also excludes
    # decimals (3.14), domains (example.com), and times (12:00.30).
    if k < n and not buf[k].isspace():
        return False

    # A lone period is the only ambiguous case (abbreviation vs. real stop).
    if run == ".":
        w = _word_before(buf, i)
        if w and w.lower() in _ABBREV:
            return False
        if len(w) == 1 and w.isupper():   # single initial, e.g. "A."
            return False
    return True


def split_sentences(buf: str):
    """Split `buf` into (complete_sentences, trailing_fragment).

    Terminal punctuation is kept on each sentence. `trailing` is whatever
    remains after the last real boundary (the still-growing sentence), stripped.
    """
    sentences = []
    start = 0
    i = 0
    n = len(buf)

    while i < n:
        if buf[i] in _TERMINATORS:
            # Absorb a run of terminators ("?!", "...") then trailing closers.
            j = i
            while j + 1 < n and buf[j + 1] in _TERMINATORS:
                j += 1
            k = j + 1
            while k < n and buf[k] in _CLOSERS:
                k += 1

            if _is_boundary(buf, i, j, k, n):
                piece = buf[start:k].strip()
                if piece:
                    sentences.append(piece)
                while k < n and buf[k].isspace():
                    k += 1
                start = k
                i = k
                continue
            i = j + 1
            continue
        i += 1

    return sentences, buf[start:].strip()


if __name__ == "__main__":
    # Self-tests (run: uv run python segmenter.py). Kept inline to avoid adding
    # a separate test script.
    cases = [
        ("Bonjour le monde. Comment allez-vous",
         ["Bonjour le monde."], "Comment allez-vous"),
        ("Hello there! How are you? I am fine.",
         ["Hello there!", "How are you?", "I am fine."], ""),
        ("Pi is about 3.14 and that is",
         [], "Pi is about 3.14 and that is"),
        ("Dr. Smith went to Washington.",
         ["Dr. Smith went to Washington."], ""),
        ("See e.g. the manual for details.",
         ["See e.g. the manual for details."], ""),
        ("Wait... what happened next",
         ["Wait..."], "what happened next"),
        ("こんにちは。元気ですか",   # CJK, no spaces
         ["こんにちは。"], "元気ですか"),
        ("Visit example.com for more",
         [], "Visit example.com for more"),
        ('She said "go now." Then she left.',
         ['She said "go now."', "Then she left."], ""),
        ("", [], ""),
    ]
    failed = 0
    for text, want_c, want_t in cases:
        got_c, got_t = split_sentences(text)
        ok = got_c == want_c and got_t == want_t
        if not ok:
            failed += 1
            print("FAIL:", repr(text))
            print("  complete:", got_c, "!=", want_c)
            print("  trailing:", repr(got_t), "!=", repr(want_t))
    print(f"{len(cases) - failed}/{len(cases)} passed")
    raise SystemExit(1 if failed else 0)
