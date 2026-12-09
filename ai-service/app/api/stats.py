"""Overview figures for the dashboard's first screen."""
import oracledb
from fastapi import APIRouter, Depends

from ..db import get_conn
from ..plsql import rows

router = APIRouter(prefix="/api", tags=["stats"])


@router.get("/stats/overview", summary="Totals across all batches, for the dashboard")
def overview(conn: oracledb.Connection = Depends(get_conn)):
    with conn.cursor() as cur:
        cur.execute(
            """select count(*) as batches,
                      nvl(sum(staged_rows), 0)    as records,
                      nvl(sum(rows_processed), 0) as loaded,
                      nvl(sum(rows_warning), 0)   as warnings,
                      nvl(sum(rows_invalid), 0)   as invalid,
                      nvl(sum(rows_duplicate), 0) as duplicates,
                      nvl(sum(rows_failed), 0)    as failed
                 from dm_batch_summary_v""")
        totals = rows(cur)[0]

        cur.execute("select count(*) from dm_customer_master")
        totals["customers"] = cur.fetchone()[0]
        cur.execute("select count(*) from dm_database_incident where incident_status in ('OPEN', 'ANALYZING')")
        totals["open_incidents"] = cur.fetchone()[0]
        cur.execute("select count(*) from dm_duplicate_group where group_status = 'PENDING'")
        totals["pending_reviews"] = cur.fetchone()[0]

        cur.execute("""select batch_status, count(*) as batches
                         from dm_batch_master group by batch_status order by 2 desc""")
        by_status = rows(cur)

        cur.execute(
            """select vr.rule_code, vr.rule_name, vr.severity, count(*) as findings
                 from dm_validation_result r join dm_validation_rule vr on vr.rule_id = r.rule_id
                group by vr.rule_code, vr.rule_name, vr.severity
                order by findings desc""")
        by_rule = rows(cur)

        cur.execute(
            """select batch_id, batch_name, batch_status, staged_rows, rows_processed,
                      rows_invalid, rows_duplicate, success_pct, created_date
                 from dm_batch_summary_v order by batch_id desc fetch first 10 rows only""")
        recent = rows(cur)

    return {"totals": totals, "batches_by_status": by_status, "findings_by_rule": by_rule,
            "recent_batches": recent}
