"""
Language-code mapping for the translation pipeline.

The ASR backend reports a language tag (Nemotron uses BCP-47-ish locales like
"fr-FR", or "auto"); NLLB wants FLORES-200 codes like "fra_Latn". This module is
the single source of truth for that conversion, kept separate from any model so
a new ASR or MT engine can reuse or extend it.

Public API:
    to_flores(tag) -> str | None
        FLORES code for an ASR language tag. None means "unknown / auto" -> the
        caller should detect the source language from the text instead.
    TARGET_CHOICES -> list[(display_name, flores_code)]
        Canonical target-language list for settings UIs.
"""

# Primary language subtag -> FLORES-200 code. Covers the common subset of the
# Nemotron locale set; extend as needed. Script variants are handled in
# to_flores() before this lookup.
_PRIMARY_TO_FLORES = {
    "en": "eng_Latn", "fr": "fra_Latn", "de": "deu_Latn", "es": "spa_Latn",
    "it": "ita_Latn", "pt": "por_Latn", "nl": "nld_Latn", "ru": "rus_Cyrl",
    "pl": "pol_Latn", "uk": "ukr_Cyrl", "cs": "ces_Latn", "sv": "swe_Latn",
    "da": "dan_Latn", "fi": "fin_Latn", "tr": "tur_Latn", "el": "ell_Grek",
    "ar": "arb_Arab", "he": "heb_Hebr", "hi": "hin_Deva", "ja": "jpn_Jpan",
    "ko": "kor_Hang", "vi": "vie_Latn", "id": "ind_Latn", "th": "tha_Thai",
    "ro": "ron_Latn", "hu": "hun_Latn", "bg": "bul_Cyrl", "hr": "hrv_Latn",
    "sk": "slk_Latn", "sl": "slv_Latn", "ca": "cat_Latn", "et": "est_Latn",
    "lv": "lvs_Latn", "lt": "lit_Latn", "fa": "pes_Arab", "ms": "zsm_Latn",
    "ta": "tam_Taml",
}

# Target languages offered in settings, in display order. Keep in sync with the
# Swift settings popup.
TARGET_CHOICES = [
    ("English", "eng_Latn"),
    ("Spanish", "spa_Latn"),
    ("French", "fra_Latn"),
    ("German", "deu_Latn"),
    ("Italian", "ita_Latn"),
    ("Portuguese", "por_Latn"),
    ("Chinese (Simplified)", "zho_Hans"),
    ("Japanese", "jpn_Jpan"),
    ("Korean", "kor_Hang"),
    ("Russian", "rus_Cyrl"),
    ("Arabic", "arb_Arab"),
    ("Hindi", "hin_Deva"),
]


def detect_to_flores(text) -> str | None:
    """Best-effort source-language detection from text, mapped to a FLORES code.
    Used only when the ASR tag is "auto"/unknown. Lazily imports the detector so
    it stays swappable (langdetect today; fasttext/lingua are drop-in later)."""
    if not text or not text.strip():
        return None
    try:
        from langdetect import detect, DetectorFactory
        DetectorFactory.seed = 0
        return to_flores(detect(text))
    except Exception:
        return None


def to_flores(tag) -> str | None:
    """Map an ASR language tag (e.g. "fr-FR", "zh-TW", "auto") to a FLORES code.
    Returns None for empty/"auto"/unknown tags, signalling text-based detection."""
    if not tag:
        return None
    t = str(tag).strip().lower().replace("_", "-")
    if t in ("auto", "und", "unknown", ""):
        return None

    primary = t.split("-", 1)[0]

    # Script-sensitive special cases before the primary lookup.
    if primary == "zh":
        return "zho_Hant" if ("hant" in t or t.endswith("-tw") or t.endswith("-hk")) else "zho_Hans"
    if primary in ("nb", "nn", "no"):
        return "nob_Latn"
    if primary == "pt":
        return "por_Latn"

    return _PRIMARY_TO_FLORES.get(primary)


if __name__ == "__main__":
    # Self-tests (run: uv run python langmap.py).
    cases = [
        ("fr-FR", "fra_Latn"), ("fr", "fra_Latn"), ("en-US", "eng_Latn"),
        ("de-DE", "deu_Latn"), ("zh-CN", "zho_Hans"), ("zh-TW", "zho_Hant"),
        ("nb-NO", "nob_Latn"), ("auto", None), ("", None), (None, None),
        ("xx-YY", None), ("ja", "jpn_Jpan"),
    ]
    failed = 0
    for tag, want in cases:
        got = to_flores(tag)
        if got != want:
            failed += 1
            print(f"FAIL: to_flores({tag!r}) = {got!r} != {want!r}")
    assert all(code for _, code in TARGET_CHOICES), "empty target code"
    print(f"{len(cases) - failed}/{len(cases)} passed")
    raise SystemExit(1 if failed else 0)
