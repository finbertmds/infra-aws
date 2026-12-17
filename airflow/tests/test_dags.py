"""Structure tests of the sample DAGs.

Airflow 3.2 does not run natively on Windows and needs Python <= 3.13, so this
test imports the DAG files against small stand-ins of the Airflow modules they
use (recording DAG, task, operator and sensor arguments). When a real Airflow
installation is importable, RealAirflowImportTests also loads them with
airflow's DagBag. Run from airflow/: python3 -m unittest discover -s tests -t .
"""

from __future__ import annotations

import ast
import importlib.util
import sys
import types
import unittest
from pathlib import Path
from unittest import mock

DAGS = Path(__file__).resolve().parents[1] / "dags"


class Recorder:
    """Minimal stand-in for DAG nodes: records kwargs and >> dependencies."""

    registry: list = []

    def __init__(self, task_id=None, **kwargs):
        self.task_id = task_id
        self.kwargs = kwargs
        self.downstream = []
        Recorder.registry.append(self)

    def __rshift__(self, other):
        self.downstream.append(other)
        return other


class FakeDAG:
    current = None

    def __init__(self, **kwargs):
        self.kwargs = kwargs
        self.dag_id = kwargs["dag_id"]

    def __enter__(self):
        FakeDAG.current = self
        return self

    def __exit__(self, *exc):
        return False


def fake_task(func=None, **decorator_kwargs):
    def wrap(f):
        def call(*args, **kwargs):
            node = Recorder(task_id=f.__name__, **decorator_kwargs)
            node.func, node.call_args = f, args
            return node

        call.func = f
        return call

    return wrap(func) if func is not None else wrap


def build_stub_modules():
    def module(name, **attrs):
        mod = types.ModuleType(name)
        mod.__dict__.update(attrs)
        return mod

    class AirflowFailException(Exception):
        pass

    class AirflowSkipException(Exception):
        pass

    return {
        "airflow": module("airflow"),
        "airflow.sdk": module("airflow.sdk", DAG=FakeDAG, task=fake_task, Variable=mock.Mock()),
        "airflow.sdk.exceptions": module(
            "airflow.sdk.exceptions", AirflowFailException=AirflowFailException, AirflowSkipException=AirflowSkipException
        ),
        "airflow.providers": module("airflow.providers"),
        "airflow.providers.airbyte": module("airflow.providers.airbyte"),
        "airflow.providers.airbyte.hooks": module("airflow.providers.airbyte.hooks"),
        "airflow.providers.airbyte.hooks.airbyte": module("airflow.providers.airbyte.hooks.airbyte", AirbyteHook=mock.Mock()),
        "airflow.providers.airbyte.sensors": module("airflow.providers.airbyte.sensors"),
        "airflow.providers.airbyte.sensors.airbyte": module("airflow.providers.airbyte.sensors.airbyte", AirbyteJobSensor=Recorder),
        "airflow.providers.standard": module("airflow.providers.standard"),
        "airflow.providers.standard.operators": module("airflow.providers.standard.operators"),
        "airflow.providers.standard.operators.empty": module("airflow.providers.standard.operators.empty", EmptyOperator=Recorder),
        "pendulum": module("pendulum", datetime=lambda *a, **k: ("datetime", a, k)),
    }


def load_dag_file(name):
    Recorder.registry = []
    spec = importlib.util.spec_from_file_location(f"lab_dag_{name}", DAGS / f"{name}.py")
    mod = importlib.util.module_from_spec(spec)
    with mock.patch.dict(sys.modules, build_stub_modules()), mock.patch.object(sys, "path", [str(DAGS), *sys.path]):
        spec.loader.exec_module(mod)
    return mod, list(Recorder.registry)


class AirbyteSyncDagTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mod, cls.nodes = load_dag_file("airbyte_sync")
        cls.by_id = {n.task_id: n for n in cls.nodes}

    def test_dag_is_manual_paused_and_single_run(self):
        kw = self.mod.dag.kwargs
        self.assertEqual(kw["dag_id"], "airbyte_sync")
        self.assertIsNone(kw["schedule"])
        self.assertTrue(kw["is_paused_upon_creation"])
        self.assertFalse(kw["catchup"])
        self.assertEqual(kw["max_active_runs"], 1)
        self.assertIn("dagrun_timeout", kw)

    def test_tasks_and_order(self):
        self.assertEqual(
            set(self.by_id),
            {"check_airbyte", "trigger_sync", "wait_for_sync", "validate_destination", "publish_summary", "end"},
        )
        chain = ["check_airbyte", "trigger_sync", "wait_for_sync", "validate_destination", "publish_summary", "end"]
        for upstream, downstream in zip(chain, chain[1:]):
            self.assertIn(self.by_id[downstream], self.by_id[upstream].downstream, f"{upstream} >> {downstream}")

    def test_sensor_waits_without_blocking_a_worker_and_cancels_on_failure(self):
        sensor = self.by_id["wait_for_sync"].kwargs
        self.assertEqual(sensor["mode"], "reschedule")
        self.assertEqual(sensor["retries"], 0)
        self.assertEqual(sensor["airbyte_conn_id"], "airbyte_default")
        self.assertIn("xcom_pull(task_ids='trigger_sync')", sensor["airbyte_job_id"])
        self.assertGreater(sensor["timeout"], 0)
        self.assertIs(sensor["on_failure_callback"], self.mod._cancel_on_failure)

    def test_every_task_has_a_timeout(self):
        for task_id in ("check_airbyte", "trigger_sync", "validate_destination"):
            self.assertIn("execution_timeout", self.by_id[task_id].kwargs, task_id)

    def test_downstream_runs_when_validation_is_skipped(self):
        self.assertEqual(self.by_id["publish_summary"].kwargs["trigger_rule"], "none_failed")
        self.assertEqual(self.by_id["end"].kwargs["trigger_rule"], "none_failed")

    def test_trigger_task_fails_fast_without_connection_id(self):
        func = self.by_id["trigger_sync"].func
        variable = mock.Mock()
        variable.get.return_value = None
        func.__globals__["Variable"] = variable
        with self.assertRaises(func.__globals__["AirflowFailException"]) as ctx:
            func()
        self.assertIn("airbyte_sync_connection_id", str(ctx.exception))
        self.assertNotIn("airflow.sdk", sys.modules, "stub modules must not leak into sys.modules")

    def test_validation_skips_without_uri(self):
        func = self.by_id["validate_destination"].func
        variable = mock.Mock()
        variable.get.return_value = ""
        func.__globals__["Variable"] = variable
        with self.assertRaises(func.__globals__["AirflowSkipException"]):
            func()


class HealthCheckDagTests(unittest.TestCase):
    def test_structure(self):
        mod, nodes = load_dag_file("health_check")
        kw = mod.dag.kwargs
        self.assertEqual(kw["dag_id"], "lab_health_check")
        self.assertIsNone(kw["schedule"])
        self.assertTrue(kw["is_paused_upon_creation"])
        self.assertEqual({n.task_id for n in nodes}, {"report_versions", "check_airbyte_connection", "end"})

    def test_report_versions_runs_without_airflow(self):
        _, nodes = load_dag_file("health_check")
        versions = next(n for n in nodes if n.task_id == "report_versions").func()
        self.assertIn("python", versions)
        self.assertIn("apache-airflow-providers-airbyte", versions)


class SourceHygieneTests(unittest.TestCase):
    def test_dags_have_no_credentials_or_hardcoded_ids(self):
        for path in DAGS.rglob("*.py"):
            text = path.read_text(encoding="utf-8")
            ast.parse(text)
            lowered = text.lower()
            for needle in ("password=", "client_secret=", "aws_secret_access_key", "token="):
                self.assertNotIn(needle, lowered, f"{path.name} contains {needle}")
            self.assertNotRegex(text, r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}", path.name)

    def test_airflowignore_hides_helpers(self):
        self.assertIn("lab_common/", (DAGS / ".airflowignore").read_text(encoding="utf-8").split())

    def test_no_airflow2_only_imports(self):
        for path in DAGS.rglob("*.py"):
            text = path.read_text(encoding="utf-8")
            for old in ("airflow.operators.dummy", "airflow.operators.python import", "from airflow import DAG", "schedule_interval"):
                self.assertNotIn(old, text, f"{path.name} uses Airflow 2 API {old}")


@unittest.skipUnless(importlib.util.find_spec("airflow") and importlib.util.find_spec("airflow.sdk"), "Airflow 3 not installed")
class RealAirflowImportTests(unittest.TestCase):  # pragma: no cover - needs Airflow
    def test_dagbag_imports_without_errors(self):
        from airflow.models import DagBag

        bag = DagBag(dag_folder=str(DAGS), include_examples=False)
        self.assertEqual(bag.import_errors, {})
        self.assertIn("airbyte_sync", bag.dag_ids)


if __name__ == "__main__":
    unittest.main()
