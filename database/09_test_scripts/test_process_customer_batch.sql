-- =====================================================================
-- DataMind AI | Tests for PKG_DM_INGESTION.PROCESS_CUSTOMER_BATCH_PRC
-- (the full pipeline: create -> import -> validate -> duplicates -> load)
-- Run from the project root, connected as DATAMIND_AI:
--   sqlplus DATAMIND_AI@127.0.0.1:1521/FREEPDB1 "@database/09_test_scripts/test_process_customer_batch.sql"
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
  l_batch    DM_BATCH_MASTER%ROWTYPE;
  l_cust     DM_CUSTOMER_MASTER%ROWTYPE;
  l_blocker  NUMBER;

  PROCEDURE check_equal (p_name VARCHAR2, p_actual VARCHAR2, p_expected VARCHAR2) IS
  BEGIN
    IF (p_actual = p_expected) OR (p_actual IS NULL AND p_expected IS NULL) THEN
      DBMS_OUTPUT.PUT_LINE('PASS  ' || p_name);
    ELSE
      g_failures := g_failures + 1;
      DBMS_OUTPUT.PUT_LINE('FAIL  ' || p_name || '  expected [' || p_expected || '] got [' || p_actual || ']');
    END IF;
  END;

  FUNCTION row_status (p_row NUMBER) RETURN VARCHAR2 IS
    l_s VARCHAR2(30);
  BEGIN
    SELECT RECORD_STATUS INTO l_s FROM DM_STAGING_CUSTOMER
     WHERE BATCH_ID = l_id AND SOURCE_ROW_NO = p_row;
    RETURN l_s;
  END;

  FUNCTION loaded RETURN VARCHAR2 IS
    l_n NUMBER;
  BEGIN
    SELECT COUNT(*) INTO l_n FROM DM_CUSTOMER_MASTER
     WHERE SOURCE_BATCH_ID = l_id AND SOURCE_STAGING_ID > 0;
    RETURN TO_CHAR(l_n);
  END;

  PROCEDURE must (p_step VARCHAR2) IS
  BEGIN
    IF l_status <> 0 THEN
      RAISE_APPLICATION_ERROR(-20998, 'Test setup failed at ' || p_step || ': ' || l_msg);
    END IF;
  END;
BEGIN
  DBMS_OUTPUT.PUT_LINE('--- Pipeline up to READY ---');
  PKG_DM_BATCH.CREATE_BATCH_PRC('TEST_BATCH process', 'TEST_PROC', NULL, l_id, l_status, l_msg);
  must('create');
  PKG_DM_INGESTION.IMPORT_CUSTOMER_DATA_PRC(l_id, q'[{"customers": [
   {"customer_code":"TP01","customer_name":"  Asha   Nair ","email":"Asha@Mail.IN","phone":"+91 98765 43210","customer_type":"RETAIL","date_of_birth":"1990-05-17"},
   {"customer_code":"TP02","customer_name":"Phone Warning","email":"pw@mail.in","phone":"N/A","customer_type":"SME","date_of_birth":"1991-01-01"},
   {"customer_code":"TP03","customer_name":"Bad Email","email":"x@y","phone":"9876543212","customer_type":"SME","date_of_birth":"1992-01-01"},
   {"customer_code":"TP04","customer_name":"A. Nair","email":"asha@mail.in","phone":"9876543210","customer_type":"RETAIL","date_of_birth":"1990-05-17"},
   {"customer_code":"TP_LATE","customer_name":"Late Conflict","email":"lc@mail.in","phone":"9876543214","customer_type":"SME","date_of_birth":"1993-01-01"},
   {"customer_code":"TP06","customer_name":"Ravi Kumar","email":"ravi@mail.in","phone":"9876543215","customer_type":"CORPORATE","date_of_birth":"1980-01-01"}
  ]}]', l_status, l_msg);
  must('import');
  PKG_DM_VALIDATION.VALIDATE_BATCH_PRC(l_id, l_status, l_msg);
  must('validate');
  PKG_DM_DUPLICATE.DETECT_BATCH_DUPLICATES_PRC(l_id, l_status, l_msg);
  must('duplicates');
  check_equal('row 4 held as DUPLICATE before loading', row_status(4), 'DUPLICATE');

  -- Someone else registers customer code TP_LATE AFTER validation:
  -- row 5 will now fail to load (unique CUSTOMER_CODE) - a realistic race.
  INSERT INTO DM_CUSTOMER_MASTER (CUSTOMER_CODE, CUSTOMER_NAME, SOURCE_BATCH_ID, SOURCE_STAGING_ID)
  VALUES ('TP_LATE', 'Registered Elsewhere', l_id, -1)
  RETURNING CUSTOMER_ID INTO l_blocker;
  COMMIT;

  DBMS_OUTPUT.PUT_LINE('--- PROCESS_CUSTOMER_BATCH_PRC: one row fails ---');
  PKG_DM_INGESTION.PROCESS_CUSTOMER_BATCH_PRC(l_id, l_status, l_msg);
  check_equal('processing succeeds (partial is not an error)', TO_CHAR(l_status) || l_msg, '0');
  check_equal('row 1 valid      -> PROCESSED', row_status(1), 'PROCESSED');
  check_equal('row 2 warning    -> PROCESSED', row_status(2), 'PROCESSED');
  check_equal('row 3 invalid    -> stays INVALID', row_status(3), 'INVALID');
  check_equal('row 4 duplicate  -> stays DUPLICATE', row_status(4), 'DUPLICATE');
  check_equal('row 5 conflict   -> FAILED', row_status(5), 'FAILED');
  check_equal('row 6 valid      -> PROCESSED', row_status(6), 'PROCESSED');
  check_equal('3 customers loaded', loaded, '3');

  SELECT * INTO l_cust FROM DM_CUSTOMER_MASTER
   WHERE SOURCE_BATCH_ID = l_id AND CUSTOMER_CODE = 'TP01';
  check_equal('name spaces collapsed, case kept', l_cust.CUSTOMER_NAME, 'Asha Nair');
  check_equal('email lower-cased',                l_cust.EMAIL, 'asha@mail.in');
  check_equal('phone stored as +91 + 10 digits',  l_cust.PHONE, '+919876543210');
  SELECT PHONE INTO l_msg FROM DM_CUSTOMER_MASTER WHERE SOURCE_BATCH_ID = l_id AND CUSTOMER_CODE = 'TP06';
  check_equal('10-digit phone gets +91',          l_msg, '+919876543215');

  SELECT * INTO l_batch FROM DM_BATCH_MASTER WHERE BATCH_ID = l_id;
  check_equal('batch -> PARTIAL',                 l_batch.BATCH_STATUS, 'PARTIAL');
  check_equal('SUCCESS_RECORDS = 3',              TO_CHAR(l_batch.SUCCESS_RECORDS), '3');
  check_equal('FAILED_RECORDS = 2 (invalid + failed)', TO_CHAR(l_batch.FAILED_RECORDS), '2');
  check_equal('PROCESSED_RECORDS = 6',            TO_CHAR(l_batch.PROCESSED_RECORDS), '6');
  check_equal('END_DATE set',                     CASE WHEN l_batch.END_DATE IS NOT NULL THEN 'Y' END, 'Y');
  check_equal('error message names row 5 and ORA-00001',
              CASE WHEN l_batch.ERROR_MESSAGE LIKE '1 row(s) failed to load. First: Row 5: ORA-00001%' THEN 'Y' END, 'Y');

  SELECT COUNT(*) INTO l_count FROM DM_BATCH_DETAILS
   WHERE BATCH_ID = l_id AND STEP_NAME = 'PROCESS' AND STEP_STATUS = 'PARTIAL'
     AND SUCCESS_COUNT = 3 AND FAILED_COUNT = 1;
  check_equal('attempt row: PARTIAL, 3 loaded, 1 failed', TO_CHAR(l_count), '1');

  SELECT COUNT(*) INTO l_count FROM DM_AUDIT_LOG
   WHERE ACTION_NAME = 'PROCESS_BATCH' AND OBJECT_ID = TO_CHAR(l_id)
     AND JSON_VALUE(NEW_VALUE, '$.loaded_now') = '3' AND JSON_VALUE(NEW_VALUE, '$.held_duplicates') = '1';
  check_equal('audit: 3 loaded, 1 duplicate held', TO_CHAR(l_count), '1');

  DBMS_OUTPUT.PUT_LINE('--- Fix the conflict, retry, process again ---');
  DELETE FROM DM_CUSTOMER_MASTER WHERE CUSTOMER_ID = l_blocker;
  COMMIT;
  PKG_DM_BATCH.RETRY_FAILED_BATCH_PRC(l_id, l_status, l_msg);
  check_equal('retry: PARTIAL -> READY', TO_CHAR(l_status) || l_msg, '0');
  check_equal('row 5 back to VALID',     row_status(5), 'VALID');

  PKG_DM_INGESTION.PROCESS_CUSTOMER_BATCH_PRC(l_id, l_status, l_msg);
  check_equal('second processing succeeds', TO_CHAR(l_status) || l_msg, '0');
  check_equal('row 5 now PROCESSED',        row_status(5), 'PROCESSED');
  check_equal('4 customers, none loaded twice', loaded, '4');
  SELECT BATCH_STATUS, ERROR_MESSAGE INTO l_batch.BATCH_STATUS, l_batch.ERROR_MESSAGE
    FROM DM_BATCH_MASTER WHERE BATCH_ID = l_id;
  check_equal('batch -> COMPLETED',          l_batch.BATCH_STATUS, 'COMPLETED');
  check_equal('error message cleared',       l_batch.ERROR_MESSAGE, NULL);

  DBMS_OUTPUT.PUT_LINE('--- Refusals ---');
  PKG_DM_INGESTION.PROCESS_CUSTOMER_BATCH_PRC(l_id, l_status, l_msg);
  check_equal('COMPLETED batch refused', l_msg,
              'Only READY batches can be processed (batch ' || l_id || ' is COMPLETED)');
  PKG_DM_INGESTION.PROCESS_CUSTOMER_BATCH_PRC(-1, l_status, l_msg);
  check_equal('missing batch refused', l_msg, 'Batch -1 not found');
  PKG_DM_INGESTION.PROCESS_CUSTOMER_BATCH_PRC(NULL, l_status, l_msg);
  check_equal('no batch id refused',   l_msg, 'Batch id is required');

  -- Clean up
  DELETE FROM DM_DUPLICATE_MEMBER WHERE GROUP_ID IN (SELECT GROUP_ID FROM DM_DUPLICATE_GROUP WHERE BATCH_ID = l_id);
  DELETE FROM DM_DUPLICATE_GROUP   WHERE BATCH_ID = l_id;
  DELETE FROM DM_VALIDATION_RESULT WHERE BATCH_ID = l_id;
  DELETE FROM DM_CUSTOMER_MASTER   WHERE SOURCE_BATCH_ID = l_id;
  DELETE FROM DM_STAGING_CUSTOMER  WHERE BATCH_ID = l_id;
  DELETE FROM DM_BATCH_DETAILS     WHERE BATCH_ID = l_id;
  DELETE FROM DM_AUDIT_LOG WHERE OBJECT_NAME = 'DM_BATCH_MASTER' AND OBJECT_ID = TO_CHAR(l_id);
  DELETE FROM DM_BATCH_MASTER      WHERE BATCH_ID = l_id;
  COMMIT;

  DBMS_OUTPUT.PUT_LINE('-----------------------------------');
  IF g_failures > 0 THEN
    RAISE_APPLICATION_ERROR(-20999, g_failures || ' test(s) FAILED');
  END IF;
  DBMS_OUTPUT.PUT_LINE('ALL PROCESS_CUSTOMER_BATCH TESTS PASSED');
END;
/
EXIT
