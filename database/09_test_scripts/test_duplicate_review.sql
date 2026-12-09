-- =====================================================================
-- DataMind AI | Tests for PKG_DM_DUPLICATE.REVIEW_GROUP_PRC
-- Run from the project root, connected as DATAMIND_AI:
--   sqlplus DATAMIND_AI@127.0.0.1:1521/FREEPDB1 "@database/09_test_scripts/test_duplicate_review.sql"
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
  l_released NUMBER;
  l_loaded   NUMBER;
  l_failed   NUMBER;
  l_g1 NUMBER; l_g2 NUMBER; l_g3 NUMBER; l_g4 NUMBER;
  l_count    NUMBER;
  l_text     VARCHAR2(4000);
  l_group    DM_DUPLICATE_GROUP%ROWTYPE;
  l_batch    DM_BATCH_MASTER%ROWTYPE;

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
    SELECT RECORD_STATUS INTO l_s FROM DM_STAGING_CUSTOMER WHERE BATCH_ID = l_id AND SOURCE_ROW_NO = p_row;
    RETURN l_s;
  END;

  FUNCTION group_of (p_row NUMBER) RETURN NUMBER IS
    l_g NUMBER;
  BEGIN
    SELECT mb.GROUP_ID INTO l_g FROM DM_DUPLICATE_MEMBER mb
      JOIN DM_STAGING_CUSTOMER s ON s.STAGING_ID = mb.STAGING_ID
     WHERE s.BATCH_ID = l_id AND s.SOURCE_ROW_NO = p_row;
    RETURN l_g;
  END;

  FUNCTION loaded_count RETURN VARCHAR2 IS
    l_n NUMBER;
  BEGIN
    SELECT COUNT(*) INTO l_n FROM DM_CUSTOMER_MASTER WHERE SOURCE_BATCH_ID = l_id AND SOURCE_STAGING_ID > 0;
    RETURN TO_CHAR(l_n);
  END;

  PROCEDURE review (p_group NUMBER, p_decision VARCHAR2, p_note VARCHAR2 DEFAULT NULL) IS
  BEGIN
    PKG_DM_DUPLICATE.REVIEW_GROUP_PRC(p_group, p_decision, 'tester', p_note,
                                      l_released, l_loaded, l_failed, l_status, l_msg);
  END;

  PROCEDURE must (p_step VARCHAR2) IS
  BEGIN
    IF l_status <> 0 THEN RAISE_APPLICATION_ERROR(-20998, 'Setup failed at ' || p_step || ': ' || l_msg); END IF;
  END;
BEGIN
  -- four originals, each with one near copy (initial instead of first name: score 60)
  PKG_DM_BATCH.CREATE_BATCH_PRC('TEST_BATCH review', 'TEST_REVIEW', NULL, l_id, l_status, l_msg); must('create');
  PKG_DM_INGESTION.IMPORT_CUSTOMER_DATA_PRC(l_id, q'[{"customers": [
   {"customer_code":"RV01","customer_name":"Asha Nair","email":"asha.rv@mail.in","phone":"9811111111","customer_type":"RETAIL","date_of_birth":"1990-05-17"},
   {"customer_code":"RV02","customer_name":"A. Nair","email":"asha.rv@mail.in","phone":"9811111111","customer_type":"RETAIL","date_of_birth":"1990-05-17"},
   {"customer_code":"RV03","customer_name":"Ravi Kumar","email":"ravi.rv@mail.in","phone":"9822222222","customer_type":"SME","date_of_birth":"1980-01-01"},
   {"customer_code":"RV04","customer_name":"R. Kumar","email":"ravi.rv@mail.in","phone":"9822222222","customer_type":"SME","date_of_birth":"1980-01-01"},
   {"customer_code":"RV05","customer_name":"Meera Iyer","email":"meera.rv@mail.in","phone":"9833333333","customer_type":"SME","date_of_birth":"1985-02-02"},
   {"customer_code":"RV06","customer_name":"M. Iyer","email":"meera.rv@mail.in","phone":"9833333333","customer_type":"SME","date_of_birth":"1985-02-02"},
   {"customer_code":"RV07","customer_name":"Karan Joshi","email":"karan.rv@mail.in","phone":"9844444444","customer_type":"SME","date_of_birth":"1975-03-03"},
   {"customer_code":"RV08","customer_name":"K. Joshi","email":"karan.rv@mail.in","phone":"9844444444","customer_type":"SME","date_of_birth":"1975-03-03"}
  ]}]', l_status, l_msg); must('import');
  PKG_DM_VALIDATION.VALIDATE_BATCH_PRC(l_id, l_status, l_msg); must('validate');
  PKG_DM_DUPLICATE.DETECT_BATCH_DUPLICATES_PRC(l_id, l_status, l_msg); must('detect');

  l_g1 := group_of(1); l_g2 := group_of(3); l_g3 := group_of(5); l_g4 := group_of(7);
  SELECT PENDING_REVIEWS INTO l_count FROM DM_BATCH_SUMMARY_V WHERE BATCH_ID = l_id;
  check_equal('4 groups waiting for review', TO_CHAR(l_count), '4');
  check_equal('copies held before review', row_status(2) || row_status(4) || row_status(6) || row_status(8),
              'DUPLICATEDUPLICATEDUPLICATEDUPLICATE');

  DBMS_OUTPUT.PUT_LINE('--- While the batch is READY ---');
  review(l_g1, 'rejected', 'Different people, same family email');
  check_equal('reject succeeds (lower case accepted)', TO_CHAR(l_status) || l_msg, '0');
  check_equal('1 row released, nothing loaded yet', l_released || '/' || l_loaded || '/' || l_failed, '1/0/0');
  check_equal('released row back to VALID', row_status(2), 'VALID');
  SELECT * INTO l_group FROM DM_DUPLICATE_GROUP WHERE GROUP_ID = l_g1;
  check_equal('group REJECTED',              l_group.GROUP_STATUS, 'REJECTED');
  check_equal('reviewer stored',             l_group.REVIEWED_BY, 'tester');
  check_equal('note stored',                 l_group.REVIEW_NOTE, 'Different people, same family email');
  check_equal('review date stored',          CASE WHEN l_group.REVIEWED_DATE IS NOT NULL THEN 'Y' END, 'Y');

  review(l_g2, 'CONFIRMED');
  check_equal('confirm succeeds',            TO_CHAR(l_status) || l_msg, '0');
  check_equal('confirm releases nothing',    l_released || '/' || l_loaded, '0/0');
  check_equal('confirmed copy stays held',   row_status(4), 'DUPLICATE');

  DBMS_OUTPUT.PUT_LINE('--- Refusals ---');
  review(l_g2, 'REJECTED');
  check_equal('a group is decided only once', l_msg, 'Group ' || l_g2 || ' is already CONFIRMED');
  review(l_g3, 'MAYBE');
  check_equal('unknown decision refused', l_msg, 'Decision must be CONFIRMED (same customer) or REJECTED (different customers)');
  review(-1, 'CONFIRMED');
  check_equal('missing group refused', l_msg, 'Duplicate group -1 not found');
  review(NULL, 'CONFIRMED');
  check_equal('no group id refused', l_msg, 'Group id is required');
  PKG_DM_DUPLICATE.DETECT_BATCH_DUPLICATES_PRC(l_id, l_status, l_msg);
  check_equal('detection cannot wipe reviews', l_msg,
              'Duplicates of batch ' || l_id || ' were already reviewed (2 group(s)); detection cannot run again');
  check_equal('refused review changed nothing', row_status(6), 'DUPLICATE');

  DBMS_OUTPUT.PUT_LINE('--- Load, then review a finished batch ---');
  PKG_DM_INGESTION.PROCESS_CUSTOMER_BATCH_PRC(l_id, l_status, l_msg); must('process');
  check_equal('released row loaded by the normal load step', row_status(2), 'PROCESSED');
  check_equal('5 customers loaded (4 originals + released copy)', loaded_count, '5');

  review(l_g3, 'REJECTED');
  check_equal('reject on COMPLETED batch succeeds', TO_CHAR(l_status) || l_msg, '0');
  check_equal('1 released, 1 loaded now',          l_released || '/' || l_loaded || '/' || l_failed, '1/1/0');
  check_equal('row 6 loaded straight away',        row_status(6), 'PROCESSED');
  check_equal('6 customers loaded',                loaded_count, '6');
  SELECT * INTO l_batch FROM DM_BATCH_MASTER WHERE BATCH_ID = l_id;
  check_equal('batch still COMPLETED',             l_batch.BATCH_STATUS, 'COMPLETED');
  check_equal('SUCCESS_RECORDS updated to 6',      TO_CHAR(l_batch.SUCCESS_RECORDS), '6');
  SELECT PHONE INTO l_text FROM DM_CUSTOMER_MASTER WHERE SOURCE_BATCH_ID = l_id AND CUSTOMER_CODE = 'RV06';
  check_equal('loaded with the same cleaning (+91 phone)', l_text, '+919833333333');

  -- someone else takes customer code RV08 before the review
  INSERT INTO DM_CUSTOMER_MASTER (CUSTOMER_CODE, CUSTOMER_NAME, SOURCE_BATCH_ID, SOURCE_STAGING_ID)
  VALUES ('RV08', 'Taken Elsewhere', l_id, -1);
  COMMIT;
  review(l_g4, 'REJECTED');
  check_equal('reject with a taken code still succeeds', TO_CHAR(l_status) || l_msg, '0');
  check_equal('1 released, 0 loaded, 1 failed',    l_released || '/' || l_loaded || '/' || l_failed, '1/0/1');
  check_equal('row 8 marked FAILED',               row_status(8), 'FAILED');
  SELECT FAILED_RECORDS INTO l_count FROM DM_BATCH_MASTER WHERE BATCH_ID = l_id;
  check_equal('FAILED_RECORDS counts it',          TO_CHAR(l_count), '1');

  SELECT PENDING_REVIEWS INTO l_count FROM DM_BATCH_SUMMARY_V WHERE BATCH_ID = l_id;
  check_equal('nothing left to review', TO_CHAR(l_count), '0');

  SELECT COUNT(*) INTO l_count FROM DM_AUDIT_LOG
   WHERE ACTION_NAME = 'REVIEW_DUPLICATE_GROUP' AND OBJECT_ID = TO_CHAR(l_g3)
     AND JSON_VALUE(NEW_VALUE, '$.rows_loaded') = '1' AND JSON_VALUE(NEW_VALUE, '$.reviewed_by') = 'tester';
  check_equal('review audited with who and what', TO_CHAR(l_count), '1');

  -- Clean up
  DELETE FROM DM_AUDIT_LOG WHERE OBJECT_NAME = 'DM_DUPLICATE_GROUP'
     AND OBJECT_ID IN (TO_CHAR(l_g1), TO_CHAR(l_g2), TO_CHAR(l_g3), TO_CHAR(l_g4));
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
  DBMS_OUTPUT.PUT_LINE('ALL DUPLICATE REVIEW TESTS PASSED');
END;
/
EXIT
