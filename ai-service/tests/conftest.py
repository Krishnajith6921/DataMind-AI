"""Shared test setup: a client for the app, and cleanup of every TEST_API batch."""
import sys
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))  # make "app" importable

from app import db  # noqa: E402
from app.main import app  # noqa: E402

TEST_PREFIX = "TEST_API"


def _delete_test_batches() -> None:
    """Remove all data created by batches whose name starts with TEST_API."""
    conn = db._pool.acquire()  # noqa: SLF001 - test-only access to the pool
    try:
        with conn.cursor() as cur:
            cur.execute("select batch_id from dm_batch_master where batch_name like :p", p=TEST_PREFIX + "%")
            ids = [r[0] for r in cur]
            for b in ids:
                cur.execute("delete from dm_audit_log where object_name = 'DM_DUPLICATE_GROUP' and object_id in "
                            "(select to_char(group_id) from dm_duplicate_group where batch_id = :b)", b=b)
                cur.execute("delete from dm_duplicate_member where group_id in "
                            "(select group_id from dm_duplicate_group where batch_id = :b)", b=b)
                for table, column in [("dm_duplicate_group", "batch_id"), ("dm_validation_result", "batch_id"),
                                      ("dm_customer_master", "source_batch_id"), ("dm_staging_customer", "batch_id"),
                                      ("dm_batch_details", "batch_id"), ("dm_database_incident", "batch_id")]:
                    cur.execute(f"delete from {table} where {column} = :b", b=b)
                cur.execute("delete from dm_audit_log where object_name = 'DM_BATCH_MASTER' and object_id = :b",
                            b=str(b))
                cur.execute("delete from dm_batch_master where batch_id = :b", b=b)
        conn.commit()
    finally:
        db._pool.release(conn)  # noqa: SLF001


@pytest.fixture(scope="session")
def client():
    with TestClient(app) as test_client:   # "with" runs the app's startup: opens the pool
        _delete_test_batches()             # leftovers from an interrupted earlier run
        yield test_client
        _delete_test_batches()
