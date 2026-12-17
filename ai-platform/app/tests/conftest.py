"""Test fixtures.

DB tests need a PostgreSQL 17 server reachable through TEST_PG_* variables
(defaults match `make test-db`: localhost:55432, postgres/postgres). Each test
session creates and drops its own database. SQS is mocked with moto.
"""

from __future__ import annotations

import asyncio
import os
import uuid

import psycopg
import pytest

TEST_PG = {
    "host": os.environ.get("TEST_PG_HOST", "localhost"),
    "port": int(os.environ.get("TEST_PG_PORT", "55432")),
    "user": os.environ.get("TEST_PG_USER", "postgres"),
    "password": os.environ.get("TEST_PG_PASSWORD", "postgres"),
}
DB_NAME = f"aip_test_{uuid.uuid4().hex[:8]}"

os.environ.update({
    "ENVIRONMENT": "test",
    "AUTH_SECRET": "test-secret-" + "x" * 32,
    "DEMO_AUTH": "true",
    "LLM_PROVIDER": "fake",
    "AWS_REGION": "ap-southeast-2",
    "AWS_ACCESS_KEY_ID": "testing",
    "AWS_SECRET_ACCESS_KEY": "testing",
    "DB_HOST": TEST_PG["host"],
    "DB_PORT": str(TEST_PG["port"]),
    "DB_NAME": DB_NAME,
    "DB_USER": "app_runtime_test",
    "DB_PASSWORD": "runtime-pw-test",
    "DB_SSLMODE": "disable",
    "MIGRATION_DB_USER": TEST_PG["user"],
    "MIGRATION_DB_PASSWORD": TEST_PG["password"],
    "APP_DB_USER": "app_runtime_test",
    "APP_DB_PASSWORD": "runtime-pw-test",
    "SSE_HEARTBEAT_SECONDS": "0.2",
})
os.environ.pop("SQS_ENDPOINT_URL", None)


def _pg_available() -> bool:
    try:
        psycopg.connect(dbname="postgres", connect_timeout=2, **TEST_PG).close()
        return True
    except psycopg.OperationalError:
        return False


PG_OK = _pg_available()


def pytest_collection_modifyitems(config, items):
    if PG_OK:
        return
    skip = pytest.mark.skip(reason="PostgreSQL not reachable (set TEST_PG_* or run `make test-db`)")
    for item in items:
        if "db" in item.keywords:
            item.add_marker(skip)


@pytest.fixture(scope="session")
def database():
    with psycopg.connect(dbname="postgres", autocommit=True, **TEST_PG) as conn:
        conn.execute(f'CREATE DATABASE "{DB_NAME}"')
    from aiplatform.config import get_settings
    from aiplatform.migrate import bootstrap_db, migrate

    get_settings.cache_clear()
    settings = get_settings()
    asyncio.run(bootstrap_db(settings))
    asyncio.run(migrate(settings))
    yield settings
    with psycopg.connect(dbname="postgres", autocommit=True, **TEST_PG) as conn:
        conn.execute(f'DROP DATABASE IF EXISTS "{DB_NAME}" WITH (FORCE)')


@pytest.fixture(scope="session")
def sqs(database):
    from moto import mock_aws

    with mock_aws():
        import boto3

        client = boto3.client("sqs", region_name="ap-southeast-2")
        for name in ("reports", "catalog", "tracking"):
            url = client.create_queue(QueueName=f"test-{name}")["QueueUrl"]
            os.environ[f"QUEUE_URL_{name.upper()}"] = url
        from aiplatform.config import get_settings

        get_settings.cache_clear()
        yield client


@pytest.fixture(scope="session")
def settings(sqs):
    from aiplatform.config import get_settings

    return get_settings()
