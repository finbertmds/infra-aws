"""Dataset configuration: loading and validation.

A dataset config is a JSON document (see ``src/config/datasets/*.json`` and
``src/config/dataset.schema.json``). It is validated here without third-party libraries so
the same check runs in Glue Python Shell, Glue Spark, unit tests and CI.
"""
from __future__ import annotations

import json
import re
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Dict, List, Optional

from .exceptions import ConfigError

IDENTIFIER = re.compile(r"^[a-z][a-z0-9_]{0,62}$")

LOAD_MODES = ("APPEND", "UPSERT", "FULL_REFRESH", "SNAPSHOT")
FORMATS = ("delimited", "fixed_width", "parquet")
COMPRESSIONS = ("none", "zip", "auto")   # auto: *.zip files are archives
ENCODINGS = ("utf-8", "utf-8-sig", "cp932", "shift_jis", "ascii")
TYPES = ("string", "int", "decimal", "date", "timestamp")
RUNTIMES = ("python_shell", "spark")
TRIGGERS = ("event", "schedule", "manual")
TRANSFORM_OPS = (
    "trim", "ltrim", "rtrim", "upper", "lower", "lpad", "rpad", "substring",
    "null_if", "map", "regex_replace", "hmac_sha256", "date_trunc_month",
)
#: Columns added by the framework to every target / staging table.
METADATA_COLUMNS = (
    "batch_id", "run_id", "source_file_name", "source_s3_key", "source_version_id",
    "processing_date_time",
)


@dataclass(frozen=True)
class ZipLimits:
    max_entries: int = 20
    max_entry_bytes: int = 2 * 1024 ** 3
    max_total_bytes: int = 4 * 1024 ** 3
    max_ratio: int = 200
    allowed_extensions: tuple = (".csv", ".tsv", ".txt")


@dataclass(frozen=True)
class SourceConfig:
    prefix: str
    file_pattern: str
    format: str = "delimited"
    compression: str = "none"
    encoding: str = "utf-8"
    delimiter: str = ","
    quotechar: str = '"'
    header: bool = False
    expected_columns: Optional[int] = None
    record_length: Optional[int] = None
    null_values: tuple = ("",)
    source_ts_format: Optional[str] = None
    zip: ZipLimits = field(default_factory=ZipLimits)

    @property
    def file_regex(self) -> "re.Pattern[str]":
        return re.compile(self.file_pattern)


@dataclass(frozen=True)
class ColumnConfig:
    name: str
    type: str = "string"
    index: Optional[int] = None          # delimited: 0-based field index
    start: Optional[int] = None          # fixed width: 1-based start position
    width: Optional[int] = None          # fixed width: field width
    length: Optional[int] = None         # max length (string) after transforms
    precision: Optional[int] = None
    scale: Optional[int] = None
    format: Optional[str] = None         # strptime format for date / timestamp
    required: bool = False
    pattern: Optional[str] = None
    default: Any = None
    pii: bool = False
    transforms: tuple = ()
    sql_type: Optional[str] = None
    stage: bool = True                   # False: helper column used only by a plugin

    @property
    def is_derived(self) -> bool:
        return self.index is None and self.start is None


@dataclass(frozen=True)
class TargetConfig:
    table: str
    load_mode: str
    primary_key: tuple
    database: Optional[str] = None
    staging_table: Optional[str] = None
    snapshot_retention: int = 3
    replace_partition_by: tuple = ()
    chunk_rows: int = 20000

    @property
    def stage_table(self) -> str:
        """Every load mode stages into this table first (rows keyed by batch_id)."""
        return self.staging_table or f"stg_{self.table}"

    @property
    def snapshot_table(self) -> str:
        """SNAPSHOT mode: versioned rows; ``table`` itself is a view on the current batch."""
        return f"{self.table}_snapshot"


@dataclass(frozen=True)
class DedupeConfig:
    keys: tuple = ()
    keep: str = "last"            # last | first (by row_no)
    on_duplicate: str = "keep"    # keep (dedupe silently, counted) | error (row error)


@dataclass(frozen=True)
class ValidationConfig:
    max_error_rate: float = 0.0
    max_error_rows_stored: int = 1000
    reject_empty_file: bool = True
    min_rows: int = 1


@dataclass(frozen=True)
class RuntimeConfig:
    type: str = "python_shell"
    max_capacity: float = 0.0625
    worker_type: str = "G.1X"
    number_of_workers: int = 2
    timeout_minutes: int = 60
    max_concurrent_runs: int = 1
    max_retries: int = 0
    execution_class: str = "STANDARD"
    db_write_partitions: int = 4
    db_batch_size: int = 1000
    hmac: bool = False            # job gets --HMAC_SECRET_ID (needed by hmac_sha256)


@dataclass(frozen=True)
class TriggerConfig:
    type: str = "event"
    suffixes: tuple = ()
    schedule_expression: Optional[str] = None
    timezone: str = "Asia/Tokyo"


@dataclass(frozen=True)
class DatasetConfig:
    dataset: str
    source: SourceConfig
    target: TargetConfig
    columns: tuple
    dedupe: DedupeConfig = field(default_factory=DedupeConfig)
    validation: ValidationConfig = field(default_factory=ValidationConfig)
    reconcile_sum_columns: tuple = ()
    runtime: RuntimeConfig = field(default_factory=RuntimeConfig)
    trigger: TriggerConfig = field(default_factory=TriggerConfig)
    custom: Optional[str] = None
    description: str = ""
    raw: Dict[str, Any] = field(default_factory=dict, compare=False, repr=False)

    @property
    def column_names(self) -> List[str]:
        """Columns written to staging/target (helper columns with stage=false excluded)."""
        return [c.name for c in self.columns if c.stage]

    @property
    def staged_columns(self) -> List["ColumnConfig"]:
        return [c for c in self.columns if c.stage]

    def column(self, name: str) -> ColumnConfig:
        for c in self.columns:
            if c.name == name:
                return c
        raise KeyError(name)


# --------------------------------------------------------------------------- parsing


def _req(d: Dict[str, Any], key: str, where: str) -> Any:
    if key not in d:
        raise ConfigError(f"{where}: missing required key '{key}'")
    return d[key]


def _ident(value: Any, where: str) -> str:
    if not isinstance(value, str) or not IDENTIFIER.match(value):
        raise ConfigError(f"{where}: '{value}' is not a valid lower_snake identifier")
    return value


def _choice(value: Any, allowed: tuple, where: str) -> Any:
    if value not in allowed:
        raise ConfigError(f"{where}: '{value}' not in {list(allowed)}")
    return value


def _unknown_keys(d: Dict[str, Any], allowed: set, where: str) -> None:
    extra = set(d) - allowed
    if extra:
        raise ConfigError(f"{where}: unknown keys {sorted(extra)}")


def _parse_transforms(items: List[Dict[str, Any]], where: str) -> tuple:
    out = []
    for i, t in enumerate(items or []):
        op = _choice(_req(t, "op", f"{where}.transforms[{i}]"), TRANSFORM_OPS, f"{where}.transforms[{i}].op")
        if op in ("lpad", "rpad") and not isinstance(t.get("length"), int):
            raise ConfigError(f"{where}.transforms[{i}]: '{op}' needs integer 'length'")
        if op == "substring" and not isinstance(t.get("start"), int):
            raise ConfigError(f"{where}.transforms[{i}]: 'substring' needs integer 'start'")
        if op == "map" and not isinstance(t.get("mapping"), dict):
            raise ConfigError(f"{where}.transforms[{i}]: 'map' needs object 'mapping'")
        if op == "regex_replace":
            try:
                re.compile(_req(t, "pattern", f"{where}.transforms[{i}]"))
            except re.error as exc:
                raise ConfigError(f"{where}.transforms[{i}]: bad regex: {exc}") from exc
        out.append(dict(t))
    return tuple(out)


def _parse_column(c: Dict[str, Any], i: int, fmt: str) -> ColumnConfig:
    where = f"columns[{i}]"
    _unknown_keys(c, set(ColumnConfig.__dataclass_fields__), where)
    name = _ident(_req(c, "name", where), f"{where}.name")
    if name in METADATA_COLUMNS:
        raise ConfigError(f"{where}: '{name}' is a reserved metadata column")
    ctype = _choice(c.get("type", "string"), TYPES, f"{where}.type")
    if ctype in ("date", "timestamp") and not c.get("format"):
        raise ConfigError(f"{where}: '{ctype}' column needs 'format' (strptime)")
    if ctype == "decimal" and not (c.get("precision") and c.get("scale") is not None):
        raise ConfigError(f"{where}: decimal needs 'precision' and 'scale'")
    if fmt == "fixed_width" and c.get("index") is not None:
        raise ConfigError(f"{where}: use start/width for fixed_width sources")
    if c.get("start") is not None and not (isinstance(c.get("width"), int) and c["start"] >= 1):
        raise ConfigError(f"{where}: fixed width column needs start>=1 and width")
    if c.get("pattern"):
        try:
            re.compile(c["pattern"])
        except re.error as exc:
            raise ConfigError(f"{where}.pattern: {exc}") from exc
    kwargs = dict(c)
    kwargs["type"] = ctype
    kwargs["transforms"] = _parse_transforms(c.get("transforms", []), where)
    return ColumnConfig(**kwargs)


def parse_config(raw: Dict[str, Any]) -> DatasetConfig:
    """Validate and convert a raw JSON dict into a :class:`DatasetConfig`."""
    _unknown_keys(
        raw,
        {"$schema", "dataset", "description", "source", "target", "columns", "dedupe",
         "validation", "reconcile", "runtime", "trigger", "custom"},
        "dataset",
    )
    name = _ident(_req(raw, "dataset", "dataset"), "dataset")

    s = dict(_req(raw, "source", name))
    zip_raw = s.pop("zip", None) or {}
    _unknown_keys(s, set(SourceConfig.__dataclass_fields__), f"{name}.source")
    _choice(s.get("format", "delimited"), FORMATS, f"{name}.source.format")
    _choice(s.get("compression", "none"), COMPRESSIONS, f"{name}.source.compression")
    _choice(s.get("encoding", "utf-8"), ENCODINGS, f"{name}.source.encoding")
    _req(s, "prefix", f"{name}.source")
    try:
        re.compile(_req(s, "file_pattern", f"{name}.source"))
    except re.error as exc:
        raise ConfigError(f"{name}.source.file_pattern: {exc}") from exc
    if not s["prefix"].startswith("raw/"):
        raise ConfigError(f"{name}.source.prefix must start with 'raw/'")
    if s.get("format") == "fixed_width" and not s.get("record_length"):
        raise ConfigError(f"{name}.source: fixed_width needs record_length")
    if "null_values" in s:
        s["null_values"] = tuple(s["null_values"])
    zl = dict(zip_raw)
    if "allowed_extensions" in zl:
        zl["allowed_extensions"] = tuple(x.lower() for x in zl["allowed_extensions"])
    source = SourceConfig(zip=ZipLimits(**zl), **s)

    columns = tuple(
        _parse_column(c, i, source.format) for i, c in enumerate(_req(raw, "columns", name))
    )
    all_names = [c.name for c in columns]
    if len(set(all_names)) != len(all_names):
        raise ConfigError(f"{name}: duplicate column names")
    names = [c.name for c in columns if c.stage]
    if source.format == "delimited" and source.expected_columns is not None:
        for c in columns:
            if c.index is not None and c.index >= source.expected_columns:
                raise ConfigError(f"{name}.{c.name}: index {c.index} >= expected_columns")

    t = dict(_req(raw, "target", name))
    _unknown_keys(t, set(TargetConfig.__dataclass_fields__), f"{name}.target")
    _ident(_req(t, "table", f"{name}.target"), f"{name}.target.table")
    _choice(_req(t, "load_mode", f"{name}.target"), LOAD_MODES, f"{name}.target.load_mode")
    t["primary_key"] = tuple(_req(t, "primary_key", f"{name}.target"))
    t["replace_partition_by"] = tuple(t.get("replace_partition_by", ()))
    for k in t["primary_key"] + t["replace_partition_by"]:
        if k not in names:
            raise ConfigError(f"{name}.target: key column '{k}' is not defined in columns")
    if t.get("staging_table"):
        _ident(t["staging_table"], f"{name}.target.staging_table")
    if t.get("database"):
        _ident(t["database"], f"{name}.target.database")
    if t["load_mode"] == "UPSERT" and not t["primary_key"]:
        raise ConfigError(f"{name}.target: UPSERT needs primary_key")
    target = TargetConfig(**t)

    d = dict(raw.get("dedupe") or {})
    d["keys"] = tuple(d.get("keys", ()))
    for k in d["keys"]:
        if k not in names:
            raise ConfigError(f"{name}.dedupe: key '{k}' is not a column")
    _choice(d.get("keep", "last"), ("last", "first"), f"{name}.dedupe.keep")
    _choice(d.get("on_duplicate", "keep"), ("keep", "error"), f"{name}.dedupe.on_duplicate")
    dedupe = DedupeConfig(**d)

    validation = ValidationConfig(**(raw.get("validation") or {}))
    if not 0.0 <= validation.max_error_rate <= 1.0:
        raise ConfigError(f"{name}.validation.max_error_rate must be within [0, 1]")

    sums = tuple((raw.get("reconcile") or {}).get("sum_columns", ()))
    for col in sums:
        if col not in names or next(c for c in columns if c.name == col).type not in ("int", "decimal"):
            raise ConfigError(f"{name}.reconcile: '{col}' must be a numeric column")

    rt = dict(raw.get("runtime") or {})
    _choice(rt.get("type", "python_shell"), RUNTIMES, f"{name}.runtime.type")
    runtime = RuntimeConfig(**rt)
    if runtime.type == "python_shell" and runtime.max_capacity not in (0.0625, 1, 1.0):
        raise ConfigError(f"{name}.runtime.max_capacity must be 0.0625 or 1 for python_shell")
    if source.compression in ("zip", "auto") and runtime.type != "spark":
        raise ConfigError(f"{name}: zip sources are handled by the spark runtime")
    uses_hmac = any(op["op"] == "hmac_sha256" for c in columns for op in c.transforms)
    if uses_hmac != runtime.hmac:
        raise ConfigError(f"{name}: runtime.hmac must be true exactly when hmac_sha256 is used")
    if source.format == "fixed_width" and runtime.type == "spark" and \
            source.encoding not in ("ascii", "utf-8", "utf-8-sig"):
        # Spark splits raw bytes on '\n'; multi-byte fixed width needs byte positions.
        raise ConfigError(f"{name}: fixed_width on spark supports ascii/utf-8 only")

    tr = dict(raw.get("trigger") or {})
    _choice(tr.get("type", "event"), TRIGGERS, f"{name}.trigger.type")
    tr["suffixes"] = tuple(tr.get("suffixes", ()))
    trigger = TriggerConfig(**tr)
    if trigger.type == "schedule" and not trigger.schedule_expression:
        raise ConfigError(f"{name}.trigger: schedule needs schedule_expression")

    custom = raw.get("custom")
    if custom is not None:
        _ident(custom, f"{name}.custom")

    return DatasetConfig(
        dataset=name, source=source, target=target, columns=columns, dedupe=dedupe,
        validation=validation, reconcile_sum_columns=sums, runtime=runtime,
        trigger=trigger, custom=custom, description=raw.get("description", ""), raw=raw,
    )


def load_config_text(text: str) -> DatasetConfig:
    try:
        raw = json.loads(text)
    except json.JSONDecodeError as exc:
        raise ConfigError(f"config is not valid JSON: {exc}") from exc
    return parse_config(raw)


def load_config_file(path: "str | Path") -> DatasetConfig:
    return load_config_text(Path(path).read_text(encoding="utf-8"))
