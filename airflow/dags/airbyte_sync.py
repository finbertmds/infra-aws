"""Sample integration DAG: Airflow triggers an Airbyte sync and checks the destination.

Flow (design document 基本設計書 §8.1 steps 5 and 12, and DEV test flows 2-3):

    check_airbyte -> trigger_sync -> wait_for_sync -> validate_destination -> publish_summary -> end

Configuration (no credentials in this file):
- Connection ``airbyte_default``: built automatically on the node from the
  Airbyte client credentials in SSM (airflow stack variables airbyte_api_url and
  airbyte_credentials_parameter_prefix), or created in the UI (type Airbyte,
  Server URL http://<airbyte-ip>:8000/api/public/v1, Client ID / Secret,
  Token URL /api/public/v1/applications/token).
- Variable ``airbyte_sync_connection_id`` (required): the Airbyte connection UUID.
- Variable ``airbyte_sync_validation_s3_uri`` (optional): s3://bucket/prefix where
  the S3 destination writes; empty = validation skipped.

Safety: no schedule, paused on creation, one run at a time. The trigger task
reuses an already running job of the connection, so retries never start a
second sync; if the wait times out the job is cancelled.
"""

from __future__ import annotations

import logging
from datetime import timedelta

import pendulum

from airflow.providers.airbyte.hooks.airbyte import AirbyteHook
from airflow.providers.airbyte.sensors.airbyte import AirbyteJobSensor
from airflow.providers.standard.operators.empty import EmptyOperator
from airflow.sdk import DAG, Variable, task

try:  # Airflow 3 Task SDK
    from airflow.sdk.exceptions import AirflowFailException, AirflowSkipException
except ImportError:  # pragma: no cover - older 3.x layouts
    from airflow.exceptions import AirflowFailException, AirflowSkipException

from lab_common import airbyte_jobs

log = logging.getLogger(__name__)

AIRBYTE_CONN_ID = "airbyte_default"
AWS_CONN_ID = "aws_default"
SYNC_TIMEOUT = timedelta(hours=2)


def _cancel_on_failure(context) -> None:
    """on_failure_callback of the sensor: cancel the Airbyte job if it is still running."""
    job_id = context["ti"].xcom_pull(task_ids="trigger_sync")
    client = airbyte_jobs.ProviderJobsClient(AirbyteHook(airbyte_conn_id=AIRBYTE_CONN_ID))
    airbyte_jobs.cancel_if_active(client, job_id, log.warning)


with DAG(
    dag_id="airbyte_sync",
    description="Trigger an Airbyte sync, wait for it and validate the S3 destination",
    schedule=None,
    start_date=pendulum.datetime(2026, 1, 1, tz="UTC"),
    catchup=False,
    is_paused_upon_creation=True,
    max_active_runs=1,
    dagrun_timeout=SYNC_TIMEOUT + timedelta(minutes=30),
    default_args={
        "owner": "data-platform-lab",
        "retries": 2,
        "retry_delay": timedelta(minutes=1),
    },
    tags=["lab", "airbyte", "integration"],
) as dag:

    @task(retries=3, retry_delay=timedelta(minutes=1), execution_timeout=timedelta(minutes=2))
    def check_airbyte() -> str:
        ok, message = AirbyteHook(airbyte_conn_id=AIRBYTE_CONN_ID).test_connection()
        if not ok:
            raise RuntimeError(f"Airbyte API health check failed: {message}")
        log.info("Airbyte API is available: %s", message)
        return message

    @task(execution_timeout=timedelta(minutes=5))
    def trigger_sync() -> int:
        try:
            connection_id = airbyte_jobs.validate_connection_id(
                Variable.get("airbyte_sync_connection_id", default=None)
            )
        except ValueError as exc:
            raise AirflowFailException(str(exc)) from exc
        client = airbyte_jobs.ProviderJobsClient(AirbyteHook(airbyte_conn_id=AIRBYTE_CONN_ID))
        return airbyte_jobs.trigger_or_reuse(client, connection_id, log.info)

    wait_for_sync = AirbyteJobSensor(
        task_id="wait_for_sync",
        airbyte_conn_id=AIRBYTE_CONN_ID,
        airbyte_job_id="{{ ti.xcom_pull(task_ids='trigger_sync') }}",
        mode="reschedule",
        poke_interval=60,
        timeout=SYNC_TIMEOUT.total_seconds(),
        retries=0,
        on_failure_callback=_cancel_on_failure,
    )

    @task(execution_timeout=timedelta(minutes=10))
    def validate_destination() -> int:
        uri = Variable.get("airbyte_sync_validation_s3_uri", default=None)
        if not uri:
            raise AirflowSkipException("airbyte_sync_validation_s3_uri not set; destination check skipped")
        from airflow.providers.amazon.aws.hooks.s3 import S3Hook

        bucket, prefix = airbyte_jobs.parse_s3_uri(uri)
        count, sample = airbyte_jobs.summarize_keys(S3Hook(aws_conn_id=AWS_CONN_ID).list_keys(bucket, prefix=prefix))
        if count == 0:
            raise AirflowFailException(f"no objects under {uri} after the sync")
        log.info("found %d object(s) under %s, e.g. %s", count, uri, sample)
        return count

    @task(trigger_rule="none_failed")
    def publish_summary(job_id: int) -> None:
        log.info("Airbyte job %s finished; downstream processing (e.g. TiDB/Dremio queries) can start here", job_id)

    end = EmptyOperator(task_id="end", trigger_rule="none_failed")

    job = trigger_sync()
    check_airbyte() >> job >> wait_for_sync >> validate_destination() >> publish_summary(job) >> end
