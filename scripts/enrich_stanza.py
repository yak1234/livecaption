#!/usr/bin/env python3
r"""Batch NLP enrichment for LiveCaption's SQLite saved phrases using Stanza.

Runs lightweight CPU-only processors (`tokenize,mwt,pos,lemma` — skipping heavy
`depparse` and `ner`) one language at a time, writes structured JSON matching
Swift's `PhraseNLPAnalysis` schema back into `saved_phrases.nlp_json`, and
exits so all RAM is returned to macOS immediately.

Usage:
    python scripts/enrich_stanza.py
    python scripts/enrich_stanza.py --db ~/Library/Application\ Support/LiveCaption/captions.sqlite
    python scripts/enrich_stanza.py --all
"""

import argparse
import collections
import gc
import json
import sqlite3
import sys
from pathlib import Path

DEFAULT_DB = (
    Path.home() / "Library" / "Application Support" / "LiveCaption" / "captions.sqlite"
)

# Languages that have a Stanza MWT (multi-word token / clitic) processor.
MWT_LANGS = {"ar", "fr", "es", "de", "it", "pt", "tr", "he", "fa", "ca", "pl", "uk"}

# Map LiveCaption ISO codes to Stanza language codes where they differ.
STANZA_LANG_MAP = {
    "zh": "zh-hans",
    "zh-cn": "zh-hans",
    "zh-tw": "zh-hant",
}


def normalize_lang(raw: str) -> str:
    code = (raw or "").strip().lower().split("-")[0]
    return STANZA_LANG_MAP.get(raw.strip().lower(), STANZA_LANG_MAP.get(code, code))


def build_pipeline(stanza, lang: str):
    processors = "tokenize,mwt,pos,lemma" if lang in MWT_LANGS else "tokenize,pos,lemma"
    try:
        return stanza.Pipeline(
            lang,
            processors=processors,
            use_gpu=False,
            verbose=False,
        )
    except Exception:
        # Fallback if a language lacks MWT or lemma models in the installed Stanza build.
        return stanza.Pipeline(
            lang,
            processors="tokenize,pos,lemma",
            use_gpu=False,
            verbose=False,
        )


def extract_tokens(doc) -> list[dict]:
    tokens = []
    idx = 0
    for sentence in doc.sentences:
        for token in sentence.tokens:
            parent_text = token.text if len(token.words) > 1 else None
            for word in token.words:
                if word.upos == "PUNCT":
                    continue
                tokens.append(
                    {
                        "index": idx,
                        "text": word.text,
                        "lemma": word.lemma,
                        "pos": word.upos,
                        "parentText": parent_text,
                    }
                )
                idx += 1
    return tokens


def enrich(db_path: Path, include_all: bool = False) -> int:
    if not db_path.exists():
        print(f"Database not found: {db_path}", file=sys.stderr)
        return 1

    try:
        import stanza  # type: ignore
    except ImportError:
        print(
            "Stanza is not installed. Install it in your venv with: uv pip install stanza",
            file=sys.stderr,
        )
        return 2

    conn = sqlite3.connect(str(db_path), timeout=5.0)
    conn.execute("PRAGMA journal_mode = WAL;")
    conn.execute("PRAGMA busy_timeout = 5000;")

    where = "" if include_all else "WHERE nlp_status = 'pending'"
    rows = conn.execute(
        f"SELECT id, source_text, source_lang FROM saved_phrases {where} ORDER BY id ASC;"
    ).fetchall()

    if not rows:
        print("No pending phrases to analyze.")
        conn.close()
        return 0

    by_lang: dict[str, list[tuple[int, str, str]]] = collections.defaultdict(list)
    for row_id, source_text, source_lang in rows:
        lang = normalize_lang(source_lang)
        if not lang or lang == "und":
            lang = "en"
        by_lang[lang].append((row_id, source_text, source_lang))

    enriched_count = 0
    languages_done = 0

    for lang, items in by_lang.items():
        try:
            nlp = build_pipeline(stanza, lang)
        except Exception as exc:
            print(f"Skipping language '{lang}': {exc}", file=sys.stderr)
            continue

        languages_done += 1
        with conn:
            for row_id, source_text, _orig_lang in items:
                doc = nlp(source_text)
                payload = {
                    "engine": "stanza",
                    "language": lang,
                    "tokens": extract_tokens(doc),
                }
                conn.execute(
                    """
                    UPDATE saved_phrases
                    SET nlp_status = 'done', nlp_engine = 'stanza', nlp_json = ?
                    WHERE id = ?;
                    """,
                    (json.dumps(payload, ensure_ascii=False), row_id),
                )
                enriched_count += 1

        # Release model weights before loading the next language so peak RAM stays bounded.
        del nlp
        gc.collect()

    conn.close()
    print(f"Enriched {enriched_count} phrase(s) across {languages_done} language(s) with Stanza")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Batch-enrich LiveCaption saved phrases with Stanza")
    parser.add_argument("--db", type=Path, default=DEFAULT_DB, help="Path to captions.sqlite")
    parser.add_argument("--all", action="store_true", help="Re-analyze all saved phrases, not just pending")
    args = parser.parse_args()
    return enrich(args.db, include_all=args.all)


if __name__ == "__main__":
    raise SystemExit(main())
