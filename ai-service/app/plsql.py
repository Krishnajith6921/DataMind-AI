"""Helpers for calling the PKG_DM_ procedures and reading cursors."""
from typing import Any

import oracledb
from fastapi import HTTPException


def http_status_for(message: str) -> int:
    """Turn a P_ERR_MSG into an HTTP status code.

    ORA-...            unexpected database error (already logged as an incident) -> 500
    '... not found'    -> 404
    wrong state        ('Only READY batches ...', 'not allowed', 'already ...') -> 409
    anything else      bad input -> 400
    """
    text = message or ""
    if text.startswith("ORA-"):
        return 500
    if "not found" in text:
        return 404
    if text.startswith("Only ") or "not allowed" in text or "already" in text or "can only be" in text:
        return 409
    return 400


def call_with(cur: oracledb.Cursor, procedure: str, args: list) -> None:
    """Call a procedure whose last two parameters are P_ERR_STATUS / P_ERR_MSG,
    on a cursor you already have (use this when args contain OUT variables made
    with cur.var()). Raises HTTPException with the procedure's own message."""
    status, message = cur.var(int), cur.var(str)
    cur.callproc(procedure, args + [status, message])
    if status.getvalue() != 0:
        text = message.getvalue() or "Unknown error"
        code = http_status_for(text)
        if code == 500:
            text = f"Unexpected database error (logged as an incident): {text}"
        raise HTTPException(status_code=code, detail=text)


def call(conn: oracledb.Connection, procedure: str, args: list) -> None:
    """Same as call_with, on a fresh cursor (for procedures with only IN parameters)."""
    with conn.cursor() as cur:
        call_with(cur, procedure, args)


def rows(cursor: oracledb.Cursor) -> list[dict[str, Any]]:
    """All rows of a cursor as dicts with lower-case keys."""
    columns = [d[0].lower() for d in cursor.description]
    return [dict(zip(columns, row)) for row in cursor]
