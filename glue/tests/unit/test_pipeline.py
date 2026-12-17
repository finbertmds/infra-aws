"""End-to-end orchestration with fake S3 / fake DB (Python Shell runtime)."""
from datetime import datetime

import pytest

from etl_framework.exceptions import DataQualityError, InputContractError, LockNotAcquiredError
from etl_framework.glue_context import JobArgs
from etl_framework.pipeline import IngestPipeline, RunContext, source_ts_of
from etl_framework.python_stager import python_stager
from helpers import SAMPLES, FakeDB, FakeS3, cfg

BUCKET = "test-data"
LINE_OK = "raw/ms_line_col/MS_LINE_COL_20261217090000.tsv"
LINE_BAD = "raw/ms_line_col/MS_LINE_COL_20261217100000.tsv"


def args(**kw):
    argv = ["--DATASET", kw.pop("dataset", "ms_line_col"), "--CONFIG_URI", "local", "--DATA_BUCKET", BUCKET,
            "--JOB_RUN_ID", "jr_1", "--SFN_EXECUTION_ID", "arn:exec"]
    for k, v in kw.items():
        argv += [f"--{k.upper()}", str(v)]
    return JobArgs.from_argv(argv)


@pytest.fixture
def s3(tmp_path):
    s = FakeS3(tmp_path)
    s.add(BUCKET, LINE_OK, SAMPLES / "ms_line_col/input/MS_LINE_COL_20261217090000.tsv", "v-ok")
    s.add(BUCKET, LINE_BAD, SAMPLES / "ms_line_col/input/MS_LINE_COL_20261217100000.tsv", "v-bad")
    return s


@pytest.fixture
def db():
    d = FakeDB()
    d.on(r"SELECT `status`, `batch_id`, `attempt_count` FROM `etl_file_history`", [("PENDING", None, 1)])
    d.on(r"SELECT `current_batch_id`, `last_source_ts`", [(None, None)])
    return d


def run(db, s3, a, dataset="ms_line_col"):
    ctx = RunContext(cfg=cfg(dataset), args=a, s3=s3, db=db)
    return IngestPipeline(ctx, python_stager).run()


def test_event_happy_path_snapshot(db, s3):
    summary = run(db, s3, args(s3_key=LINE_OK, s3_version_id="v-ok"))
    assert (summary.status, summary.valid_rows, summary.error_rows) == ("SUCCESS", 4, 0)
    assert db.statements(r"^UPDATE `etl_dataset_state` SET `lock_owner` = %s")          # lock taken
    assert db.statements(r"^UPDATE `etl_dataset_state` SET `lock_owner` = NULL")        # and released
    assert db.statements(r"^INSERT INTO `ms_line_col_snapshot`")
    assert db.commits == 1 and db.rollbacks == 0                                          # one publish tx
    assert db.staged == {}                                                                # staging cleaned
    finished = db.statements(r"^UPDATE `etl_batch_history` SET `status`")[-1][1]
    assert finished[0] == "SUCCESS" and finished[5] == 1                                  # published
    assert any(k.startswith("processed/ms_line_col/") for k in s3.puts)
    assert s3.copies == [(LINE_OK, "archive/2026/12/17/ms_line_col/MS_LINE_COL_20261217090000.tsv")]


def test_duplicate_event_is_skipped_without_loading(db, s3):
    db.on(r"SELECT `status`, `batch_id`, `attempt_count` FROM `etl_file_history`", [("SUCCESS", "b-old", 2)])
    summary = run(db, s3, args(s3_key=LINE_OK, s3_version_id="v-ok"))
    assert summary.status == "SKIPPED" and "duplicate event" in summary.reason
    assert not db.statements(r"^INSERT INTO `stg_")
    assert not db.statements(r"^UPDATE `etl_file_history` SET `status`")              # file status untouched


def test_force_rerun_reloads_a_processed_file(db, s3):
    db.on(r"SELECT `status`, `batch_id`, `attempt_count` FROM `etl_file_history`", [("SUCCESS", "b-old", 2)])
    assert run(db, s3, args(s3_key=LINE_OK, s3_version_id="v-ok", force_rerun="true")).status == "SUCCESS"


def test_stale_snapshot_is_skipped(db, s3):
    db.on(r"SELECT `current_batch_id`, `last_source_ts`", [("b-new", datetime(2026, 12, 18))])
    summary = run(db, s3, args(s3_key=LINE_OK, s3_version_id="v-ok"))
    assert summary.status == "SKIPPED" and "stale snapshot" in summary.reason
    assert not db.statements(r"^INSERT INTO `stg_")


def test_snapshot_losing_the_race_rolls_back(db, s3):
    db.on(r"^UPDATE `etl_dataset_state` SET `current_batch_id`", 0)   # guard: newer snapshot published
    summary = run(db, s3, args(s3_key=LINE_OK, s3_version_id="v-ok"))
    assert summary.status == "SKIPPED"
    assert db.rollbacks == 1 and not db.statements(r"^INSERT INTO `ms_line_col_snapshot`")


def test_bad_file_fails_and_keeps_previous_data(db, s3):
    with pytest.raises(DataQualityError):
        run(db, s3, args(s3_key=LINE_BAD, s3_version_id="v-bad"))
    assert not db.statements(r"^INSERT INTO `ms_line_col_snapshot`")                   # nothing published
    assert not db.statements(r"^UPDATE `etl_dataset_state` SET `current_batch_id`")
    failed = [p for s, p in db.statements(r"^UPDATE `etl_batch_history` SET `status`") if p[0] == "FAILED"]
    assert failed and failed[0][6] == "DATA_QUALITY_ERROR"
    assert db.statements(r"^INSERT INTO `etl_error_detail`")
    assert any(k.startswith("error/ms_line_col/") for k in s3.puts)
    assert db.staged == {}                                                                # staging cleaned
    assert db.statements(r"^UPDATE `etl_dataset_state` SET `lock_owner` = NULL")        # lock released


def test_key_outside_contract_is_rejected(db, s3):
    s3.add(BUCKET, "raw/ms_line_col/other.tsv", SAMPLES / "ms_line_col/input/MS_LINE_COL_20261217090000.tsv")
    with pytest.raises(InputContractError, match="file_pattern"):
        run(db, s3, args(s3_key="raw/ms_line_col/other.tsv"))


def test_lock_held_by_other_run(db, s3):
    db.on(r"^UPDATE `etl_dataset_state` SET `lock_owner` = %s", 0)
    db.on(r"SELECT `lock_owner`, `lock_expires_at`", [("jr_other", datetime(2026, 12, 17, 12))])
    with pytest.raises(LockNotAcquiredError):
        run(db, s3, args(s3_key=LINE_OK, s3_version_id="v-ok"))
    assert not db.statements(r"^INSERT INTO `etl_batch_history`")


def test_reconciliation_mismatch_fails(db, s3):
    db.on(r"^SELECT COUNT\(\*\) FROM `stg_ms_line_col`", [(3,)])   # simulate lost rows
    with pytest.raises(DataQualityError, match="staged row count"):
        run(db, s3, args(s3_key=LINE_OK, s3_version_id="v-ok"))


def test_schedule_mode_picks_unprocessed_files_in_order(db, tmp_path):
    s3 = FakeS3(tmp_path)
    for name in ("SFFS0100_002_20261217010500.dat", "SFFS0100_001_20261217010000.dat"):
        s3.add(BUCKET, f"raw/pos_transaction/{name}", SAMPLES / f"pos_transaction/input/{name}")
    db.on(r"SELECT `s3_key`, `version_id` FROM `etl_file_history`", [])
    db.on(r"^SELECT `dt_kaiage_ymd`, `cd_tenpo`, MAX", [])     # no partitions -> nothing published
    # Spark stager is replaced by the python stager: same RowProcessor, so the flow is identical.
    summary = run(db, s3, args(dataset="pos_transaction"), "pos_transaction")
    assert summary.files == 2 and summary.valid_rows == 8 and summary.status == "SKIPPED"
    regs = [p[2] for _, p in db.statements(r"^INSERT INTO `etl_file_history`")]
    assert regs == ["raw/pos_transaction/SFFS0100_001_20261217010000.dat",
                    "raw/pos_transaction/SFFS0100_002_20261217010500.dat"]


def test_source_ts_from_file_name():
    c = cfg("ms_line_col")
    assert source_ts_of(c, LINE_OK, datetime(2000, 1, 1)) == datetime(2026, 12, 17, 9, 0, 0)
