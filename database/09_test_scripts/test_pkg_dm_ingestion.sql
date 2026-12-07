-- =====================================================================
-- DataMind AI | Tests for PKG_DM_INGESTION
-- Run from the project root, connected as DATAMIND_AI:
--   sqlplus DATAMIND_AI@127.0.0.1:1521/FREEPDB1 "@database/09_test_scripts/test_pkg_dm_ingestion.sql"
-- Leaves no test data behind. Exits with an error if any test fails.
-- =====================================================================
WHENEVER SQLERROR EXIT SQL.SQLCODE
SET SERVEROUTPUT ON SIZE UNLIMITED
SET FEEDBACK OFF

DECLARE
  g_failures NUMBER := 0;
  l_id       NUMBER;
  l_status   NUMBER;
  l_msg      VARCHAR2(4000);
  l_count    NUMBER;
  l_json     CLOB;
  l_batch    DM_BATCH_MASTER%ROWTYPE;
  l_stg      DM_STAGING_CUSTOMER%ROWTYPE;
  l_detail   DM_BATCH_DETAILS%ROWTYPE;

  PROCEDURE check_equal (p_name VARCHAR2, p_actual VARCHAR2, p_expected VARCHAR2) IS
  BEGIN
    IF (p_actual = p_expected) OR (p_actual IS NULL AND p_expected IS NULL) THEN
      DBMS_OUTPUT.PUT_LINE('PASS  ' || p_name);
    ELSE
      g_failures := g_failures + 1;
      DBMS_OUTPUT.PUT_LINE('FAIL  ' || p_name || '  expected [' || p_expected || '] got [' || p_actual || ']');
    END IF;
  END;

  FUNCTION staged_rows (p_batch NUMBER) RETURN VARCHAR2 IS
    l_n NUMBER;
  BEGIN
    SELECT COUNT(*) INTO l_n FROM DM_STAGING_CUSTOMER WHERE BATCH_ID = p_batch;
    RETURN TO_CHAR(l_n);
  END;

  FUNCTION new_batch (p_name VARCHAR2) RETURN NUMBER IS
    l_b NUMBER; l_s NUMBER; l_m VARCHAR2(4000);
  BEGIN
    PKG_DM_BATCH.CREATE_BATCH_PRC(p_name, 'TEST_JSON', NULL, l_b, l_s, l_m);
    RETURN l_b;
  END;
BEGIN
  -- q'[ ... ]' quoting: no need to double the apostrophe in O'Brien
  l_json := q'[{"source": "TEST", "customers": [
    {"customer_code": "T001", "customer_name": "Asha Nair", "email": "asha@mail.in",
     "phone": "+91 98765 43210", "customer_type": "RETAIL", "date_of_birth": "1990-05-17"},
    {"customer_code": "T002", "customer_name": "Sean O'Brien", "email": "sean@example.com",
     "phone": "98765-43211", "customer_type": "SME", "date_of_birth": "2001-13-01"},
    {"customer_code": null, "customer_name": "   ", "email": "x@y",
     "phone": "N/A", "customer_type": "VIP", "date_of_birth": null}
  ]}]';

  DBMS_OUTPUT.PUT_LINE('--- Valid import ---');
  l_id := new_batch('TEST_BATCH json ok');
  PKG_DM_INGESTION.IMPORT_CUSTOMER_DATA_PRC(l_id, l_json, l_status, l_msg);
  check_equal('import succeeds',          TO_CHAR(l_status) || l_msg, '0');
  check_equal('3 rows staged',            staged_rows(l_id), '3');

  SELECT * INTO l_stg FROM DM_STAGING_CUSTOMER WHERE BATCH_ID = l_id AND SOURCE_ROW_NO = 1;
  check_equal('row 1: name',              l_stg.CUSTOMER_NAME, 'Asha Nair');
  check_equal('row 1: phone kept as sent',l_stg.PHONE, '+91 98765 43210');
  check_equal('row 1: date converted',    TO_CHAR(l_stg.DATE_OF_BIRTH, 'YYYY-MM-DD'), '1990-05-17');
  check_equal('row 1: status NEW',        l_stg.RECORD_STATUS, 'NEW');

  SELECT * INTO l_stg FROM DM_STAGING_CUSTOMER WHERE BATCH_ID = l_id AND SOURCE_ROW_NO = 2;
  check_equal('row 2: apostrophe kept',   l_stg.CUSTOMER_NAME, 'Sean O''Brien');
  check_equal('row 2: bad date -> NULL',  TO_CHAR(l_stg.DATE_OF_BIRTH), NULL);
  check_equal('row 2: original date kept in payload',
              JSON_VALUE(l_stg.SOURCE_PAYLOAD, '$.date_of_birth'), '2001-13-01');

  SELECT * INTO l_stg FROM DM_STAGING_CUSTOMER WHERE BATCH_ID = l_id AND SOURCE_ROW_NO = 3;
  check_equal('row 3: null code stays NULL',       l_stg.CUSTOMER_CODE, NULL);
  check_equal('row 3: spaces kept (no cleaning)',  l_stg.CUSTOMER_NAME, '   ');
  check_equal('row 3: bad email kept for validation', l_stg.EMAIL, 'x@y');

  SELECT * INTO l_batch FROM DM_BATCH_MASTER WHERE BATCH_ID = l_id;
  check_equal('batch -> UPLOADED',        l_batch.BATCH_STATUS, 'UPLOADED');
  check_equal('TOTAL_RECORDS = 3',        TO_CHAR(l_batch.TOTAL_RECORDS), '3');

  SELECT * INTO l_detail FROM DM_BATCH_DETAILS WHERE BATCH_ID = l_id;
  check_equal('attempt row: UPLOAD',      l_detail.STEP_NAME, 'UPLOAD');
  check_equal('attempt row: COMPLETED',   l_detail.STEP_STATUS, 'COMPLETED');
  check_equal('attempt row: 3 processed', TO_CHAR(l_detail.PROCESSED_COUNT), '3');

  SELECT COUNT(*) INTO l_count FROM DM_AUDIT_LOG
   WHERE ACTION_NAME = 'IMPORT_CUSTOMER_DATA' AND OBJECT_ID = TO_CHAR(l_id)
     AND JSON_VALUE(NEW_VALUE, '$.rows_loaded') = '3'
     AND JSON_VALUE(NEW_VALUE, '$.unreadable_dates') = '1';
  check_equal('audit: 3 loaded, 1 unreadable date', TO_CHAR(l_count), '1');

  DBMS_OUTPUT.PUT_LINE('--- Loading the same batch twice ---');
  PKG_DM_INGESTION.IMPORT_CUSTOMER_DATA_PRC(l_id, l_json, l_status, l_msg);
  check_equal('second import refused',    l_msg,
              'Data can only be imported into a CREATED batch (batch ' || l_id || ' is UPLOADED)');
  check_equal('still only 3 rows',        staged_rows(l_id), '3');

  DBMS_OUTPUT.PUT_LINE('--- Bad input is refused ---');
  l_id := new_batch('TEST_BATCH json bad');
  PKG_DM_INGESTION.IMPORT_CUSTOMER_DATA_PRC(l_id, '{"customers": [ {"customer_name": "A"', l_status, l_msg);
  check_equal('broken JSON refused',      l_msg, 'Customer data is not valid JSON');
  PKG_DM_INGESTION.IMPORT_CUSTOMER_DATA_PRC(l_id, q'[{'customers': []}]', l_status, l_msg);
  check_equal('single quotes are not strict JSON', l_msg, 'Customer data is not valid JSON');
  PKG_DM_INGESTION.IMPORT_CUSTOMER_DATA_PRC(l_id, '{"customers": []}', l_status, l_msg);
  check_equal('empty list refused',       l_msg, 'No customer records found (expected a non-empty "customers" array)');
  PKG_DM_INGESTION.IMPORT_CUSTOMER_DATA_PRC(l_id, '{"people": [{"name": "A"}]}', l_status, l_msg);
  check_equal('missing customers key refused', l_msg, 'No customer records found (expected a non-empty "customers" array)');
  PKG_DM_INGESTION.IMPORT_CUSTOMER_DATA_PRC(l_id, NULL, l_status, l_msg);
  check_equal('no data refused',          l_msg, 'Customer data is empty');
  PKG_DM_INGESTION.IMPORT_CUSTOMER_DATA_PRC(-1, l_json, l_status, l_msg);
  check_equal('missing batch refused',    l_msg, 'Batch -1 not found');
  PKG_DM_INGESTION.IMPORT_CUSTOMER_DATA_PRC(NULL, l_json, l_status, l_msg);
  check_equal('no batch id refused',      l_msg, 'Batch id is required');
  check_equal('refusals return status 1', TO_CHAR(l_status), '1');

  SELECT BATCH_STATUS INTO l_batch.BATCH_STATUS FROM DM_BATCH_MASTER WHERE BATCH_ID = l_id;
  check_equal('refused batch still CREATED', l_batch.BATCH_STATUS, 'CREATED');
  check_equal('refused batch has no rows',   staged_rows(l_id), '0');

  -- Clean up (the procedures commit, so test rows must be deleted)
  DELETE FROM DM_AUDIT_LOG WHERE OBJECT_NAME = 'DM_BATCH_MASTER'
     AND OBJECT_ID IN (SELECT TO_CHAR(BATCH_ID) FROM DM_BATCH_MASTER WHERE BATCH_NAME LIKE 'TEST\_BATCH json%' ESCAPE '\');
  DELETE FROM DM_STAGING_CUSTOMER
   WHERE BATCH_ID IN (SELECT BATCH_ID FROM DM_BATCH_MASTER WHERE BATCH_NAME LIKE 'TEST\_BATCH json%' ESCAPE '\');
  DELETE FROM DM_BATCH_DETAILS
   WHERE BATCH_ID IN (SELECT BATCH_ID FROM DM_BATCH_MASTER WHERE BATCH_NAME LIKE 'TEST\_BATCH json%' ESCAPE '\');
  DELETE FROM DM_BATCH_MASTER WHERE BATCH_NAME LIKE 'TEST\_BATCH json%' ESCAPE '\';
  COMMIT;

  DBMS_OUTPUT.PUT_LINE('-----------------------------------');
  IF g_failures > 0 THEN
    RAISE_APPLICATION_ERROR(-20999, g_failures || ' test(s) FAILED');
  END IF;
  DBMS_OUTPUT.PUT_LINE('ALL PKG_DM_INGESTION TESTS PASSED');
END;
/
EXIT
