# Parakeet shipping artifact decision

The `multi-asr` profile selects
`animaslabs/parakeet-tdt-0.6b-v3-mlx-8bit` at immutable revision
`18498133db8b4c8753bf98b3c5b6639b2a791be3`.

The Hugging Face search identified two current 8-bit MLX repositories. The
`littoralai` repository states that it is a byte-for-byte re-host of the
`animaslabs` conversion. LiveCaption therefore evaluates and pins the original
conversion rather than adding an equivalent duplicate provenance hop.

On an Apple M3 Max, the selected artifact matched the FP reference transcript
on all deterministic English, French, Spanish, German, and Russian fixtures.
It retained ordered and repeat-stable timestamps, with a maximum timestamp
shift of 0.08 seconds. Mean real-time factor improved from 0.0189 to 0.0115,
and peak RSS fell from 2.64 GB to 1.04 GB. Caption revision edits were unchanged
at four across all partial-window trials. These results satisfy every threshold
in `config/asr-release-thresholds.json`.

The checked-in reference manifest remains available for reproducibility and
future comparisons, but only the validated 8-bit artifact is enabled in the
`multi-asr` profile. The benchmark uses deterministic macOS system voices and
is an integration and regression gate, not a comprehensive human-speech
accuracy evaluation.
