"""PostgreSQL connection pools.

One async pool per process, shared by the LangGraph checkpointer and the app
queries (same settings as the reference template: autocommit, no prepared
statements, dict rows). No RDS Proxy: LangGraph and advisory locks would pin
sessions, so keep ``DB_POOL_MAX * max tasks`` below ``max_connections``.
"""

from __future__ import annotations

from psycopg import AsyncConnection
from psycopg.rows import dict_row
from psycopg_pool import AsyncConnectionPool

from .config import Settings

_pool: AsyncConnectionPool | None = None


async def new_pool(settings: Settings) -> AsyncConnectionPool:
    """A private pool (workers, run-task): opened and closed by the caller."""
    pool = AsyncConnectionPool(
        settings.conninfo(),
        open=False,
        min_size=1,
        max_size=settings.db_pool_max,
        kwargs={"autocommit": True, "prepare_threshold": None, "row_factory": dict_row},
    )
    await pool.open(wait=True, timeout=30)
    return pool


async def open_pool(settings: Settings) -> AsyncConnectionPool:
    """The API process pool, reachable through get_pool() (MCP tools)."""
    global _pool
    if _pool is None:
        _pool = await new_pool(settings)
    return _pool


def get_pool() -> AsyncConnectionPool:
    if _pool is None:
        raise RuntimeError("database pool is not open")
    return _pool


async def close_pool() -> None:
    global _pool
    if _pool is not None:
        await _pool.close()
        _pool = None


async def connect_once(conninfo: str) -> AsyncConnection:
    return await AsyncConnection.connect(conninfo, autocommit=True, row_factory=dict_row)
