"""Oracle connection pool and the per-request connection dependency."""
from collections.abc import Iterator

import oracledb
from fastapi import Request

from .config import settings

_pool: oracledb.ConnectionPool | None = None


def open_pool() -> None:
    """Create the pool once, when the app starts."""
    global _pool
    _pool = oracledb.create_pool(
        user=settings.oracle_user,
        password=settings.oracle_password,
        dsn=settings.dsn,
        min=1,
        max=4,
        increment=1,
    )


def close_pool() -> None:
    global _pool
    if _pool is not None:
        _pool.close(force=True)
        _pool = None


def get_conn(request: Request) -> Iterator[oracledb.Connection]:
    """FastAPI dependency: borrow a connection for one request, then give it back.

    The request's correlation id is handed to PKG_DM_UTIL first, so every audit
    row and incident written during this request carries the same id.
    """
    if _pool is None:
        raise RuntimeError("Database pool is not open")
    conn = _pool.acquire()
    try:
        with conn.cursor() as cur:
            cur.callproc("PKG_DM_UTIL.SET_CORRELATION_ID_PRC", [request.state.correlation_id])
        yield conn
    finally:
        _pool.release(conn)
