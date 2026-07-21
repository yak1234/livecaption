"""CC0-1.0 synthetic audio fixtures; no third-party recording is redistributed."""

import numpy as np

SAMPLE_RATE = 16_000
FIXTURE_LICENSE = "CC0-1.0"


def tone(seconds: float = 0.5, frequency: float = 440.0) -> np.ndarray:
    timeline = np.arange(int(SAMPLE_RATE * seconds), dtype=np.float32) / SAMPLE_RATE
    return (0.1 * np.sin(2 * np.pi * frequency * timeline)).astype(np.float32)


def silence(seconds: float = 0.5) -> np.ndarray:
    return np.zeros(int(SAMPLE_RATE * seconds), dtype=np.float32)
