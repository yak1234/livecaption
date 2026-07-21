"""Closed, auditable factory registry for reviewed ASR adapters."""

from __future__ import annotations

from collections.abc import Callable

from .backend import ASRBackend
from .catalog import BackendCatalog, BackendSpec, CatalogError

BackendFactory = Callable[[BackendSpec, str], ASRBackend]


class BackendRegistry:
    def __init__(self, catalog: BackendCatalog,
                 factories: dict[str, BackendFactory] | None = None) -> None:
        self.catalog = catalog
        self._factories = factories or default_factories()
        missing = sorted({item.adapter for item in catalog.backends} - self._factories.keys())
        if missing:
            raise CatalogError(f"unregistered backend adapters: {', '.join(missing)}")

    def create(self, backend_id: str, project_dir: str) -> ASRBackend:
        spec = self.catalog.backend(backend_id)
        backend = self._factories[spec.adapter](spec, project_dir)
        if not isinstance(backend, ASRBackend):
            raise TypeError(f"adapter {spec.adapter} does not satisfy ASRBackend")
        if backend.spec.id != spec.id:
            raise ValueError(f"adapter returned mismatched backend id: {backend.spec.id}")
        return backend


def default_factories() -> dict[str, BackendFactory]:
    # Imports are lightweight: model frameworks are imported lazily by load().
    from .backends.nemotron_mlx import NemotronMLXBackend
    from .backends.parakeet_mlx import ParakeetMLXBackend
    from .backends.qwen import QwenBackend

    return {
        "nemotron-mlx": NemotronMLXBackend,
        "parakeet-mlx": ParakeetMLXBackend,
        "qwen": QwenBackend,
    }
