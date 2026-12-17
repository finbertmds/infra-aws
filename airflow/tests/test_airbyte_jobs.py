"""Unit tests for dags/lab_common/airbyte_jobs.py with a fake Airbyte API (no Airflow needed).

Run from airflow/: python3 -m unittest discover -s tests -t .
"""

from __future__ import annotations

import sys
import types
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "dags"))

from lab_common import airbyte_jobs  # noqa: E402

CONN = "0b1c2d3e-4f50-6172-8394-a5b6c7d8e9f0"


class FakeClient:
    def __init__(self, active=None, status="running", fail_cancel=False):
        self.active = list(active or [])
        self.status = status
        self.fail_cancel = fail_cancel
        self.submitted = []
        self.cancelled = []

    def list_active_job_ids(self, connection_id):
        return list(self.active)

    def submit_sync(self, connection_id):
        self.submitted.append(connection_id)
        return 42

    def job_status(self, job_id):
        return self.status

    def cancel(self, job_id):
        if self.fail_cancel:
            raise RuntimeError("API down")
        self.cancelled.append(job_id)


class ValidateTests(unittest.TestCase):
    def test_valid_uuid(self):
        self.assertEqual(airbyte_jobs.validate_connection_id(f"  {CONN} "), CONN)

    def test_missing_value_explains_where_to_find_it(self):
        for value in (None, "", "   "):
            with self.assertRaisesRegex(ValueError, "airbyte_sync_connection_id"):
                airbyte_jobs.validate_connection_id(value)

    def test_not_a_uuid(self):
        with self.assertRaisesRegex(ValueError, "UUID"):
            airbyte_jobs.validate_connection_id("my-connection")


class TriggerTests(unittest.TestCase):
    def test_starts_sync_when_nothing_is_active(self):
        client, logs = FakeClient(), []
        self.assertEqual(airbyte_jobs.trigger_or_reuse(client, CONN, logs.append), 42)
        self.assertEqual(client.submitted, [CONN])
        self.assertIn("started Airbyte sync job 42", logs[0])

    def test_retry_reuses_running_job_instead_of_starting_a_second_sync(self):
        client = FakeClient(active=[7, 9])
        self.assertEqual(airbyte_jobs.trigger_or_reuse(client, CONN, lambda m: None), 9)
        self.assertEqual(client.submitted, [])

    def test_submit_errors_propagate(self):
        client = FakeClient()
        client.submit_sync = mock.Mock(side_effect=RuntimeError("401 Unauthorized"))
        with self.assertRaisesRegex(RuntimeError, "401"):
            airbyte_jobs.trigger_or_reuse(client, CONN, lambda m: None)


class CancelTests(unittest.TestCase):
    def test_cancels_active_job(self):
        client, logs = FakeClient(status="running"), []
        self.assertTrue(airbyte_jobs.cancel_if_active(client, "42", logs.append))
        self.assertEqual(client.cancelled, [42])

    def test_does_not_cancel_finished_job(self):
        client = FakeClient(status="succeeded")
        self.assertFalse(airbyte_jobs.cancel_if_active(client, 42, lambda m: None))
        self.assertEqual(client.cancelled, [])

    def test_missing_job_id(self):
        self.assertFalse(airbyte_jobs.cancel_if_active(FakeClient(), None, lambda m: None))

    def test_never_raises(self):
        logs = []
        self.assertFalse(airbyte_jobs.cancel_if_active(FakeClient(fail_cancel=True), 42, logs.append))
        self.assertIn("could not cancel", logs[-1])

    def test_enum_status_is_normalised(self):
        enum_like = types.SimpleNamespace(value="RUNNING")
        self.assertEqual(airbyte_jobs.status_name(enum_like), "running")


class S3Tests(unittest.TestCase):
    def test_parse(self):
        self.assertEqual(airbyte_jobs.parse_s3_uri("s3://my-bucket/tidb/orders/"), ("my-bucket", "tidb/orders/"))
        self.assertEqual(airbyte_jobs.parse_s3_uri("s3://my-bucket"), ("my-bucket", ""))
        for bad in ("my-bucket/x", "s3://", "https://my-bucket/x", ""):
            with self.assertRaises(ValueError):
                airbyte_jobs.parse_s3_uri(bad)

    def test_summarize(self):
        count, sample = airbyte_jobs.summarize_keys(["p/", "p/a.csv", "p/b.csv"])
        self.assertEqual((count, sample), (2, ["p/a.csv", "p/b.csv"]))
        self.assertEqual(airbyte_jobs.summarize_keys(None), (0, []))


class ProviderClientTests(unittest.TestCase):
    """ProviderJobsClient against a fake AirbyteHook and a fake airbyte_api SDK."""

    def setUp(self):
        class JobStatusEnum:
            PENDING, RUNNING, INCOMPLETE = "pending", "running", "incomplete"

        class JobTypeEnum:
            SYNC = "sync"

        class ListJobsRequest:
            def __init__(self, **kw):
                self.__dict__.update(kw)

        api_mod = types.ModuleType("airbyte_api.api")
        api_mod.ListJobsRequest = ListJobsRequest
        models_mod = types.ModuleType("airbyte_api.models")
        models_mod.JobStatusEnum, models_mod.JobTypeEnum = JobStatusEnum, JobTypeEnum
        root = types.ModuleType("airbyte_api")
        patcher = mock.patch.dict(sys.modules, {"airbyte_api": root, "airbyte_api.api": api_mod, "airbyte_api.models": models_mod})
        patcher.start()
        self.addCleanup(patcher.stop)

        self.requests = []
        test = self

        class Jobs:
            def list_jobs(self, request):
                test.requests.append(request)
                data = [types.SimpleNamespace(job_id=11)] if request.status == "running" else []
                return types.SimpleNamespace(jobs_response=types.SimpleNamespace(data=data))

        self.hook = types.SimpleNamespace(
            airbyte_api=types.SimpleNamespace(jobs=Jobs()),
            submit_sync_connection=mock.Mock(return_value=types.SimpleNamespace(job_id=99)),
            get_job_status=mock.Mock(return_value=types.SimpleNamespace(value="succeeded")),
            cancel_job=mock.Mock(),
        )

    def test_list_active_queries_each_active_status_for_sync_jobs(self):
        client = airbyte_jobs.ProviderJobsClient(self.hook)
        self.assertEqual(client.list_active_job_ids(CONN), [11])
        self.assertEqual([r.status for r in self.requests], ["pending", "running", "incomplete"])
        self.assertTrue(all(r.connection_id == CONN and r.job_type == "sync" for r in self.requests))

    def test_submit_status_cancel_use_the_hook(self):
        client = airbyte_jobs.ProviderJobsClient(self.hook)
        self.assertEqual(client.submit_sync(CONN), 99)
        self.hook.submit_sync_connection.assert_called_once_with(connection_id=CONN)
        self.assertEqual(client.job_status(99), "succeeded")
        client.cancel(99)
        self.hook.cancel_job.assert_called_once_with(job_id=99)


if __name__ == "__main__":
    unittest.main()
