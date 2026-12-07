# DataMind AI

AI-powered Oracle database intelligence platform: PL/SQL data-quality engine, duplicate detection, SQL performance monitoring, anomaly detection and AI-assisted incident analysis.

**Stack:** Oracle PL/SQL · Python / FastAPI · React · LLM API (provider TBD)

> Status: Phase 1 — Oracle foundation (complete): core tables, `PKG_DM_UTIL`, `PKG_DM_BATCH`, 94 automated tests

## Repository layout

| Folder | Contents |
|---|---|
| `database/` | Numbered SQL install scripts (schema, packages, seed data, tests) |
| `ai-service/` | FastAPI service for AI orchestration |
| `frontend/` | React dashboard |
| `documentation/` | Requirements, architecture, API and benchmark docs |
| `sample-data/` | Synthetic customer CSV/JSON |

## Local setup

**Prerequisites:** Oracle AI Database 26ai Free (Windows), Git, Python 3.10+, Node.js.

1. Create the schema (prompts for a password, input hidden):
   ```
   sqlplus / as sysdba @database/00_setup/01_create_schema.sql
   ```
2. Copy `.env.example` to `.env` and set `ORACLE_PASSWORD` (avoid `@`, quotes and `$` — sqlplus treats `@` as the start of a server address).
3. Connect: `sqlplus DATAMIND_AI@127.0.0.1:1521/FREEPDB1`
4. From the project root, install in this order (connected as `DATAMIND_AI`):
   ```
   @database/install_phase1.sql      -- tables and indexes (once)
   @database/install_packages.sql    -- packages and views (safe to re-run)
   ```
5. Run the tests:
   ```
   @database/09_test_scripts/test_pkg_dm_util.sql
   @database/09_test_scripts/test_pkg_dm_batch.sql
   ```

## Conventions

- Public `PKG_DM_` procedures return `P_ERR_STATUS` (0 = success, 1 = error) and `P_ERR_MSG` instead of raising, and own their transaction (COMMIT on success, ROLLBACK on failure).
- Unexpected errors are written to `DM_DATABASE_INCIDENT` in an autonomous transaction, so they survive the rollback.
- Audit rows (`DM_AUDIT_LOG`) are part of the business transaction: kept only if the action is committed.
