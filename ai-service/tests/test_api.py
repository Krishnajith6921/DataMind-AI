"""API tests against the real local database.

Run from the project root:
  .venv/Scripts/python -m pytest ai-service/tests -v
"""
import json

from app.csv_convert import csv_to_customers_json

import pytest

CUSTOMERS = {"customers": [
    {"customer_code": "TA01", "customer_name": "Api Asha", "email": "api.asha@mail.in",
     "phone": "+91 98700 00001", "customer_type": "RETAIL", "date_of_birth": "1990-05-17"},
    {"customer_code": "TA02", "customer_name": "API  ASHA", "email": "Api.Asha@mail.in",
     "phone": "9870000001", "customer_type": "RETAIL", "date_of_birth": "1990-05-17"},
    {"customer_code": "TA03", "customer_name": "Bad Mail", "email": "x@y",
     "phone": "9870000003", "customer_type": "SME", "date_of_birth": "1991-01-01"},
    {"customer_code": "TA04", "customer_name": "Api Ravi", "email": "api.ravi@mail.in",
     "phone": "9870000004", "customer_type": "SME", "date_of_birth": "1980-01-01"},
]}

CSV = (
    "customer_code,customer_name,email,phone,customer_type,date_of_birth\n"
    'TC01,"O\'Brien, Sean",sean.csv@mail.in,9870000011,CORPORATE,1985-03-03\n'
    "TC02,Csv Meera,meera.csv@mail.in,N/A,SME,1986-04-04\n"
    "TC03,,blank.csv@mail.in,9870000013,SME,1987-05-05\n"
)


def json_file(data=CUSTOMERS):
    return {"file": ("customers.json", json.dumps(data).encode(), "application/json")}


# ------------------------------------------------------------------ basics
def test_health(client):
    r = client.get("/api/health")
    assert r.status_code == 200
    assert r.json()["status"] == "ok"
    assert "Oracle" in r.json()["database"]


def test_correlation_id_is_echoed_or_created(client):
    assert client.get("/api/health", headers={"X-Correlation-ID": "req-123"}).headers["X-Correlation-ID"] == "req-123"
    generated = client.get("/api/health").headers["X-Correlation-ID"]
    assert len(generated) == 32
    # unsafe ids are replaced, not passed to the database
    assert client.get("/api/health", headers={"X-Correlation-ID": "bad id;drop"}).headers["X-Correlation-ID"] != "bad id;drop"


# ------------------------------------------------------------------ step by step
def test_full_flow_step_by_step(client):
    r = client.post("/api/batches", json={"batch_name": "TEST_API step flow", "source_name": "TEST"})
    assert r.status_code == 201
    batch = r.json()
    batch_id = batch["batch_id"]
    assert batch["batch_status"] == "CREATED"
    assert "UPLOADED" in batch["next_allowed_statuses"]

    r = client.post(f"/api/batches/{batch_id}/upload", files=json_file())
    assert r.status_code == 200, r.text
    assert r.json()["batch_status"] == "UPLOADED"
    assert r.json()["staged_rows"] == 4

    r = client.post(f"/api/batches/{batch_id}/upload", files=json_file())
    assert r.status_code == 409          # cannot load the same batch twice
    assert "CREATED batch" in r.json()["detail"]

    r = client.post(f"/api/batches/{batch_id}/validate")
    assert r.status_code == 200
    assert r.json()["batch_status"] == "READY"
    assert r.json()["rows_invalid"] == 1

    r = client.get(f"/api/batches/{batch_id}/errors")
    body = r.json()
    assert body["total"] == 1
    assert body["items"][0]["rule_code"] == "CUST_EMAIL_FORMAT"
    assert body["items"][0]["error_message"] == "Email address is not valid (value: x@y)"
    assert body["by_rule"][0]["findings"] == 1

    r = client.post(f"/api/batches/{batch_id}/detect-duplicates")
    assert r.status_code == 200
    assert r.json()["rows_duplicate"] == 1

    dup = client.get(f"/api/batches/{batch_id}/duplicates").json()
    assert dup["group_count"] == 1
    members = dup["groups"][0]["members"]
    assert [m["member_role"] for m in members] == ["ORIGINAL", "CANDIDATE"]
    assert members[1]["member_score"] == 100
    assert members[1]["match_evidence"] == {"matched_with": "row 1", "name": True, "email": True,
                                            "phone": True, "dob": True}

    r = client.post(f"/api/batches/{batch_id}/process")
    assert r.status_code == 200
    summary = r.json()
    assert summary["batch_status"] == "COMPLETED"
    assert summary["rows_processed"] == 2

    rows = client.get(f"/api/batches/{batch_id}/rows", params={"record_status": "processed"}).json()["items"]
    assert [x["customer_code"] for x in rows] == ["TA01", "TA04"]

    history = client.get(f"/api/batches/{batch_id}/steps").json()["items"]
    assert [s["step_name"] for s in history] == ["UPLOAD", "VALIDATE", "DEDUPLICATE", "PROCESS"]
    assert all(s["step_status"] == "COMPLETED" and s["seconds"] >= 0 for s in history)

    r = client.post(f"/api/batches/{batch_id}/process")
    assert r.status_code == 409          # COMPLETED cannot be processed again


def test_cancel_and_bad_status(client):
    batch_id = client.post("/api/batches", json={"batch_name": "TEST_API cancel"}).json()["batch_id"]
    r = client.post(f"/api/batches/{batch_id}/status", json={"status": "COMPLETED"})
    assert r.status_code == 409
    assert r.json()["detail"] == "Status change CREATED -> COMPLETED is not allowed"
    r = client.post(f"/api/batches/{batch_id}/status", json={"status": "cancelled"})
    assert r.status_code == 200
    assert r.json()["batch_status"] == "CANCELLED"


# ------------------------------------------------------------------ one click + CSV
def test_pipeline_run_with_csv(client):
    r = client.post("/api/pipeline/run",
                    files={"file": ("customers.csv", CSV.encode(), "text/csv")},
                    data={"batch_name": "TEST_API csv pipeline"})
    assert r.status_code == 200, r.text
    body = r.json()
    assert [s["step"] for s in body["steps"]] == ["import", "validate", "detect_duplicates", "process"]
    summary = body["summary"]
    assert summary["batch_status"] == "COMPLETED"
    assert summary["staged_rows"] == 3
    assert summary["rows_processed"] == 2     # O'Brien + phone warning; blank name is invalid
    assert summary["rows_invalid"] == 1
    rows = client.get(f"/api/batches/{body['batch_id']}/rows").json()["items"]
    assert rows[0]["customer_name"] == "O'Brien, Sean"   # comma inside quotes kept


def test_pipeline_run_reports_failed_step(client):
    r = client.post("/api/pipeline/run",
                    files={"file": ("broken.json", b'{"customers": [ {"customer_name": "A"', "application/json")},
                    data={"batch_name": "TEST_API broken json"})
    assert r.status_code == 400
    detail = r.json()["detail"]
    assert detail["failed_step"] == "import"
    assert detail["message"] == "Customer data is not valid JSON"
    assert isinstance(detail["batch_id"], int)


# ------------------------------------------------------------------ duplicate review
def test_review_rejected_group_loads_released_row(client):
    data = {"customers": [
        {"customer_code": "TR01", "customer_name": "Review Asha", "email": "review.asha@mail.in",
         "phone": "9870000021", "customer_type": "RETAIL", "date_of_birth": "1990-05-17"},
        {"customer_code": "TR02", "customer_name": "R. Asha", "email": "review.asha@mail.in",
         "phone": "9870000021", "customer_type": "RETAIL", "date_of_birth": "1990-05-17"},
    ]}
    r = client.post("/api/pipeline/run", files=json_file(data), data={"batch_name": "TEST_API review"})
    assert r.status_code == 200, r.text
    batch_id = r.json()["batch_id"]
    assert r.json()["summary"]["rows_processed"] == 1
    assert r.json()["summary"]["pending_reviews"] == 1

    group = client.get(f"/api/batches/{batch_id}/duplicates").json()["groups"][0]
    assert group["group_status"] == "PENDING"

    r = client.post(f"/api/duplicate-groups/{group['group_id']}/review",
                    json={"decision": "REJECTED", "note": "different people", "reviewed_by": "pytest"})
    assert r.status_code == 200, r.text
    body = r.json()
    assert (body["rows_released"], body["rows_loaded"], body["rows_failed"]) == (1, 1, 0)
    assert body["batch"]["rows_processed"] == 2
    assert body["batch"]["pending_reviews"] == 0

    reviewed = client.get(f"/api/batches/{batch_id}/duplicates").json()["groups"][0]
    assert (reviewed["group_status"], reviewed["reviewed_by"], reviewed["review_note"]) == ("REJECTED", "pytest", "different people")

    r = client.post(f"/api/duplicate-groups/{group['group_id']}/review", json={"decision": "CONFIRMED"})
    assert r.status_code == 409          # decided only once


def test_review_bad_input(client):
    assert client.post("/api/duplicate-groups/-1/review", json={"decision": "CONFIRMED"}).status_code == 404
    r = client.post("/api/duplicate-groups/-1/review", json={"decision": "MAYBE"})
    assert r.status_code == 400


# ------------------------------------------------------------------ bad requests
def test_unknown_batch_is_404(client):
    assert client.get("/api/batches/-1").status_code == 404
    assert client.post("/api/batches/-1/validate").status_code == 404
    assert client.get("/api/batches/-1/errors").status_code == 404


def test_blank_batch_name_is_400(client):
    r = client.post("/api/batches", json={"batch_name": "   "})
    assert r.status_code == 400
    assert r.json()["detail"] == "Batch name is required"


def test_wrong_file_type_is_400(client):
    batch_id = client.post("/api/batches", json={"batch_name": "TEST_API file type"}).json()["batch_id"]
    r = client.post(f"/api/batches/{batch_id}/upload", files={"file": ("customers.txt", b"hello", "text/plain")})
    assert r.status_code == 400
    assert r.json()["detail"] == "Upload a .json or .csv file"


def test_csv_missing_column_is_400(client):
    batch_id = client.post("/api/batches", json={"batch_name": "TEST_API csv columns"}).json()["batch_id"]
    r = client.post(f"/api/batches/{batch_id}/upload",
                    files={"file": ("c.csv", b"customer_code,customer_name\nX1,Someone\n", "text/csv")})
    assert r.status_code == 400
    assert "missing column(s): email, phone, customer_type, date_of_birth" in r.json()["detail"]


# ------------------------------------------------------------------ dashboard figures
def test_overview(client):
    body = client.get("/api/stats/overview").json()
    assert set(body) == {"totals", "batches_by_status", "findings_by_rule", "recent_batches"}
    assert body["totals"]["customers"] >= 0
    assert len(body["recent_batches"]) <= 10


def test_list_batches_filter(client):
    items = client.get("/api/batches", params={"status": "completed", "limit": 5}).json()
    assert len(items) <= 5
    assert all(b["batch_status"] == "COMPLETED" for b in items)


# ------------------------------------------------------------------ CSV converter (no database)
def test_csv_converter_handles_bom_quotes_and_blanks():
    data = "﻿" + CSV
    customers = json.loads(csv_to_customers_json(data.encode("utf-8")))["customers"]
    assert customers[0]["customer_name"] == "O'Brien, Sean"
    assert customers[2]["customer_name"] is None


def test_csv_converter_rejects_header_only():
    with pytest.raises(ValueError, match="no customer rows"):
        csv_to_customers_json(b"customer_code,customer_name,email,phone,customer_type,date_of_birth\n")
