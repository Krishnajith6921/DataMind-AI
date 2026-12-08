"""Run the whole DataMind pipeline for one customers JSON file.

  create batch -> import -> validate -> detect duplicates -> load to master

Each step calls the PL/SQL package procedure and stops if it reports an error.
Prints the time per step and the final batch summary.

Usage (from the project root):
  .venv/Scripts/python tools/run_pipeline.py sample-data/customers.json
  .venv/Scripts/python tools/run_pipeline.py --batch-id 58          # continue an existing batch
"""
import argparse
import sys
import time
from pathlib import Path

import oracledb

sys.path.insert(0, str(Path(__file__).resolve().parent))
from load_customers_json import connect  # noqa: E402  (shared .env connection helper)


def call(cur, proc: str, args: list) -> None:
    """Call a PKG_DM_ procedure whose last two parameters are P_ERR_STATUS / P_ERR_MSG."""
    status, msg = cur.var(int), cur.var(str)
    started = time.perf_counter()
    cur.callproc(proc, args + [status, msg])
    seconds = time.perf_counter() - started
    if status.getvalue() != 0:
        raise SystemExit(f"{proc} failed: {msg.getvalue()}")
    print(f"  {proc:<48} ok  {seconds:6.2f} s")


def batch_status(cur, batch_id: int) -> str:
    cur.execute("select batch_status from dm_batch_master where batch_id = :b", b=batch_id)
    row = cur.fetchone()
    if not row:
        raise SystemExit(f"Batch {batch_id} not found")
    return row[0]


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("json_file", nargs="?", type=Path, help="customers JSON file (new batch)")
    parser.add_argument("--batch-id", type=int, help="continue an existing batch instead")
    parser.add_argument("--batch-name", help="name for a new batch")
    args = parser.parse_args()
    if not args.json_file and not args.batch_id:
        parser.error("give a JSON file or --batch-id")

    with connect() as conn, conn.cursor() as cur:
        if args.batch_id:
            batch_id = args.batch_id
        else:
            name = args.batch_name or f"{args.json_file.name} {time.strftime('%Y-%m-%d %H:%M:%S')}"
            bid = cur.var(int)
            call(cur, "PKG_DM_BATCH.CREATE_BATCH_PRC", [name, "SAMPLE_FILE", args.json_file.name, bid])
            batch_id = bid.getvalue()
            clob = conn.createlob(oracledb.DB_TYPE_CLOB, args.json_file.read_text(encoding="utf-8"))
            call(cur, "PKG_DM_INGESTION.IMPORT_CUSTOMER_DATA_PRC", [batch_id, clob])

        print(f"Batch {batch_id}")
        # run only the steps this batch still needs
        if batch_status(cur, batch_id) == "UPLOADED":
            call(cur, "PKG_DM_VALIDATION.VALIDATE_BATCH_PRC", [batch_id])
            call(cur, "PKG_DM_DUPLICATE.DETECT_BATCH_DUPLICATES_PRC", [batch_id])
        if batch_status(cur, batch_id) == "READY":
            call(cur, "PKG_DM_INGESTION.PROCESS_CUSTOMER_BATCH_PRC", [batch_id])

        result = cur.var(oracledb.DB_TYPE_CURSOR)
        cur.callproc("PKG_DM_BATCH.GET_BATCH_SUMMARY_PRC", [batch_id, result])
        summary = result.getvalue()
        row = dict(zip([d[0] for d in summary.description], summary.fetchone()))
        print("Summary")
        for key in ("BATCH_STATUS", "STAGED_ROWS", "ROWS_PROCESSED", "ROWS_INVALID", "ROWS_DUPLICATE",
                    "ROWS_FAILED", "VALIDATION_ERRORS", "VALIDATION_WARNINGS", "SUCCESS_PCT"):
            print(f"  {key:<20} {row[key]}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
