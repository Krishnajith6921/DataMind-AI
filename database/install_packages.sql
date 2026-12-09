-- =====================================================================
-- DataMind AI | Package installer (safe to re-run: CREATE OR REPLACE)
-- Run from the project root, connected as DATAMIND_AI:
--   sqlplus DATAMIND_AI@127.0.0.1:1521/FREEPDB1 "@database/install_packages.sql"
-- Stops if any package fails to compile.
-- =====================================================================
WHENEVER SQLERROR EXIT SQL.SQLCODE
WHENEVER OSERROR EXIT FAILURE
SET FEEDBACK ON

BEGIN
  IF USER <> 'DATAMIND_AI' THEN
    RAISE_APPLICATION_ERROR(-20001, 'Connect as DATAMIND_AI, not ' || USER);
  END IF;
END;
/

PROMPT ===== Upgrades for existing databases (safe to re-run) =====
@database/upgrades/001_duplicate_review_note.sql

PROMPT ===== PKG_DM_UTIL =====
@database/05_packages/pkg_dm_util.pks
@database/05_packages/pkg_dm_util.pkb

PROMPT ===== PKG_DM_BATCH =====
@database/05_packages/pkg_dm_batch.pks

PROMPT ===== Views (need the PKG_DM_BATCH spec) =====
@database/10_views/dm_batch_summary_v.sql

PROMPT ===== PKG_DM_BATCH body =====
@database/05_packages/pkg_dm_batch.pkb

PROMPT ===== PKG_DM_INGESTION =====
@database/05_packages/pkg_dm_ingestion.pks
@database/05_packages/pkg_dm_ingestion.pkb

PROMPT ===== PKG_DM_VALIDATION =====
@database/05_packages/pkg_dm_validation.pks
@database/05_packages/pkg_dm_validation.pkb

PROMPT ===== PKG_DM_DUPLICATE =====
@database/05_packages/pkg_dm_duplicate.pks
@database/05_packages/pkg_dm_duplicate.pkb

PROMPT ===== Seed data (safe to re-run) =====
@database/08_seed_data/01_validation_rules.sql

PROMPT ===== Compilation errors (should be none) =====
SET LINESIZE 200
COLUMN NAME FORMAT A20
COLUMN TEXT FORMAT A120
SELECT NAME, TYPE, LINE, TEXT FROM USER_ERRORS ORDER BY NAME, TYPE, SEQUENCE;

DECLARE
  l_errors NUMBER;
BEGIN
  SELECT COUNT(*) INTO l_errors FROM USER_ERRORS;
  IF l_errors > 0 THEN
    RAISE_APPLICATION_ERROR(-20002, l_errors || ' compilation error(s) - see list above');
  END IF;
END;
/

PROMPT ===== All packages compiled =====
EXIT
