# OpenSpec verification matrix: pluggable-asr-backends

## Backend registry and application behavior

| Scenario | Evidence |
|---|---|
| Register a conforming backend | `tests/test_catalog_registry.py::test_registry_constructs_conforming_backend` |
| Reject an incompatible backend | Registry/catalog rejection tests in `tests/test_catalog_registry.py` |
| Timestamped backend result | Adapter normalization and Parakeet contract tests |
| Backend without timestamps | `tests/test_orchestrator.py` whole-window fallback coverage |
| Populate settings from the catalog | Swift catalog decode and capability state tests; hardcoded ASR tuples removed |
| Invalid catalog | Python rejection tests and Swift unsupported-schema test |
| Select Parakeet | Swift automatic-only test and disabled language selector state |
| Restore an incompatible saved language | Swift deterministic normalization test |
| Successful switch | Swift `successfulSwitchCommitsOnlyAtReady` test |
| Target backend fails to start | Swift rollback-once and rollback-terminal tests |
| Registered backend exits during startup | Structured sidecar failure test plus generation-scoped Swift termination handler |
| Transcribe with Parakeet | Installed-model smoke test and offline packaged readiness smoke |
| Unsupported language | Exact 25-language Parakeet scope test (`ar` rejected) and capability-driven UI |
| Add a future backend | Fake backend contract/registry tests and README authoring workflow |

## Model distribution and packaging

| Scenario | Evidence |
|---|---|
| Acquire a pinned model | `scripts/model-assets.py acquire`; all three installed manifests verify |
| Upstream content changes | Size/checksum failure tests and staging-before-atomic-activation implementation |
| Build Nemotron-only distribution | `dist/nemotron-only/package-report.json` |
| Build multi-backend distribution | `dist/multi-asr/package-report.json` |
| Launch offline | `scripts/smoke-package.py` passed with Hub and Transformers offline for all packaged backends |
| Bundled asset missing | Python verification tests, Swift unavailable-state test, and packaged no-fallback guard |
| Optional Parakeet is not installed | Swift missing-asset availability test with installation guidance |
| Bundle Parakeet | Multi-ASR report plus bundled CC BY 4.0 and conversion notice |
| Clean package validation | Both package reports, exact filtered catalogs, model hashes, and successful strict code-sign verification |
| Incomplete package | Profile/parser rejection tests and fail-closed package validator |

## Remaining external acceptance

The artifacts and all automated scenarios are verified locally on Apple Silicon.
Final acceptance still requires copying the generated multi-ASR DMG to a
different clean Apple Silicon Mac, approving the ad-hoc app under the owning
organization's policy, granting Screen Recording access, exercising an actual
Settings backend switch, and recording the result. This is intentionally not
claimed by the same-machine offline package smoke test.
