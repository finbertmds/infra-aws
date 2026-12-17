"""TiDB (MySQL protocol) client built on PyMySQL.

- TLS is mandatory by default and the server certificate *and* hostname are verified.
- Connection establishment is retried with exponential backoff (transient network errors,
  TiDB rolling restarts). Statements are not blindly retried: callers use idempotent SQL
  and rerun the step instead.
- Autocommit is on; multi-statement units of work use :meth:`transaction`.
"""
from __future__ import annotations

import time
from contextlib import contextmanager
from typing import Any, Callable, Dict, Iterator, List, Optional, Sequence

from .exceptions import DatabaseError
from .logger import get_logger

log = get_logger("etl.tidb")


def connect_pymysql(secret: Dict[str, Any], *, ca_path: Optional[str] = None, tls: bool = True,
                    connect_timeout: int = 10, read_timeout: int = 600, write_timeout: int = 600):
    import pymysql  # packaged as a wheel with the job

    kwargs: Dict[str, Any] = dict(
        host=secret["host"],
        port=int(secret.get("port", 4000)),
        user=secret["username"],
        password=secret["password"],
        database=secret.get("dbname"),
        charset="utf8mb4",
        autocommit=True,
        connect_timeout=connect_timeout,
        read_timeout=read_timeout,
        write_timeout=write_timeout,
        init_command="SET SESSION time_zone = '+09:00'",
    )
    if tls:
        # ssl_verify_* make PyMySQL build an SSL context; without ssl_ca it uses the
        # platform trust store (ssl.create_default_context). Do NOT pass ssl={}: an empty
        # dict silently disables TLS in PyMySQL.
        kwargs.update(ssl_verify_cert=True, ssl_verify_identity=True)
        if ca_path:
            kwargs["ssl_ca"] = ca_path
    return pymysql.connect(**kwargs)


def _is_transient(exc: BaseException) -> bool:
    try:
        import pymysql
    except ImportError:  # pragma: no cover
        return False
    if isinstance(exc, pymysql.err.OperationalError):
        code = exc.args[0] if exc.args else None
        # 2003/2006/2013: connection errors, 9001-9007: TiDB/TiKV/PD temporarily unavailable,
        # 8027/8028: schema changed during transaction.
        return code in (2003, 2006, 2013, 1205, 9001, 9002, 9003, 9004, 9005, 9006, 9007, 8027, 8028)
    return isinstance(exc, (ConnectionError, TimeoutError))


class TiDBClient:
    def __init__(self, connect: Callable[[], Any], *, retries: int = 4, backoff_seconds: float = 2.0,
                 sleep: Callable[[float], None] = time.sleep):
        self._connect = connect
        self._retries = retries
        self._backoff = backoff_seconds
        self._sleep = sleep
        self._conn = None

    # ---------------------------------------------------------------- connection
    @property
    def conn(self):
        if self._conn is None:
            self._conn = self._open()
        return self._conn

    def _open(self):
        attempt = 0
        while True:
            try:
                return self._connect()
            except Exception as exc:  # noqa: BLE001 - classified below
                attempt += 1
                if attempt > self._retries or not _is_transient(exc):
                    raise DatabaseError(f"cannot connect to TiDB: {type(exc).__name__}") from exc
                wait = self._backoff * (2 ** (attempt - 1))
                log.warning("tidb connect failed, retrying", ctx={"attempt": attempt, "wait_s": wait})
                self._sleep(wait)

    def close(self) -> None:
        if self._conn is not None:
            try:
                self._conn.close()
            finally:
                self._conn = None

    def reconnect(self) -> None:
        self.close()
        _ = self.conn

    # ---------------------------------------------------------------- statements
    def execute(self, sql: str, params: Optional[Sequence[Any]] = None) -> int:
        try:
            with self.conn.cursor() as cur:
                return cur.execute(sql, params)
        except DatabaseError:
            raise
        except Exception as exc:  # noqa: BLE001
            raise DatabaseError(f"SQL failed: {type(exc).__name__}: {exc}") from exc

    def query(self, sql: str, params: Optional[Sequence[Any]] = None) -> List[tuple]:
        try:
            with self.conn.cursor() as cur:
                cur.execute(sql, params)
                return list(cur.fetchall())
        except Exception as exc:  # noqa: BLE001
            raise DatabaseError(f"SQL failed: {type(exc).__name__}: {exc}") from exc

    def query_one(self, sql: str, params: Optional[Sequence[Any]] = None) -> Optional[tuple]:
        rows = self.query(sql, params)
        return rows[0] if rows else None

    def executemany(self, sql: str, rows: Sequence[Sequence[Any]]) -> int:
        if not rows:
            return 0
        try:
            with self.conn.cursor() as cur:
                # PyMySQL rewrites INSERT ... VALUES into one multi-row statement.
                return cur.executemany(sql, rows)
        except Exception as exc:  # noqa: BLE001
            raise DatabaseError(f"batch insert failed: {type(exc).__name__}: {exc}") from exc

    @contextmanager
    def transaction(self) -> Iterator["TiDBClient"]:
        conn = self.conn
        conn.begin()
        try:
            yield self
            conn.commit()
        except BaseException:
            try:
                conn.rollback()
            except Exception:  # noqa: BLE001 - keep the original error
                log.error("rollback failed")
            raise
