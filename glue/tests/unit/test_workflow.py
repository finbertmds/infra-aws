"""The Step Functions template renders to valid ASL with the expected error handling."""
import json
import re

from helpers import ROOT

TEMPLATE = (ROOT / "workflows/step_functions/ingest.asl.json").read_text(encoding="utf-8")
VARS = {"sns_topic_arn": "arn:aws:sns:ap-northeast-1:000000000000:t", "name_prefix": "dataint-dev",
        "workflow_timeout_seconds": "21600", "max_lock_retries": "6", "lock_retry_wait_seconds": "300"}


def render():
    used = set(re.findall(r"\$\{(\w+)\}", TEMPLATE))
    assert used == set(VARS), f"template variables changed: {used ^ set(VARS)}"
    text = TEMPLATE
    for k, v in VARS.items():
        text = text.replace("${" + k + "}", v)
    return json.loads(text)


def test_asl_is_valid_json_and_states_are_reachable():
    asl = render()
    states = asl["States"]
    targets = {asl["StartAt"]}
    for s in states.values():
        targets.update(x for x in [s.get("Next"), s.get("Default")] if x)
        targets.update(c["Next"] for c in s.get("Catch", []) + s.get("Choices", []))
    assert targets == set(states), "every state reachable, no dangling Next"


def test_glue_task_is_sync_with_retry_and_catch():
    task = render()["States"]["RunGlueJob"]
    assert task["Resource"] == "arn:aws:states:::glue:startJobRun.sync"
    assert task["Retry"][0]["ErrorEquals"] == ["Glue.ConcurrentRunsExceededException"]
    assert task["Catch"][0]["ErrorEquals"] == ["States.ALL"]
    assert task["Parameters"]["Arguments"]["--SFN_EXECUTION_ID.$"] == "$$.Execution.Id"


def test_lock_conflict_matches_error_code_prefix():
    from etl_framework.exceptions import LockNotAcquiredError
    choice = render()["States"]["IsLockConflict"]["Choices"][0]["And"][1]
    pattern = choice["StringMatches"].strip("*")
    assert pattern in str(LockNotAcquiredError("dataset x is locked"))
