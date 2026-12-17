"""Runtime configuration.

Every value comes from environment variables so the same image runs locally
(Docker Compose) and on ECS (task definition env + secrets injected by ECS).
Secret values (DB passwords, AUTH_SECRET) are injected by ECS from Secrets
Manager; Terraform only knows the secret ARNs.
"""

from __future__ import annotations

from functools import lru_cache
from urllib.parse import quote_plus

from pydantic import Field
from pydantic_settings import BaseSettings, SettingsConfigDict

# Queue logical names. The Terraform `queues` map uses the same keys and the
# task definitions inject QUEUE_URL_<KEY> for each queue a workload may use.
JOB_QUEUES: dict[str, str] = {
    "generate_report": "reports",
    "catalog_sync": "catalog",
    "tracking_ingest": "tracking",
}


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_file=None, extra="ignore")

    environment: str = "local"
    service_name: str = "api"
    log_level: str = "INFO"

    # --- PostgreSQL (runtime user) ---
    db_host: str = "localhost"
    db_port: int = 5432
    db_name: str = "aiplatform"
    db_user: str = "app_runtime"
    db_password: str = ""
    db_sslmode: str = "prefer"
    db_sslrootcert: str | None = None
    db_pool_max: int = 5

    # --- PostgreSQL (migration / bootstrap user; only migrate + bootstrap-db) ---
    migration_db_user: str | None = None
    migration_db_password: str | None = None
    app_db_user: str = "app_runtime"
    app_db_password: str | None = None

    # --- Auth ---
    auth_secret: str = Field(default="", repr=False)
    demo_auth: bool = False
    token_ttl_seconds: int = 12 * 3600
    public_base_url: str = "http://localhost:8080"

    # --- LLM ---
    llm_provider: str = "fake"  # fake | bedrock | openai
    bedrock_model_id: str = ""  # model ID or inference profile ID/ARN
    bedrock_region: str | None = None
    openai_base_url: str = "https://api.openai.com/v1"
    openai_api_key: str = Field(default="", repr=False)
    openai_model: str = "gpt-4o-mini"
    llm_max_tokens: int = 800

    # --- SQS ---
    aws_region: str = "ap-southeast-2"
    sqs_endpoint_url: str | None = None
    queue_url_reports: str | None = None
    queue_url_catalog: str | None = None
    queue_url_tracking: str | None = None
    worker_wait_seconds: int = 20
    worker_batch_size: int = 5
    job_max_attempts: int = 3

    # --- SSE ---
    sse_heartbeat_seconds: float = 15.0

    # --- Scheduled tasks ---
    stuck_job_minutes: int = 15

    # --- Observability ---
    otel_enabled: bool = False

    def queue_url(self, queue: str) -> str:
        url = getattr(self, f"queue_url_{queue}", None)
        if not url:
            raise RuntimeError(f"QUEUE_URL_{queue.upper()} is not configured for service {self.service_name}")
        return url

    def conninfo(self, user: str | None = None, password: str | None = None) -> str:
        user = user or self.db_user
        password = self.db_password if password is None else password
        parts = [
            f"host={self.db_host}",
            f"port={self.db_port}",
            f"dbname={self.db_name}",
            f"user={user}",
            f"sslmode={self.db_sslmode}",
            f"application_name=aiplatform-{self.service_name}",
            "connect_timeout=5",
        ]
        if password:
            parts.append(f"password={_quote(password)}")
        if self.db_sslrootcert:
            parts.append(f"sslrootcert={self.db_sslrootcert}")
        return " ".join(parts)

    def migration_conninfo(self) -> str:
        if not self.migration_db_user:
            raise RuntimeError("MIGRATION_DB_USER/MIGRATION_DB_PASSWORD are required for migrate/bootstrap-db")
        return self.conninfo(self.migration_db_user, self.migration_db_password or "")

    def redacted_db_url(self) -> str:
        return f"postgresql://{quote_plus(self.db_user)}:***@{self.db_host}:{self.db_port}/{self.db_name}"


def _quote(value: str) -> str:
    escaped = value.replace("\\", "\\\\").replace("'", "\\'")
    return f"'{escaped}'"


@lru_cache
def get_settings() -> Settings:
    return Settings()
