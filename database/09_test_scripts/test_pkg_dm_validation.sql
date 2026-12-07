-- =====================================================================
-- DataMind AI | Tests for PKG_DM_VALIDATION
-- Needs the seeded rules (database/08_seed_data/01_validation_rules.sql).
-- Run from the project root, connected as DATAMIND_AI:
--   sqlplus DATAMIND_AI@127.0.0.1:1521/FREEPDB1 "@database/09_test_scripts/test_pkg_dm_validation.sql"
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
  l_json     CLOB;
  l_batch    DM_BATCH_MASTER%ROWTYPE;
  l_count    NUMBER;

  PROCEDURE check_equal (p_name VARCHAR2, p_actual VARCHAR2, p_expected VARCHAR2) IS
  BEGIN
    IF (p_actual = p_expected) OR (p_actual IS NULL AND p_expected IS NULL) THEN
      DBMS_OUTPUT.PUT_LINE('PASS  ' || p_name);
    ELSE
      g_failures := g_failures + 1;
      DBMS_OUTPUT.PUT_LINE('FAIL  ' || p_name || '  expected [' || p_expected || '] got [' || p_actual || ']');
    END IF;
  END;

  -- status of staged row N of the test batch
  FUNCTION row_status (p_row NUMBER) RETURN VARCHAR2 IS
    l_s VARCHAR2(30);
  BEGIN
    SELECT RECORD_STATUS INTO l_s FROM DM_STAGING_CUSTOMER
     WHERE BATCH_ID = l_id AND SOURCE_ROW_NO = p_row;
    RETURN l_s;
  END;

  -- rule codes that failed for row N, e.g. 'CUST_EMAIL_FORMAT,CUST_PHONE_FORMAT'
  FUNCTION row_rules (p_row NUMBER) RETURN VARCHAR2 IS
    l_r VARCHAR2(4000);
  BEGIN
    SELECT LISTAGG(vr.RULE_CODE, ',') WITHIN GROUP (ORDER BY vr.RULE_PRIORITY)
      INTO l_r
      FROM DM_VALIDATION_RESULT r
      JOIN DM_VALIDATION_RULE vr ON vr.RULE_ID = r.RULE_ID
      JOIN DM_STAGING_CUSTOMER s ON s.STAGING_ID = r.STAGING_ID
     WHERE s.BATCH_ID = l_id AND s.SOURCE_ROW_NO = p_row;
    RETURN l_r;
  END;

  FUNCTION new_batch (p_name VARCHAR2) RETURN NUMBER IS
    l_b NUMBER; l_s NUMBER; l_m VARCHAR2(4000);
  BEGIN
    PKG_DM_BATCH.CREATE_BATCH_PRC(p_name, 'TEST_VAL', NULL, l_b, l_s, l_m);
    RETURN l_b;
  END;
BEGIN
  DBMS_OUTPUT.PUT_LINE('--- Email / phone functions ---');
  check_equal('email ok',                   PKG_DM_VALIDATION.VALIDATE_EMAIL_FN('asha.nair12@mail.in'), 'Y');
  check_equal('email accented ok',          PKG_DM_VALIDATION.VALIDATE_EMAIL_FN(UNISTR('jos\00E9.k@mail.in')), 'Y');
  check_equal('email no domain',            PKG_DM_VALIDATION.VALIDATE_EMAIL_FN('asha.nair@'), 'N');
  check_equal('email no @',                 PKG_DM_VALIDATION.VALIDATE_EMAIL_FN('rahul.gmail.com'), 'N');
  check_equal('email double @',             PKG_DM_VALIDATION.VALIDATE_EMAIL_FN('priya@@mail.in'), 'N');
  check_equal('email no dot in domain',     PKG_DM_VALIDATION.VALIDATE_EMAIL_FN('x@y'), 'N');
  check_equal('email NULL -> NULL',         PKG_DM_VALIDATION.VALIDATE_EMAIL_FN(NULL), NULL);
  check_equal('phone +91 with spaces',      PKG_DM_VALIDATION.VALIDATE_PHONE_FN('+91 98765 43210'), 'Y');
  check_equal('phone with dashes',          PKG_DM_VALIDATION.VALIDATE_PHONE_FN('+91-72181-96001'), 'Y');
  check_equal('phone 10 digits',            PKG_DM_VALIDATION.VALIDATE_PHONE_FN('9876543210'), 'Y');
  check_equal('phone N/A',                  PKG_DM_VALIDATION.VALIDATE_PHONE_FN('N/A'), 'N');
  check_equal('phone letters',              PKG_DM_VALIDATION.VALIDATE_PHONE_FN('98765abcde'), 'N');
  check_equal('phone too short',            PKG_DM_VALIDATION.VALIDATE_PHONE_FN('12345'), 'N');
  check_equal('phone starts with 0',        PKG_DM_VALIDATION.VALIDATE_PHONE_FN('+91 00000'), 'N');
  check_equal('phone too long',             PKG_DM_VALIDATION.VALIDATE_PHONE_FN('999999999999999'), 'N');

  -- One row per rule (#E is replaced by an accented e below)
  l_json := q'[{"customers": [
   {"customer_code":"TV01","customer_name":"Asha Nair","email":"asha@mail.in","phone":"+91 98765 43210","customer_type":"RETAIL","date_of_birth":"1990-05-17"},
   {"customer_code":"TV02","customer_name":"Bad Email","email":"x@y","phone":"9876543211","customer_type":"SME","date_of_birth":"1990-05-17"},
   {"customer_code":"TV03","customer_name":"Bad Phone","email":"bp@mail.in","phone":"N/A","customer_type":"SME","date_of_birth":"1990-05-17"},
   {"customer_code":"TV04","customer_name":"   ","email":"np@mail.in","phone":"9876543212","customer_type":"SME","date_of_birth":"1990-05-17"},
   {"customer_code":"TV05","customer_name":"Vip Type","email":"vt@mail.in","phone":"9876543213","customer_type":"VIP","date_of_birth":"1990-05-17"},
   {"customer_code":"TV06","customer_name":"Future Born","email":"fb@mail.in","phone":"9876543214","customer_type":"SME","date_of_birth":"2090-01-01"},
   {"customer_code":"TV07","customer_name":"Bad Date","email":"bd@mail.in","phone":"9876543215","customer_type":"SME","date_of_birth":"2001-13-01"},
   {"customer_code":"TV01","customer_name":"Copy Code","email":"cc@mail.in","phone":"9876543216","customer_type":"SME","date_of_birth":"1990-05-17"},
   {"customer_code":"TV_EXISTING","customer_name":"Known Code","email":"kc@mail.in","phone":"9876543217","customer_type":"SME","date_of_birth":"1990-05-17"},
   {"customer_code":"TV10","customer_name":"Two Problems","email":"no email","phone":"12345","customer_type":"SME","date_of_birth":"1990-05-17"},
   {"customer_code":"TV11","customer_name":"Jos#E Kumar","email":"jos#E.k@mail.in","phone":"9876543218","customer_type":"CORPORATE","date_of_birth":"1985-01-01"},
   {"customer_code":null,"customer_name":"No Code","email":"nc@mail.in","phone":"9876543219","customer_type":"SME","date_of_birth":"1990-05-17"},
   {"customer_code":"TV13","customer_name":"X","email":"x1@mail.in","phone":"9876543220","customer_type":"retail ","date_of_birth":"1990-05-17"}
  ]}]';
  l_json := REPLACE(l_json, '#E', UNISTR('\00E9'));

  l_id := new_batch('TEST_BATCH val rules');
  -- an existing customer that row 9 collides with
  INSERT INTO DM_CUSTOMER_MASTER (CUSTOMER_CODE, CUSTOMER_NAME, SOURCE_BATCH_ID, SOURCE_STAGING_ID)
  VALUES ('TV_EXISTING', 'Existing Customer', l_id, -1);
  COMMIT;

  PKG_DM_INGESTION.IMPORT_CUSTOMER_DATA_PRC(l_id, l_json, l_status, l_msg);
  check_equal('test data imported', TO_CHAR(l_status) || l_msg, '0');

  DBMS_OUTPUT.PUT_LINE('--- VALIDATE_BATCH_PRC ---');
  PKG_DM_VALIDATION.VALIDATE_BATCH_PRC(l_id, l_status, l_msg);
  check_equal('validation succeeds', TO_CHAR(l_status) || l_msg, '0');

  check_equal('row 1  clean           -> VALID',    row_status(1),  'VALID');
  check_equal('row 1  no findings',                 row_rules(1),   NULL);
  check_equal('row 2  bad email       -> INVALID',  row_status(2),  'INVALID');
  check_equal('row 2  rule',                        row_rules(2),   'CUST_EMAIL_FORMAT');
  check_equal('row 3  bad phone       -> WARNING',  row_status(3),  'WARNING');
  check_equal('row 3  rule',                        row_rules(3),   'CUST_PHONE_FORMAT');
  check_equal('row 4  blank name      -> INVALID',  row_status(4),  'INVALID');
  check_equal('row 4  rule (no double LENGTH hit)', row_rules(4),   'CUST_NAME_REQUIRED');
  check_equal('row 5  type VIP',                    row_rules(5),   'CUST_TYPE_LOOKUP');
  check_equal('row 6  born 2090',                   row_rules(6),   'CUST_DOB_RANGE');
  check_equal('row 7  unreadable date',             row_rules(7),   'CUST_DOB_REQUIRED');
  check_equal('row 8  code used by row 1',          row_rules(8),   'CUST_CODE_UNIQUE');
  check_equal('row 9  code of existing customer',   row_rules(9),   'CUST_CODE_UNIQUE');
  check_equal('row 10 two findings',                row_rules(10),  'CUST_EMAIL_FORMAT,CUST_PHONE_FORMAT');
  check_equal('row 10 error beats warning',         row_status(10), 'INVALID');
  check_equal('row 11 accented name/email -> VALID',row_status(11), 'VALID');
  check_equal('row 12 missing code',                row_rules(12),  'CUST_CODE_REQUIRED');
  check_equal('row 13 short name + lower type',     row_rules(13),  'CUST_NAME_LENGTH,CUST_TYPE_LOOKUP');

  SELECT ERROR_MESSAGE INTO l_msg
    FROM DM_VALIDATION_RESULT r JOIN DM_STAGING_CUSTOMER s ON s.STAGING_ID = r.STAGING_ID
   WHERE s.BATCH_ID = l_id AND s.SOURCE_ROW_NO = 2;
  check_equal('message shows the bad value', l_msg, 'Email address is not valid (value: x@y)');

  SELECT * INTO l_batch FROM DM_BATCH_MASTER WHERE BATCH_ID = l_id;
  check_equal('batch -> READY',          l_batch.BATCH_STATUS, 'READY');
  check_equal('FAILED_RECORDS = 10',     TO_CHAR(l_batch.FAILED_RECORDS), '10');
  check_equal('WARNING_RECORDS = 1',     TO_CHAR(l_batch.WARNING_RECORDS), '1');
  check_equal('START_DATE set',          CASE WHEN l_batch.START_DATE IS NOT NULL THEN 'Y' END, 'Y');

  SELECT COUNT(*) INTO l_count FROM DM_BATCH_DETAILS
   WHERE BATCH_ID = l_id AND STEP_NAME = 'VALIDATE' AND STEP_STATUS = 'COMPLETED'
     AND PROCESSED_COUNT = 13 AND SUCCESS_COUNT = 3 AND FAILED_COUNT = 10;
  check_equal('attempt row: 13 checked, 3 ok, 10 failed', TO_CHAR(l_count), '1');

  SELECT COUNT(*) INTO l_count FROM DM_AUDIT_LOG
   WHERE ACTION_NAME = 'VALIDATE_BATCH' AND OBJECT_ID = TO_CHAR(l_id)
     AND JSON_VALUE(NEW_VALUE, '$.rules_run') = '10';
  check_equal('audit: 10 rules run', TO_CHAR(l_count), '1');

  DBMS_OUTPUT.PUT_LINE('--- Refusals ---');
  PKG_DM_VALIDATION.VALIDATE_BATCH_PRC(l_id, l_status, l_msg);
  check_equal('READY batch cannot be validated again', l_msg,
              'Only UPLOADED batches can be validated (batch ' || l_id || ' is READY)');
  PKG_DM_VALIDATION.VALIDATE_BATCH_PRC(-1, l_status, l_msg);
  check_equal('missing batch refused', l_msg, 'Batch -1 not found');
  PKG_DM_VALIDATION.VALIDATE_BATCH_PRC(NULL, l_status, l_msg);
  check_equal('no batch id refused',   l_msg, 'Batch id is required');

  DBMS_OUTPUT.PUT_LINE('--- Re-validation after retry ---');
  -- simulate: processing failed -> FAILED -> retry -> UPLOADED -> validate again
  PKG_DM_BATCH.UPDATE_BATCH_STATUS_PRC(l_id, 'PROCESSING', l_status, l_msg);
  PKG_DM_BATCH.UPDATE_BATCH_STATUS_PRC(l_id, 'FAILED', l_status, l_msg);
  PKG_DM_BATCH.RETRY_FAILED_BATCH_PRC(l_id, l_status, l_msg);
  check_equal('retry -> UPLOADED', TO_CHAR(l_status) || l_msg, '0');
  PKG_DM_VALIDATION.VALIDATE_BATCH_PRC(l_id, l_status, l_msg);
  check_equal('re-validation succeeds', TO_CHAR(l_status) || l_msg, '0');
  SELECT COUNT(*) INTO l_count FROM DM_VALIDATION_RESULT WHERE BATCH_ID = l_id;
  check_equal('old findings replaced, not doubled (13 findings)', TO_CHAR(l_count), '13');

  -- Clean up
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
  DBMS_OUTPUT.PUT_LINE('ALL PKG_DM_VALIDATION TESTS PASSED');
END;
/
EXIT
