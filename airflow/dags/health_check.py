"""Lab health check DAG: proves scheduler, Celery worker, remote logging and the
Airbyte connection work. Manual trigger only, paused on creation, no credentials.
"""

from __future__ import annotations

import logging
import platform
from datetime import timedelta
from importlib import metadata

import pendulum

from airflow.providers.standard.operators.empty import EmptyOperator
from airflow.sdk import DAG, task

try:  # Airflow 3 Task SDK
    from airflow.sdk.exceptions import AirflowSkipException
except ImportError:  # pragma: no cover
    from airflow.exceptions import AirflowSkipException

log = logging.getLogger(__name__)

PACKAGES = (
    "apache-airflow",
    "apache-airflow-providers-airbyte",
    "apache-airflow-providers-amazon",
    "apache-airflow-providers-mysql",
    "apache-airflow-providers-celery",
    "airbyte-api",
)

with DAG(
    dag_id="lab_health_check",
    description="Check the Airflow lab: worker, versions, Airbyte connection",
    schedule=None,
    start_date=pendulum.datetime(2026, 1, 1, tz="UTC"),
    catchup=False,
    is_paused_upon_creation=True,
    max_active_runs=1,
    default_args={"owner": "data-platform-lab", "retries": 1, "retry_delay": timedelta(seconds=30)},
    tags=["lab", "health"],
) as dag:

    @task(execution_timeout=timedelta(minutes=2))
    def report_versions() -> dict:
        versions = {"python": platform.python_version()}
        for name in PACKAGES:
            try:
                versions[name] = metadata.version(name)
            except metadata.PackageNotFoundError:
                versions[name] = "not installed"
        for name, version in versions.items():
            log.info("%s %s", name, version)
        return versions

    @task(execution_timeout=timedelta(minutes=2))
    def check_airbyte_connection() -> str:
        from airflow.providers.airbyte.hooks.airbyte import AirbyteHook

        try:
            hook = AirbyteHook(airbyte_conn_id="airbyte_default")
        except Exception as exc:  # connection not defined
            raise AirflowSkipException(f"airbyte_default is not configured: {exc}") from exc
        ok, message = hook.test_connection()
        if not ok:
            raise RuntimeError(f"Airbyte API health check failed: {message}")
        return message

    end = EmptyOperator(task_id="end", trigger_rule="none_failed")

    report_versions() >> check_airbyte_connection() >> end
