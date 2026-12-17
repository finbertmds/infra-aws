import copy
import json

import pytest

from etl_framework.config import parse_config
from etl_framework.exceptions import ConfigError
from helpers import ROOT, cfg

DATASETS = sorted(p.stem for p in (ROOT / "src/config/datasets").glob("*.json"))


@pytest.mark.parametrize("name", DATASETS)
def test_all_dataset_configs_are_valid(name):
    c = cfg(name)
    assert c.dataset == name
    assert c.source.prefix == f"raw/{name}/"


def test_expected_sample_datasets_exist():
    assert DATASETS == ["customer_ri", "ms_calendar_tenpo", "ms_line_col", "pos_transaction"]


def _raw(name="ms_line_col"):
    return json.loads((ROOT / f"src/config/datasets/{name}.json").read_text(encoding="utf-8"))


@pytest.mark.parametrize("mutate, message", [
    (lambda r: r.update(unknown=1), "unknown keys"),
    (lambda r: r["target"].update(load_mode="MERGE"), "load_mode"),
    (lambda r: r["target"].update(primary_key=["nope"]), "not defined"),
    (lambda r: r["target"].update(table="Bad-Name"), "identifier"),
    (lambda r: r["source"].update(prefix="landing/x/"), "raw/"),
    (lambda r: r["source"].update(compression="zip"), "spark runtime"),
    (lambda r: r["columns"].append({"name": "batch_id", "index": 1}), "reserved"),
    (lambda r: r["columns"].append({"name": "cd_line", "index": 1}), "duplicate"),
    (lambda r: r["columns"][5].pop("format"), "format"),
    (lambda r: r["columns"][0].update(transforms=[{"op": "lpad"}]), "length"),
    (lambda r: r["columns"][0].update(transforms=[{"op": "hmac_sha256"}]), "runtime.hmac"),
    (lambda r: r["runtime"].update(max_capacity=2), "max_capacity"),
    (lambda r: r["validation"].update(max_error_rate=2), "max_error_rate"),
    (lambda r: r["columns"][0].update(index=9), "expected_columns"),
    (lambda r: r.update(trigger={"type": "schedule"}), "schedule_expression"),
])
def test_invalid_configs_are_rejected(mutate, message):
    raw = copy.deepcopy(_raw())
    mutate(raw)
    with pytest.raises(ConfigError, match=message):
        parse_config(raw)


def test_upsert_needs_primary_key():
    raw = _raw("ms_calendar_tenpo")
    raw["target"]["primary_key"] = []
    with pytest.raises(ConfigError, match="primary_key"):
        parse_config(raw)


def test_helper_columns_are_not_staged():
    c = cfg("pos_transaction")
    assert "cd_hinban7" not in c.column_names
    assert "cd_hinban7" in [col.name for col in c.columns]
    assert c.target.stage_table == "stg_tr_journal_pos"


def test_snapshot_table_names():
    c = cfg("ms_line_col")
    assert (c.target.stage_table, c.target.snapshot_table) == ("stg_ms_line_col", "ms_line_col_snapshot")
