# DataMind AI

AI-powered Oracle database intelligence platform: PL/SQL data-quality engine, duplicate detection, SQL performance monitoring, anomaly detection and AI-assisted incident analysis.

**Stack:** Oracle PL/SQL · Python / FastAPI · React · LLM API (provider TBD)

> **Status: MVP complete (December 2026).** Upload a customer file and it is imported, validated against configurable rules, checked for duplicates and loaded into a clean customer master, with every step visible in a React dashboard. AI features (SQL assistant, incident analysis), SQL performance monitoring and anomaly detection are next.

## Screenshots

**Overview:** where every record ended up, and which rules find the most problems.

![Overview](documentation/screenshots/overview.png)

**Upload:** drop a JSON or CSV file; each step is a PL/SQL procedure and its time is shown.

![Upload](documentation/screenshots/upload.png)

**Batch detail:** row outcomes, step history and batch details.

![Batch detail](documentation/screenshots/batch-detail.png)

**Duplicates:** each group with the evidence for the match; candidates are held for review, never deleted.

![Duplicates](documentation/screenshots/duplicates.png)

## How it works

```
JSON / CSV file ──► batch CREATED ──► rows staged (UPLOADED) ──► rules checked (READY)
                ──► duplicates found ──► clean rows loaded to DM_CUSTOMER_MASTER (COMPLETED / PARTIAL)
```

| Package | Job |
|---|---|
| `PKG_DM_UTIL` | Normalisation helpers, correlation ids, incident and audit logging |
| `PKG_DM_BATCH` | Create batches, status rules, summary, retry |
| `PKG_DM_INGESTION` | JSON import with `JSON_TABLE`; bulk load to the master with `FORALL … SAVE EXCEPTIONS` |
| `PKG_DM_VALIDATION` | 10 configurable rules run as set-based dynamic SQL with bind variables |
| `PKG_DM_DUPLICATE` | Normalised, weighted matching inside a batch and against existing customers |

On the 200-row sample file with 45 planted problems, validation finds 34 of 34 and duplicate detection 17 of 17, with no false positives. Re-uploading a file loads nothing new: every row is recognised as an existing customer.

**At scale:** 100,000 customers go through the whole pipeline in about 50 seconds on a laptop, with every planted problem (16,784) and every planted copy (6,878) found. The benchmark also exposed and fixed a matching flaw (shared placeholder values such as `999999999999999` creating false duplicates). Details: [documentation/performance-benchmarks.md](documentation/performance-benchmarks.md).

Sample files in `sample-data/` (all people are synthetic; each file has an `_issues.csv` answer key):

| File | Rows | Use |
|---|---|---|
| `customers.json` / `.csv` | 200 | The reference sample (codes from `CUST0000001`) |
| `customers_new.csv` | 100 | New customers (codes from `CUST0001001`) |
| `customers_demo.csv` | 100 | New customers for a demo upload (codes from `CUST0002001`) |

## Repository layout

| Folder | Contents |
|---|---|
| `database/` | Numbered SQL install scripts (schema, packages, views, seed data, tests) |
| `ai-service/` | FastAPI service (REST API over the PL/SQL packages) |
| `frontend/` | React dashboard |
| `tools/` | Python helpers: file loader, whole-pipeline runner |
| `documentation/` | Design docs and the code study guide |
| `sample-data/` | Synthetic customer generator, 200-row sample and its answer key |

## Local setup

**Prerequisites:** Oracle AI Database 26ai Free (Windows), Git, Python 3.10+, Node.js.

1. Create the schema (prompts for a password, input hidden):
   ```
   sqlplus / as sysdba @database/00_setup/01_create_schema.sql
   ```
2. Copy `.env.example` to `.env` and set `ORACLE_PASSWORD` (avoid `@`, quotes and `$` — sqlplus treats `@` as the start of a server address).
3. From the project root, connected as `DATAMIND_AI` (`sqlplus DATAMIND_AI@127.0.0.1:1521/FREEPDB1`), install in this order:
   ```
   @database/install_phase1.sql      -- tables and indexes (once)
   @database/install_packages.sql    -- packages, views and seed rules (safe to re-run)
   ```
4. Python environment:
   ```
   python -m venv .venv
   .venv/Scripts/python -m pip install -r ai-service/requirements.txt
   ```

## Run

**API** (then open http://127.0.0.1:8000/docs):
```
.venv/Scripts/python -m uvicorn app.main:app --app-dir ai-service --reload
```

**Dashboard** (second terminal, keep the API running; then open http://127.0.0.1:5173):
```
cd frontend
npm install        # first time only
npm run dev
```
Pages: Overview (totals and charts), Batches (list with outcome bars), Upload (drop a file, run every step), Batch detail (actions, findings, rows, duplicate groups with match evidence).

**Whole pipeline from the command line:**
```
.venv/Scripts/python tools/run_pipeline.py sample-data/customers.json
```

### Main endpoints

| Method | Endpoint | Does |
|---|---|---|
| GET | `/api/health` | API and database check |
| GET | `/api/batches` | List batches (`?status=COMPLETED`) |
| POST | `/api/batches` | Create a batch |
| POST | `/api/batches/{id}/upload` | Upload a `.json` or `.csv` file |
| POST | `/api/batches/{id}/validate` · `/detect-duplicates` · `/process` · `/retry` · `/status` | Run one step |
| GET | `/api/batches/{id}` | Summary with counts and next allowed statuses |
| GET | `/api/batches/{id}/errors` · `/rows` · `/duplicates` | Findings, staged rows, duplicate groups with evidence |
| POST | `/api/pipeline/run` | Upload a file and run every step |
| GET | `/api/stats/overview` | Totals for the dashboard |

Every response carries an `X-Correlation-ID` header; the same id is written to the audit log and incidents.

## Tests

```
-- database (sqlplus, from the project root)
@database/09_test_scripts/test_pkg_dm_util.sql
@database/09_test_scripts/test_pkg_dm_batch.sql
@database/09_test_scripts/test_pkg_dm_ingestion.sql
@database/09_test_scripts/test_pkg_dm_validation.sql
@database/09_test_scripts/test_pkg_dm_duplicate.sql
@database/09_test_scripts/test_process_customer_batch.sql
```
```
# API
.venv/Scripts/python -m pytest ai-service/tests -v
```

## Conventions

- Public `PKG_DM_` procedures return `P_ERR_STATUS` (0 = success, 1 = error) and `P_ERR_MSG` instead of raising, and own their transaction (COMMIT on success, ROLLBACK on failure).
- Unexpected errors are written to `DM_DATABASE_INCIDENT` in an autonomous transaction, so they survive the rollback.
- Audit rows (`DM_AUDIT_LOG`) are part of the business transaction: kept only if the action is committed.
- The API maps procedure messages to HTTP codes: not found → 404, wrong state → 409, bad input → 400, unexpected `ORA-` error → 500.
