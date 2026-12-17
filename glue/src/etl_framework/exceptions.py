"""Exception hierarchy.

Error classes carry an ``error_code`` that is stored in etl_batch_history and used by
operators to decide whether a rerun can help (``retryable``).
"""
from __future__ import annotations


class EtlError(Exception):
    error_code = "ETL_ERROR"
    retryable = False

    def __init__(self, message: str, *, details: dict | None = None):
        # The code prefix reaches the Glue ErrorMessage, so Step Functions can branch on it
        # (e.g. retry LOCK_NOT_ACQUIRED) with a StringMatches "*[LOCK_NOT_ACQUIRED]*".
        super().__init__(f"[{self.error_code}] {message}")
        self.details = details or {}


class ConfigError(EtlError):
    """Dataset configuration is invalid. Fix the config, then rerun."""

    error_code = "CONFIG_ERROR"


class InputContractError(EtlError):
    """The input file breaks the agreed contract (name, encoding, column count, empty)."""

    error_code = "INPUT_CONTRACT_ERROR"


class DataQualityError(EtlError):
    """Too many invalid rows, duplicate keys or reconciliation mismatch."""

    error_code = "DATA_QUALITY_ERROR"


class UnsafeArchiveError(InputContractError):
    """ZIP archive failed a safety check (path traversal, zip bomb, ...)."""

    error_code = "UNSAFE_ARCHIVE"


class LockNotAcquiredError(EtlError):
    """Another run holds the dataset lease. Step Functions retries this case."""

    error_code = "LOCK_NOT_ACQUIRED"
    retryable = True


class DatabaseError(EtlError):
    """Connection or SQL failure. Transient failures are retried in the client first."""

    error_code = "DATABASE_ERROR"
    retryable = True
