"""Dataset plugins.

A dataset config may name a plugin with ``"custom": "<module>"``. A plugin is a module in
this package that may define:

``row_hook(record: dict, row_no: int, hmac_key: bytes | None) -> list[(column, error_code, message)]``
    Called after the generic column processing of a *valid* row. It may derive / modify
    values in ``record`` (in place) and return extra row errors.

``post_publish(ctx, batch_id, publish_result) -> None``
    Called after a successful publish, e.g. to refresh an aggregate table.

Only add a plugin when configuration cannot express the rule.
"""
from __future__ import annotations

import importlib
from types import ModuleType
from typing import Optional

from ..exceptions import ConfigError


def load_plugin(name: Optional[str]) -> Optional[ModuleType]:
    if not name:
        return None
    try:
        return importlib.import_module(f"{__name__}.{name}")
    except ModuleNotFoundError as exc:
        raise ConfigError(f"custom plugin '{name}' not found") from exc
