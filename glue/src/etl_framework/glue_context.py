"""Job arguments shared by the Python Shell and Spark entry points.

Glue passes arguments as ``--KEY value`` pairs in ``sys.argv``. A small tolerant parser is
used instead of ``getResolvedOptions`` so that optional arguments are really optional and
the same code runs locally (``python src/jobs/python_shell_ingest.py --DATASET ...``).
"""
from __future__ import annotations

from dataclasses import dataclass
from datetime import date
from typing import Dict, List, Optional

from .exceptions import ConfigError

_NONE = {"", "none", "null", "-"}


def parse_argv(argv: List[str]) -> Dict[str, str]:
    args: Dict[str, str] = {}
    i = 0
    while i < len(argv):
        token = argv[i]
        if token.startswith("--"):
            key = token[2:].upper().replace("-", "_")
            if "=" in key:
                key, value = token[2:].split("=", 1)
                args[key.upper().replace("-", "_")] = value
            elif i + 1 < len(argv) and not argv[i + 1].startswith("--"):
                args[key] = argv[i + 1]
                i += 1
            else:
                args[key] = "true"
        i += 1
    return args


def _opt(args: Dict[str, str], key: str) -> Optional[str]:
    v = args.get(key)
    return None if v is None or v.strip().lower() in _NONE else v.strip()


@dataclass(frozen=True)
class JobArgs:
    dataset: str
    config_uri: str              # s3://<etl-bucket>/config/datasets/ or a local directory
    data_bucket: str
    secret_id: Optional[str]
    hmac_secret_id: Optional[str]
    tidb_ca_uri: Optional[str]
    s3_key: Optional[str]
    s3_version_id: Optional[str]
    trigger: str
    run_date: Optional[date]
    force_rerun: bool
    execution_id: str
    job_name: str
    job_run_id: str
    lock_ttl_minutes: int
    max_files: int
    tls: bool

    @classmethod
    def from_argv(cls, argv: List[str]) -> "JobArgs":
        a = parse_argv(argv)
        missing = [k for k in ("DATASET", "CONFIG_URI", "DATA_BUCKET") if not _opt(a, k)]
        if missing:
            raise ConfigError(f"missing job arguments: {missing}")
        run_date = _opt(a, "RUN_DATE")
        try:
            parsed_date = date.fromisoformat(run_date) if run_date else None
        except ValueError as exc:
            raise ConfigError(f"RUN_DATE must be YYYY-MM-DD: {run_date}") from exc
        s3_key = _opt(a, "S3_KEY")
        trigger = (_opt(a, "TRIGGER") or ("event" if s3_key else "schedule")).lower()
        if trigger not in ("event", "schedule", "manual"):
            raise ConfigError(f"unknown TRIGGER {trigger}")
        return cls(
            dataset=a["DATASET"].strip(),
            config_uri=a["CONFIG_URI"].strip(),
            data_bucket=a["DATA_BUCKET"].strip(),
            secret_id=_opt(a, "SECRET_ID"),
            hmac_secret_id=_opt(a, "HMAC_SECRET_ID"),
            tidb_ca_uri=_opt(a, "TIDB_CA_URI"),
            s3_key=s3_key,
            s3_version_id=_opt(a, "S3_VERSION_ID"),
            trigger=trigger,
            run_date=parsed_date,
            force_rerun=(_opt(a, "FORCE_RERUN") or "false").lower() in ("true", "1", "yes"),
            execution_id=_opt(a, "SFN_EXECUTION_ID") or "manual",
            job_name=_opt(a, "JOB_NAME") or "local",
            job_run_id=_opt(a, "JOB_RUN_ID") or "local-run",
            lock_ttl_minutes=int(_opt(a, "LOCK_TTL_MINUTES") or 120),
            max_files=int(_opt(a, "MAX_FILES") or 200),
            tls=(_opt(a, "TIDB_TLS") or "true").lower() != "false",
        )
