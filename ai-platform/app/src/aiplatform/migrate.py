"""Database bootstrap and versioned migrations.

Order (local and AWS, see README "Deploy"):

1. ``aiplatform bootstrap-db`` - as the RDS master user (RDS-managed secret):
   create/rotate the runtime role ``APP_DB_USER`` with the password from the
   app secret. Idempotent.
2. ``aiplatform migrate`` - as the master user: apply ``migrations/*.sql`` in
   order (tracked in ``app.schema_migrations``, guarded by an advisory lock so
   two concurrent runs cannot interleave), run the LangGraph checkpointer
   setup, then grant DML on all app/checkpoint tables to the runtime role.
3. Roll out services (they connect as the runtime role, which has no DDL).
"""

from __future__ import annotations

import logging
from importlib import resources

from langgraph.checkpoint.postgres.aio import AsyncPostgresSaver
from psycopg import sql

from .config import Settings
from .db import connect_once

log = logging.getLogger(__name__)
MIGRATION_LOCK_ID = 7_301_001

CHECKPOINT_TABLES = ("checkpoints", "checkpoint_blobs", "checkpoint_writes", "checkpoint_migrations")


def migration_files() -> list[tuple[str, str]]:
    files = sorted(
        (p.name, p.read_text())
        for p in resources.files("aiplatform.migrations").iterdir()
        if p.name.endswith(".sql")
    )
    return [(name.split("_", 1)[0], body) for name, body in files]


async def bootstrap_db(settings: Settings) -> None:
    if not settings.app_db_password:
        raise RuntimeError("APP_DB_PASSWORD is required for bootstrap-db")
    role = settings.app_db_user
    async with await connect_once(settings.migration_conninfo()) as conn:
        exists = await (await conn.execute("SELECT 1 FROM pg_roles WHERE rolname = %s", (role,))).fetchone()
        verb = "ALTER" if exists else "CREATE"
        await conn.execute(
            sql.SQL("{} ROLE {} WITH LOGIN PASSWORD {}").format(
                sql.SQL(verb), sql.Identifier(role), sql.Literal(settings.app_db_password)
            )
        )
        await conn.execute(
            sql.SQL("GRANT CONNECT ON DATABASE {} TO {}").format(
                sql.Identifier(settings.db_name), sql.Identifier(role)
            )
        )
    log.info("runtime role ready", extra={"role": role, "action": verb.lower()})


async def migrate(settings: Settings) -> list[str]:
    applied: list[str] = []
    async with await connect_once(settings.migration_conninfo()) as conn:
        await conn.execute("SELECT pg_advisory_lock(%s)", (MIGRATION_LOCK_ID,))
        try:
            await conn.execute("CREATE SCHEMA IF NOT EXISTS app")
            await conn.execute(
                "CREATE TABLE IF NOT EXISTS app.schema_migrations ("
                " version text PRIMARY KEY, applied_at timestamptz NOT NULL DEFAULT now())"
            )
            done = {r["version"] for r in await (await conn.execute(
                "SELECT version FROM app.schema_migrations")).fetchall()}
            for version, body in migration_files():
                if version in done:
                    continue
                async with conn.transaction():
                    await conn.execute(body)
                    await conn.execute("INSERT INTO app.schema_migrations (version) VALUES (%s)", (version,))
                applied.append(version)
                log.info("migration applied", extra={"version": version})

            # LangGraph checkpointer tables (idempotent, versioned by the library).
            await AsyncPostgresSaver(conn).setup()

            role = sql.Identifier(settings.app_db_user)
            await conn.execute(sql.SQL("GRANT USAGE ON SCHEMA app TO {}").format(role))
            await conn.execute(
                sql.SQL("GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA app TO {}").format(role)
            )
            await conn.execute(sql.SQL("GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA app TO {}").format(role))
            await conn.execute(sql.SQL("REVOKE ALL ON app.schema_migrations FROM {}").format(role))
            for table in CHECKPOINT_TABLES:
                await conn.execute(
                    sql.SQL("GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.{} TO {}").format(
                        sql.Identifier(table), role
                    )
                )
        finally:
            await conn.execute("SELECT pg_advisory_unlock(%s)", (MIGRATION_LOCK_ID,))
    log.info("migrations complete", extra={"applied": applied})
    return applied
