"""Load a customers JSON file into DataMind AI through the PL/SQL packages.

Creates a batch, imports the file with PKG_DM_INGESTION.IMPORT_CUSTOMER_DATA_PRC
and prints the batch summary (read through a SYS_REFCURSOR).

Connection settings come from the project's .env file.

Usage (from the project root):
  .venv/Scripts/python tools/load_customers_json.py sample-data/customers.json
  .venv/Scripts/python tools/load_customers_json.py sample-data/customers.json --batch-name "Nov customers"
"""
import argparse
import sys
import time
from pathlib import Path

import oracledb

PROJECT_ROOT = Path(__file__).resolve().parent.parent


def read_env(path: Path) -> dict:
    """Minimal .env reader: KEY=VALUE lines, # comments ignored."""
    settings = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if line and not line.startswith("#") and "=" in line:
            key, _, value = line.partition("=")
            settings[key.strip()] = value.strip()
    return settings


def connect() -> oracledb.Connection:
    env = read_env(PROJECT_ROOT / ".env")
    return oracledb.connect(
        user=env["ORACLE_USER"],
        password=env["ORACLE_PASSWORD"],
        dsn=f'{env["ORACLE_HOST"]}:{env["ORACLE_PORT"]}/{env["ORACLE_SERVICE"]}',
    )


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("json_file", type=Path, help="path to a customers JSON file")
    parser.add_argument("--batch-name", help="batch name (default: file name + time)")
    parser.add_argument("--source", default="SAMPLE_FILE", help="source name (default SAMPLE_FILE)")
    args = parser.parse_args()

    data = args.json_file.read_text(encoding="utf-8")
    batch_name = args.batch_name or f"{args.json_file.name} {time.strftime('%Y-%m-%d %H:%M:%S')}"

    with connect() as conn, conn.cursor() as cur:
        # 1. Create the batch (OUT parameters are cursor.var objects)
        batch_id, status, msg = cur.var(int), cur.var(int), cur.var(str)
        cur.callproc("PKG_DM_BATCH.CREATE_BATCH_PRC",
                     [batch_name, args.source, args.json_file.name, batch_id, status, msg])
        if status.getvalue() != 0:
            print(f"Create batch failed: {msg.getvalue()}")
            return 1
        print(f"Created batch {batch_id.getvalue()}: {batch_name}")

        # 2. Import the JSON (passed as a CLOB)
        clob = conn.createlob(oracledb.DB_TYPE_CLOB, data)
        started = time.perf_counter()
        cur.callproc("PKG_DM_INGESTION.IMPORT_CUSTOMER_DATA_PRC",
                     [batch_id.getvalue(), clob, status, msg])
        seconds = time.perf_counter() - started
        if status.getvalue() != 0:
            print(f"Import failed: {msg.getvalue()}")
            return 1

        # 3. Read the summary through the SYS_REFCURSOR
        result = cur.var(oracledb.DB_TYPE_CURSOR)
        cur.callproc("PKG_DM_BATCH.GET_BATCH_SUMMARY_PRC", [batch_id.getvalue(), result])
        summary_cursor = result.getvalue()
        columns = [d[0] for d in summary_cursor.description]
        row = dict(zip(columns, summary_cursor.fetchone()))

        print(f"Imported in {seconds:.2f} s ({row['STAGED_ROWS'] / seconds:,.0f} rows/s)")
        for key in ("BATCH_STATUS", "TOTAL_RECORDS", "STAGED_ROWS", "ROWS_NEW", "NEXT_ALLOWED_STATUSES"):
            print(f"  {key:<22} {row[key]}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
