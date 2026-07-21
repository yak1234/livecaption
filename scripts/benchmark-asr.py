#!/usr/bin/env python3
"""Benchmark installed ASR backends on deterministic macOS system-voice fixtures."""

from __future__ import annotations

import argparse
import json
import os
import resource
import subprocess
import sys
import tempfile
import time
import unicodedata
import wave
from pathlib import Path

import numpy as np

PROJECT_ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(PROJECT_ROOT))

from asr.catalog import load_catalog  # noqa: E402
from asr.registry import BackendRegistry  # noqa: E402

FIXTURES = {
    "en": ("Samantha", "Live captions should appear quickly and remain stable."),
    "fr": ("Thomas", "Les sous-titres doivent apparaître rapidement et rester stables."),
    "es": ("Paulina", "Los subtítulos deben aparecer rápidamente y permanecer estables."),
    "de": ("Anna", "Live-Untertitel sollten schnell erscheinen und stabil bleiben."),
    "ru": ("Milena", "Субтитры должны появляться быстро и оставаться стабильными."),
}


def normalize_words(text: str) -> list[str]:
    normalized = unicodedata.normalize("NFKC", text).lower()
    return ["".join(ch for ch in word if ch.isalnum())
            for word in normalized.split() if any(ch.isalnum() for ch in word)]


def edit_distance(left: list[str], right: list[str]) -> int:
    previous = list(range(len(right) + 1))
    for index, source in enumerate(left, 1):
        current = [index]
        for other_index, target in enumerate(right, 1):
            current.append(min(
                current[-1] + 1, previous[other_index] + 1,
                previous[other_index - 1] + (source != target)))
        previous = current
    return previous[-1]


def synthesize_fixtures(directory: Path) -> dict[str, Path]:
    generated: dict[str, Path] = {}
    for code, (voice, text) in FIXTURES.items():
        aiff = directory / f"{code}.aiff"
        wav = directory / f"{code}.wav"
        subprocess.run(["say", "-v", voice, "-o", str(aiff), text], check=True)
        subprocess.run([
            "afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1",
            str(aiff), str(wav),
        ], check=True)
        generated[code] = wav
    return generated


def read_wav(path: Path) -> np.ndarray:
    with wave.open(str(path), "rb") as handle:
        assert handle.getframerate() == 16_000 and handle.getnchannels() == 1
        return np.frombuffer(handle.readframes(handle.getnframes()), dtype="<i2").astype(
            np.float32) / 32768.0


def benchmark_worker(backend_id: str, fixture_dir: Path) -> dict[str, object]:
    catalog = load_catalog(PROJECT_ROOT / "config/asr-backends.json")
    spec = catalog.backend(backend_id)
    backend = BackendRegistry(catalog).create(backend_id, str(PROJECT_ROOT))
    load_started = time.perf_counter()
    backend.load(None, None)
    load_seconds = time.perf_counter() - load_started
    warm_started = time.perf_counter()
    backend.warm_up()
    warm_seconds = time.perf_counter() - warm_started
    cases = []
    try:
        for code, (_, reference) in FIXTURES.items():
            audio = read_wav(fixture_dir / f"{code}.wav")
            duration = len(audio) / 16_000
            started = time.perf_counter()
            first = backend.transcribe(audio)
            elapsed = time.perf_counter() - started
            second = backend.transcribe(audio)
            partial_texts = [
                backend.transcribe(audio[:int(len(audio) * fraction)]).text
                for fraction in (0.5, 0.75)
            ]
            first_tokens = [(token.text, token.start, token.end) for token in first.tokens]
            second_tokens = [(token.text, token.start, token.end) for token in second.tokens]
            stable = first_tokens == second_tokens
            reference_words = normalize_words(reference)
            hypothesis_words = normalize_words(first.text)
            caption_revision_edits = sum(
                edit_distance(
                    normalize_words(partial),
                    hypothesis_words[:len(normalize_words(partial))])
                for partial in partial_texts)
            cases.append({
                "language": code,
                "reference": reference,
                "transcript": first.text,
                "durationSeconds": round(duration, 4),
                "inferenceSeconds": round(elapsed, 4),
                "realTimeFactor": round(elapsed / duration, 4),
                "wordErrorRate": round(
                    edit_distance(reference_words, hypothesis_words) / max(1, len(reference_words)), 4),
                "tokenCount": len(first.tokens),
                "timestampsOrdered": all(
                    token.start <= token.end and
                    (index == 0 or first.tokens[index - 1].start <= token.start)
                    for index, token in enumerate(first.tokens)),
                "repeatTimestampsStable": stable,
                "tokenTimestamps": [
                    [round(token.start, 4), round(token.end, 4)] for token in first.tokens],
                "partialTranscripts": partial_texts,
                "captionRevisionEdits": caption_revision_edits,
            })
    finally:
        backend.close()
    peak_rss = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
    return {
        "backend": backend_id,
        "loadSeconds": round(load_seconds, 4),
        "warmupSeconds": round(warm_seconds, 4),
        "peakRSSBytes": peak_rss,
        "configuredInterimEverySeconds": spec.tuning.interim_every,
        "cases": cases,
        "meanRealTimeFactor": round(sum(case["realTimeFactor"] for case in cases) / len(cases), 4),
        "meanWordErrorRate": round(sum(case["wordErrorRate"] for case in cases) / len(cases), 4),
    }


def parent_run(output: Path, candidate: Path | None = None) -> None:
    python = PROJECT_ROOT / "experiments/mlx/.venv/bin/python"
    with tempfile.TemporaryDirectory(prefix="livecaption-benchmark-") as temporary:
        fixture_dir = Path(temporary)
        synthesize_fixtures(fixture_dir)
        results = []
        for backend in ("nemotron-mlx", "parakeet-mlx"):
            completed = subprocess.run([
                str(python), str(Path(__file__).resolve()), "--worker", backend,
                "--fixtures", str(fixture_dir),
            ], check=True, text=True, capture_output=True)
            results.append(json.loads(completed.stdout.split("LIVECAPTION_BENCHMARK ")[-1]))
        if candidate is not None:
            environment = dict(os.environ)
            environment["PARAKEET_MLX_MODEL"] = str(candidate)
            completed = subprocess.run([
                str(python), str(Path(__file__).resolve()), "--worker", "parakeet-mlx",
                "--fixtures", str(fixture_dir),
            ], check=True, text=True, capture_output=True, env=environment)
            candidate_result = json.loads(
                completed.stdout.split("LIVECAPTION_BENCHMARK ")[-1])
            candidate_result["backend"] = "parakeet-mlx-8bit-candidate"
            results.append(candidate_result)
    report = {
        "schemaVersion": 1,
        "generatedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "hardware": {
            "machine": os.uname().machine,
            "macOS": platform_version(),
            "processor": subprocess.run(
                ["sysctl", "-n", "machdep.cpu.brand_string"], text=True,
                capture_output=True, check=False).stdout.strip(),
        },
        "fixture": {
            "source": "macOS system voices generated locally with say",
            "languages": list(FIXTURES),
            "sampleRate": 16_000,
        },
        "results": results,
    }
    output.write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n")
    print(json.dumps(report, indent=2, ensure_ascii=False))


def platform_version() -> str:
    return subprocess.run(
        ["sw_vers", "-productVersion"], text=True,
        capture_output=True, check=False).stdout.strip()


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", type=Path)
    parser.add_argument("--worker", choices=("nemotron-mlx", "parakeet-mlx"))
    parser.add_argument("--fixtures", type=Path)
    parser.add_argument("--candidate", type=Path)
    args = parser.parse_args()
    if args.worker:
        result = benchmark_worker(args.worker, args.fixtures)
        print("LIVECAPTION_BENCHMARK " + json.dumps(result, ensure_ascii=False))
    else:
        if args.output is None:
            parser.error("--output is required")
        parent_run(args.output, args.candidate)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
