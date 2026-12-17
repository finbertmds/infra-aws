"""Airbyte job helpers shared by the lab DAGs.

Pure logic: no Airflow import at module level, so the functions are unit-tested
without Airflow (tests/test_airbyte_jobs.py). The DAG wraps the official
AirbyteHook (apache-airflow-providers-airbyte 5.4.2, airbyte-api 0.53.0) in
ProviderJobsClient; that hook calls the Airbyte public API
(<server>/jobs, /jobs/{jobId}, /health) with OAuth client credentials.
"""

from __future__ import annotations

import re
from typing import Callable, Iterable, List, Optional, Protocol, Tuple

ACTIVE_STATUSES = ("pending", "running", "incomplete")
SUCCEEDED = "succeeded"
FAILED_STATUSES = ("failed", "cancelled")
_UUID = re.compile(r"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")
_S3_URI = re.compile(r"^s3://([a-z0-9][a-z0-9.-]{1,61}[a-z0-9])(?:/(.*))?$")


class JobsClient(Protocol):
    """Subset of Airbyte job operations the DAGs need."""

    def list_active_job_ids(self, connection_id: str) -> List[int]: ...

    def submit_sync(self, connection_id: str) -> int: ...

    def job_status(self, job_id: int) -> str: ...

    def cancel(self, job_id: int) -> None: ...


def status_name(status: object) -> str:
    """Normalise an airbyte-api JobStatusEnum (or plain string) to its lowercase value."""
    value = getattr(status, "value", status)
    return str(value).lower()


def validate_connection_id(value: Optional[str]) -> str:
    """Return the Airbyte connection ID, or raise ValueError with an actionable message."""
    if value is None or not str(value).strip():
        raise ValueError(
            "Airflow Variable 'airbyte_sync_connection_id' is not set: copy the connection ID "
            "from the Airbyte UI (Connections > <connection> > URL .../connections/<id>) and set it"
        )
    value = str(value).strip()
    if not _UUID.match(value):
        raise ValueError(f"'{value}' is not an Airbyte connection ID (expected a UUID)")
    return value


def trigger_or_reuse(client: JobsClient, connection_id: str, log: Callable[[str], None] = print) -> int:
    """Return the ID of a sync job for the connection, starting one only if none is active.

    Makes the trigger task safe to retry: a retry after a timeout or a worker
    restart reuses the job that the first attempt may already have started.
    """
    active = sorted(client.list_active_job_ids(connection_id))
    if active:
        job_id = active[-1]
        log(f"connection {connection_id} already has active sync job(s) {active}; reusing job {job_id}")
        return job_id
    job_id = int(client.submit_sync(connection_id))
    log(f"started Airbyte sync job {job_id} for connection {connection_id}")
    return job_id


def cancel_if_active(client: JobsClient, job_id: Optional[object], log: Callable[[str], None] = print) -> bool:
    """Cancel the job if it is still active (used when the wait times out). Never raises."""
    if job_id in (None, "", "None"):
        log("no Airbyte job id to cancel")
        return False
    try:
        job = int(str(job_id))
        status = status_name(client.job_status(job))
        if status not in ACTIVE_STATUSES:
            log(f"Airbyte job {job} is {status}; nothing to cancel")
            return False
        client.cancel(job)
        log(f"cancelled Airbyte job {job} (was {status})")
        return True
    except Exception as exc:  # noqa: BLE001 - a failure callback must not raise
        log(f"could not cancel Airbyte job {job_id}: {exc}")
        return False


def parse_s3_uri(uri: str) -> Tuple[str, str]:
    """Split s3://bucket/prefix into (bucket, prefix)."""
    match = _S3_URI.match((uri or "").strip())
    if not match:
        raise ValueError(f"'{uri}' is not an s3://bucket/prefix URI")
    return match.group(1), match.group(2) or ""


def summarize_keys(keys: Optional[Iterable[str]]) -> Tuple[int, List[str]]:
    """Count objects (ignoring folder markers) and return a short sample."""
    real = [k for k in (keys or []) if not k.endswith("/")]
    return len(real), real[:5]


class ProviderJobsClient:
    """JobsClient backed by the official AirbyteHook of the Airbyte provider."""

    def __init__(self, hook) -> None:
        self.hook = hook

    def list_active_job_ids(self, connection_id: str) -> List[int]:
        from airbyte_api.api import ListJobsRequest
        from airbyte_api.models import JobStatusEnum, JobTypeEnum

        ids: List[int] = []
        for status in (JobStatusEnum.PENDING, JobStatusEnum.RUNNING, JobStatusEnum.INCOMPLETE):
            res = self.hook.airbyte_api.jobs.list_jobs(
                request=ListJobsRequest(connection_id=connection_id, job_type=JobTypeEnum.SYNC, status=status, limit=5)
            )
            if res.jobs_response is not None:
                ids.extend(int(job.job_id) for job in res.jobs_response.data)
        return ids

    def submit_sync(self, connection_id: str) -> int:
        return int(self.hook.submit_sync_connection(connection_id=connection_id).job_id)

    def job_status(self, job_id: int) -> str:
        return status_name(self.hook.get_job_status(job_id=job_id))

    def cancel(self, job_id: int) -> None:
        self.hook.cancel_job(job_id=job_id)
