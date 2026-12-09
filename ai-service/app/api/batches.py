"""Batch endpoints: create, upload, run each pipeline step, and read results.

Every write goes through a PKG_DM_ procedure; reads use the procedures'
cursors or simple SELECTs on the project's own tables and views.
"""
import json
import time
from typing import Any

import oracledb
from fastapi import APIRouter, Depends, File, Form, HTTPException, Query, UploadFile, status
from pydantic import BaseModel, Field

from ..config import settings
from ..csv_convert import csv_to_customers_json
from ..db import get_conn
from ..plsql import call, call_with, rows

router = APIRouter(prefix="/api", tags=["batches"])


# ---------------------------------------------------------------- models
class BatchCreate(BaseModel):
    batch_name: str = Field(..., examples=["November customers"])
    source_name: str = Field("API_UPLOAD", examples=["CRM_EXPORT"])
    source_file_name: str | None = Field(None, examples=["customers.csv"])


class StatusChange(BaseModel):
    status: str = Field(..., examples=["CANCELLED"])


class GroupReview(BaseModel):
    decision: str = Field(..., examples=["REJECTED"],
                          description="CONFIRMED = same customer, REJECTED = different customers")
    note: str | None = Field(None, max_length=500, examples=["Different people, shared family email"])
    reviewed_by: str | None = Field(None, max_length=100, examples=["Krishnajith"])


# ---------------------------------------------------------------- helpers
def batch_summary(conn: oracledb.Connection, batch_id: int) -> dict[str, Any]:
    """One row of DM_BATCH_SUMMARY_V via PKG_DM_BATCH.GET_BATCH_SUMMARY_PRC; 404 if missing."""
    with conn.cursor() as cur:
        result = cur.var(oracledb.DB_TYPE_CURSOR)
        cur.callproc("PKG_DM_BATCH.GET_BATCH_SUMMARY_PRC", [batch_id, result])
        found = rows(result.getvalue())
    if not found:
        raise HTTPException(status_code=404, detail=f"Batch {batch_id} not found")
    return found[0]


def create_batch(conn: oracledb.Connection, name: str, source: str, file_name: str | None) -> int:
    with conn.cursor() as cur:
        batch_id = cur.var(int)   # OUT parameter: made on the same cursor that runs the call
        call_with(cur, "PKG_DM_BATCH.CREATE_BATCH_PRC", [name, source, file_name, batch_id])
        return batch_id.getvalue()


def read_upload(file: UploadFile) -> str:
    """Uploaded .json or .csv -> customers JSON text. Raises 400/413 on bad files."""
    limit = settings.max_upload_mb * 1024 * 1024
    data = file.file.read(limit + 1)
    if len(data) > limit:
        raise HTTPException(status_code=413, detail=f"File is larger than {settings.max_upload_mb} MB")
    if not data:
        raise HTTPException(status_code=400, detail="File is empty")

    name = (file.filename or "").lower()
    try:
        if name.endswith(".csv"):
            return csv_to_customers_json(data)
        if name.endswith(".json"):
            return data.decode("utf-8-sig")
    except (ValueError, UnicodeDecodeError) as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc
    raise HTTPException(status_code=400, detail="Upload a .json or .csv file")


def import_text(conn: oracledb.Connection, batch_id: int, text: str) -> None:
    clob = conn.createlob(oracledb.DB_TYPE_CLOB, text)
    call(conn, "PKG_DM_INGESTION.IMPORT_CUSTOMER_DATA_PRC", [batch_id, clob])


# ---------------------------------------------------------------- batches
@router.get("/batches", summary="List batches, newest first")
def list_batches(
    status_filter: str | None = Query(None, alias="status", examples=["COMPLETED"]),
    limit: int = Query(50, ge=1, le=500),
    conn: oracledb.Connection = Depends(get_conn),
):
    with conn.cursor() as cur:
        cur.execute(
            """select batch_id, batch_name, source_name, source_file_name, batch_status,
                      staged_rows, rows_processed, rows_valid, rows_warning, rows_invalid,
                      rows_duplicate, rows_failed, success_pct, created_date, end_date,
                      duration_seconds, processing_seconds, next_allowed_statuses
                 from dm_batch_summary_v
                where (:s is null or batch_status = upper(:s))
                order by batch_id desc
                fetch first :n rows only""",
            s=status_filter, n=limit,
        )
        return rows(cur)


@router.post("/batches", status_code=status.HTTP_201_CREATED, summary="Create an empty batch")
def create(body: BatchCreate, conn: oracledb.Connection = Depends(get_conn)):
    batch_id = create_batch(conn, body.batch_name, body.source_name, body.source_file_name)
    return batch_summary(conn, batch_id)


@router.get("/batches/{batch_id}", summary="Batch summary: counts, dates, next allowed statuses")
def get_batch(batch_id: int, conn: oracledb.Connection = Depends(get_conn)):
    return batch_summary(conn, batch_id)


@router.post("/batches/{batch_id}/upload", summary="Upload a .json or .csv file into a CREATED batch")
def upload(batch_id: int, file: UploadFile = File(...), conn: oracledb.Connection = Depends(get_conn)):
    import_text(conn, batch_id, read_upload(file))
    return batch_summary(conn, batch_id)


@router.post("/batches/{batch_id}/validate", summary="Run the validation rules (UPLOADED -> READY)")
def validate(batch_id: int, conn: oracledb.Connection = Depends(get_conn)):
    call(conn, "PKG_DM_VALIDATION.VALIDATE_BATCH_PRC", [batch_id])
    return batch_summary(conn, batch_id)


@router.post("/batches/{batch_id}/detect-duplicates", summary="Find duplicate groups (batch stays READY)")
def detect_duplicates(batch_id: int, conn: oracledb.Connection = Depends(get_conn)):
    call(conn, "PKG_DM_DUPLICATE.DETECT_BATCH_DUPLICATES_PRC", [batch_id])
    return batch_summary(conn, batch_id)


@router.post("/batches/{batch_id}/process", summary="Load clean rows into the customer master")
def process(batch_id: int, conn: oracledb.Connection = Depends(get_conn)):
    call(conn, "PKG_DM_INGESTION.PROCESS_CUSTOMER_BATCH_PRC", [batch_id])
    return batch_summary(conn, batch_id)


@router.post("/batches/{batch_id}/retry", summary="Retry a FAILED or PARTIAL batch")
def retry(batch_id: int, conn: oracledb.Connection = Depends(get_conn)):
    call(conn, "PKG_DM_BATCH.RETRY_FAILED_BATCH_PRC", [batch_id])
    return batch_summary(conn, batch_id)


@router.post("/batches/{batch_id}/status", summary="Move a batch to another allowed status, e.g. CANCELLED")
def change_status(batch_id: int, body: StatusChange, conn: oracledb.Connection = Depends(get_conn)):
    call(conn, "PKG_DM_BATCH.UPDATE_BATCH_STATUS_PRC", [batch_id, body.status])
    return batch_summary(conn, batch_id)


# ---------------------------------------------------------------- results
@router.get("/batches/{batch_id}/errors", summary="Validation findings, with counts per rule")
def errors(
    batch_id: int,
    severity: str | None = Query(None, examples=["ERROR"]),
    limit: int = Query(100, ge=1, le=1000),
    offset: int = Query(0, ge=0),
    conn: oracledb.Connection = Depends(get_conn),
):
    batch_summary(conn, batch_id)  # 404 if the batch does not exist
    with conn.cursor() as cur:
        cur.execute(
            """select vr.rule_code, vr.rule_name, r.severity, count(*) as findings
                 from dm_validation_result r join dm_validation_rule vr on vr.rule_id = r.rule_id
                where r.batch_id = :b
                group by vr.rule_code, vr.rule_name, r.severity, vr.rule_priority
                order by vr.rule_priority""", b=batch_id)
        by_rule = rows(cur)
        cur.execute(
            """select count(*) from dm_validation_result
                where batch_id = :b and (:sev is null or severity = upper(:sev))""",
            b=batch_id, sev=severity)
        total = cur.fetchone()[0]
        cur.execute(
            """select s.source_row_no, s.customer_code, s.customer_name, s.record_status,
                      vr.rule_code, r.severity, r.error_message
                 from dm_validation_result r
                 join dm_staging_customer s on s.staging_id = r.staging_id
                 join dm_validation_rule vr on vr.rule_id = r.rule_id
                where r.batch_id = :b and (:sev is null or r.severity = upper(:sev))
                order by s.source_row_no, vr.rule_priority
               offset :off rows fetch next :lim rows only""",
            b=batch_id, sev=severity, off=offset, lim=limit)
        items = rows(cur)
    return {"batch_id": batch_id, "total": total, "by_rule": by_rule, "items": items}


@router.get("/batches/{batch_id}/steps", summary="Step history: every run of upload, validate, deduplicate, process")
def steps(batch_id: int, conn: oracledb.Connection = Depends(get_conn)):
    batch_summary(conn, batch_id)
    with conn.cursor() as cur:
        cur.execute(
            """select step_name, attempt_no, step_status, start_date, end_date,
                      processed_count, success_count, failed_count, error_message,
                      round(extract(day    from (end_date - start_date)) * 86400
                          + extract(hour   from (end_date - start_date)) * 3600
                          + extract(minute from (end_date - start_date)) * 60
                          + extract(second from (end_date - start_date)), 3) as seconds
                 from dm_batch_details
                where batch_id = :b
                order by start_date, detail_id""", b=batch_id)
        return {"batch_id": batch_id, "items": rows(cur)}


@router.get("/batches/{batch_id}/rows", summary="Staged rows, optionally filtered by record status")
def staged_rows(
    batch_id: int,
    record_status: str | None = Query(None, examples=["INVALID"]),
    limit: int = Query(100, ge=1, le=1000),
    offset: int = Query(0, ge=0),
    conn: oracledb.Connection = Depends(get_conn),
):
    batch_summary(conn, batch_id)
    with conn.cursor() as cur:
        cur.execute(
            """select source_row_no, customer_code, customer_name, email, phone, customer_type,
                      date_of_birth, record_status, processed_date
                 from dm_staging_customer
                where batch_id = :b and (:st is null or record_status = upper(:st))
                order by source_row_no
               offset :off rows fetch next :lim rows only""",
            b=batch_id, st=record_status, off=offset, lim=limit)
        return {"batch_id": batch_id, "items": rows(cur)}


@router.get("/batches/{batch_id}/duplicates", summary="Duplicate groups with members and match evidence")
def duplicates(batch_id: int, conn: oracledb.Connection = Depends(get_conn)):
    batch_summary(conn, batch_id)
    with conn.cursor() as cur:
        result = cur.var(oracledb.DB_TYPE_CURSOR)
        cur.callproc("PKG_DM_DUPLICATE.GET_DUPLICATE_GROUPS_PRC", [batch_id, result])
        members = rows(result.getvalue())

    groups: dict[int, dict[str, Any]] = {}
    for m in members:
        group = groups.setdefault(m["group_id"], {
            "group_id": m["group_id"], "match_type": m["match_type"],
            "match_score": m["match_score"], "group_status": m["group_status"],
            "reviewed_by": m["reviewed_by"], "reviewed_date": m["reviewed_date"],
            "review_note": m["review_note"], "members": []})
        group["members"].append({
            "member_role": m["member_role"], "member_source": m["member_source"],
            "member_score": m["member_score"],
            # Oracle 23ai already returns IS JSON columns as dicts; older versions return text
            "match_evidence": json.loads(m["match_evidence"]) if isinstance(m["match_evidence"], str)
                              else m["match_evidence"],
            "source_row_no": m["source_row_no"], "record_status": m["record_status"],
            "customer_id": m["customer_id"], "customer_code": m["customer_code"],
            "customer_name": m["customer_name"], "email": m["email"], "phone": m["phone"],
            "date_of_birth": m["date_of_birth"]})
    return {"batch_id": batch_id, "group_count": len(groups), "groups": list(groups.values())}


@router.post("/duplicate-groups/{group_id}/review",
             summary="Decide a duplicate group: CONFIRMED (same customer) or REJECTED (different customers)")
def review_group(group_id: int, body: GroupReview, conn: oracledb.Connection = Depends(get_conn)):
    with conn.cursor() as cur:
        released, loaded, failed = cur.var(int), cur.var(int), cur.var(int)
        call_with(cur, "PKG_DM_DUPLICATE.REVIEW_GROUP_PRC",
                  [group_id, body.decision, body.reviewed_by or "dashboard", body.note, released, loaded, failed])
        cur.execute("select batch_id, group_status from dm_duplicate_group where group_id = :g", g=group_id)
        batch_id, group_status = cur.fetchone()
    return {"group_id": group_id, "group_status": group_status,
            "rows_released": released.getvalue(), "rows_loaded": loaded.getvalue(),
            "rows_failed": failed.getvalue(), "batch": batch_summary(conn, batch_id)}


# ---------------------------------------------------------------- one click
@router.post("/pipeline/run", tags=["pipeline"], summary="Upload a file and run every step in order")
def run_pipeline(
    file: UploadFile = File(...),
    batch_name: str | None = Form(None),
    source_name: str = Form("API_UPLOAD"),
    conn: oracledb.Connection = Depends(get_conn),
):
    text = read_upload(file)
    name = batch_name or f"{file.filename} {time.strftime('%Y-%m-%d %H:%M:%S')}"
    batch_id = create_batch(conn, name, source_name, file.filename)

    steps: list[dict[str, Any]] = []
    plan = [
        ("import", lambda: import_text(conn, batch_id, text)),
        ("validate", lambda: call(conn, "PKG_DM_VALIDATION.VALIDATE_BATCH_PRC", [batch_id])),
        ("detect_duplicates", lambda: call(conn, "PKG_DM_DUPLICATE.DETECT_BATCH_DUPLICATES_PRC", [batch_id])),
        ("process", lambda: call(conn, "PKG_DM_INGESTION.PROCESS_CUSTOMER_BATCH_PRC", [batch_id])),
    ]
    for step_name, run in plan:
        started = time.perf_counter()
        try:
            run()
        except HTTPException as exc:
            # tell the caller which batch and which step, so they can look or retry
            raise HTTPException(status_code=exc.status_code, detail={
                "message": exc.detail, "batch_id": batch_id, "failed_step": step_name, "steps": steps}) from exc
        steps.append({"step": step_name, "seconds": round(time.perf_counter() - started, 3)})

    return {"batch_id": batch_id, "steps": steps, "summary": batch_summary(conn, batch_id)}
