-- =====================================================================
-- DataMind AI | Tests for PKG_DM_DUPLICATE
-- Needs the seeded validation rules.
-- Run from the project root, connected as DATAMIND_AI:
--   sqlplus DATAMIND_AI@127.0.0.1:1521/FREEPDB1 "@database/09_test_scripts/test_pkg_dm_duplicate.sql"
-- Leaves no test data behind. Exits with an error if any test fails.
-- =====================================================================
WHENEVER SQLERROR EXIT SQL.SQLCODE
SET SERVEROUTPUT ON SIZE UNLIMITED
SET FEEDBACK OFF

DECLARE
  g_failures NUMBER := 0;
  l_a        NUMBER;   -- batch A: duplicates inside the batch
  l_b        NUMBER;   -- batch B: duplicates of an existing customer
  l_cust_id  NUMBER;
  l_grp      NUMBER;
  l_status   NUMBER;
  l_msg      VARCHAR2(4000);
  l_count    NUMBER;
  l_text     VARCHAR2(4000);
  l_cur      SYS_REFCURSOR;
  l_dbms_cur INTEGER;

  PROCEDURE check_equal (p_name VARCHAR2, p_actual VARCHAR2, p_expected VARCHAR2) IS
  BEGIN
    IF (p_actual = p_expected) OR (p_actual IS NULL AND p_expected IS NULL) THEN
      DBMS_OUTPUT.PUT_LINE('PASS  ' || p_name);
    ELSE
      g_failures := g_failures + 1;
      DBMS_OUTPUT.PUT_LINE('FAIL  ' || p_name || '  expected [' || p_expected || '] got [' || p_actual || ']');
    END IF;
  END;

  -- create + import + validate a batch; returns the batch id
  FUNCTION ready_batch (p_name VARCHAR2, p_json CLOB) RETURN NUMBER IS
    l_id NUMBER; l_s NUMBER; l_m VARCHAR2(4000);
  BEGIN
    PKG_DM_BATCH.CREATE_BATCH_PRC(p_name, 'TEST_DUP', NULL, l_id, l_s, l_m);
    PKG_DM_INGESTION.IMPORT_CUSTOMER_DATA_PRC(l_id, p_json, l_s, l_m);
    PKG_DM_VALIDATION.VALIDATE_BATCH_PRC(l_id, l_s, l_m);
    IF l_s <> 0 THEN
      RAISE_APPLICATION_ERROR(-20998, 'Test setup failed: ' || l_m);
    END IF;
    RETURN l_id;
  END;

  FUNCTION row_status (p_batch NUMBER, p_row NUMBER) RETURN VARCHAR2 IS
    l_s VARCHAR2(30);
  BEGIN
    SELECT RECORD_STATUS INTO l_s FROM DM_STAGING_CUSTOMER
     WHERE BATCH_ID = p_batch AND SOURCE_ROW_NO = p_row;
    RETURN l_s;
  END;

  -- 'ORIGINAL' / 'CANDIDATE:score' of a row, or NULL if it is in no group
  FUNCTION row_member (p_batch NUMBER, p_row NUMBER) RETURN VARCHAR2 IS
    l_r VARCHAR2(100);
  BEGIN
    SELECT MAX(mb.MEMBER_ROLE || NVL2(mb.MEMBER_SCORE, ':' || mb.MEMBER_SCORE, ''))
      INTO l_r
      FROM DM_DUPLICATE_MEMBER mb
      JOIN DM_STAGING_CUSTOMER s ON s.STAGING_ID = mb.STAGING_ID
     WHERE s.BATCH_ID = p_batch AND s.SOURCE_ROW_NO = p_row;
    RETURN l_r;
  END;

  -- group id of a row (to check two rows are in the SAME group)
  FUNCTION row_group (p_batch NUMBER, p_row NUMBER) RETURN NUMBER IS
    l_g NUMBER;
  BEGIN
    SELECT MAX(mb.GROUP_ID) INTO l_g
      FROM DM_DUPLICATE_MEMBER mb
      JOIN DM_STAGING_CUSTOMER s ON s.STAGING_ID = mb.STAGING_ID
     WHERE s.BATCH_ID = p_batch AND s.SOURCE_ROW_NO = p_row;
    RETURN l_g;
  END;

  FUNCTION groups_of (p_batch NUMBER) RETURN VARCHAR2 IS
    l_n NUMBER;
  BEGIN
    SELECT COUNT(*) INTO l_n FROM DM_DUPLICATE_GROUP WHERE BATCH_ID = p_batch;
    RETURN TO_CHAR(l_n);
  END;
BEGIN
  DBMS_OUTPUT.PUT_LINE('--- Duplicates inside a batch ---');
  l_a := ready_batch('TEST_BATCH dup inside', q'[{"customers": [
   {"customer_code":"D01","customer_name":"Asha Nair","email":"asha@mail.in","phone":"+91 98765 43210","customer_type":"RETAIL","date_of_birth":"1990-05-17"},
   {"customer_code":"D02","customer_name":"  ASHA   nair ","email":"ASHA@mail.in ","phone":"9876543210","customer_type":"RETAIL","date_of_birth":"1990-05-17"},
   {"customer_code":"D03","customer_name":"A. Nair","email":"asha@mail.in","phone":"98765-43210","customer_type":"RETAIL","date_of_birth":"1990-05-17"},
   {"customer_code":"D04","customer_name":"Ravi Kumar","email":"ravi@mail.in","phone":"9123456780","customer_type":"SME","date_of_birth":"1980-01-01"},
   {"customer_code":"D05","customer_name":"Ravi Kumar","email":"ravi.k@mail.in","phone":"9000000000","customer_type":"SME","date_of_birth":"1980-01-01"},
   {"customer_code":"D06","customer_name":"Meera Iyer","email":"meera@mail.in","phone":"9111111111","customer_type":"SME","date_of_birth":"1985-02-02"},
   {"customer_code":"D07","customer_name":"Someone Else","email":"meera@mail.in","phone":"9222222222","customer_type":"SME","date_of_birth":"1970-01-01"},
   {"customer_code":"D08","customer_name":"Meera Iyer","email":"x@y","phone":"9111111111","customer_type":"SME","date_of_birth":"1985-02-02"},
   {"customer_code":"D09","customer_name":"Junk Mail","email":"no email","phone":"9555555551","customer_type":"SME","date_of_birth":"1970-01-01"},
   {"customer_code":"D10","customer_name":"Junk Mail","email":"no email","phone":"9555555552","customer_type":"SME","date_of_birth":"1971-01-01"},
   {"customer_code":"D11","customer_name":"Same Phone","email":"sp1@mail.in","phone":"999999999999999","customer_type":"SME","date_of_birth":"1972-01-01"},
   {"customer_code":"D12","customer_name":"Same Phone","email":"sp2@mail.in","phone":"999999999999999","customer_type":"SME","date_of_birth":"1973-01-01"}
  ]}]');

  PKG_DM_DUPLICATE.DETECT_BATCH_DUPLICATES_PRC(l_a, l_status, l_msg);
  check_equal('detection succeeds', TO_CHAR(l_status) || l_msg, '0');
  check_equal('2 groups found', groups_of(l_a), '2');

  check_equal('row 1 is the ORIGINAL',                       row_member(l_a, 1), 'ORIGINAL');
  check_equal('row 2 case/space/phone format only -> 100',   row_member(l_a, 2), 'CANDIDATE:100');
  check_equal('row 3 initial instead of name -> 60',         row_member(l_a, 3), 'CANDIDATE:60');
  check_equal('rows 1, 2, 3 in the same group',
              CASE WHEN row_group(l_a, 1) = row_group(l_a, 2) AND row_group(l_a, 2) = row_group(l_a, 3) THEN 'Y' END, 'Y');
  check_equal('row 5 same name+dob, no shared email/phone -> not compared', row_member(l_a, 5), NULL);
  check_equal('row 7 shares only the email (30) -> below 60', row_member(l_a, 7), NULL);
  check_equal('row 8 name+phone+dob (70) -> candidate of row 6', row_member(l_a, 8), 'CANDIDATE:70');
  check_equal('row 10 same name + same INVALID email -> no match', row_member(l_a, 10), NULL);
  check_equal('row 12 same name + same placeholder phone -> no match', row_member(l_a, 12), NULL);

  check_equal('original row 1 stays VALID',      row_status(l_a, 1), 'VALID');
  check_equal('candidate row 2 held: DUPLICATE', row_status(l_a, 2), 'DUPLICATE');
  check_equal('candidate row 3 held: DUPLICATE', row_status(l_a, 3), 'DUPLICATE');
  check_equal('unrelated row 4 stays VALID',     row_status(l_a, 4), 'VALID');
  check_equal('INVALID row 8 stays INVALID',     row_status(l_a, 8), 'INVALID');

  SELECT mb.MATCH_EVIDENCE INTO l_text
    FROM DM_DUPLICATE_MEMBER mb JOIN DM_STAGING_CUSTOMER s ON s.STAGING_ID = mb.STAGING_ID
   WHERE s.BATCH_ID = l_a AND s.SOURCE_ROW_NO = 3;
  check_equal('evidence explains the match', l_text,
              '{"matched_with":"row 1","name":false,"email":true,"phone":true,"dob":true}');

  l_grp := row_group(l_a, 1);   -- local functions cannot be called inside SQL
  SELECT MATCH_TYPE || ':' || MATCH_SCORE INTO l_text
    FROM DM_DUPLICATE_GROUP WHERE GROUP_ID = l_grp;
  check_equal('group 1: POTENTIAL (not all 100), best score 100', l_text, 'POTENTIAL:100');

  SELECT BATCH_STATUS INTO l_text FROM DM_BATCH_MASTER WHERE BATCH_ID = l_a;
  check_equal('batch stays READY', l_text, 'READY');

  SELECT COUNT(*) INTO l_count FROM DM_AUDIT_LOG
   WHERE ACTION_NAME = 'DETECT_DUPLICATES' AND OBJECT_ID = TO_CHAR(l_a)
     AND JSON_VALUE(NEW_VALUE, '$.groups') = '2' AND JSON_VALUE(NEW_VALUE, '$.rows_held') = '2';
  check_equal('audit: 2 groups, 2 rows held', TO_CHAR(l_count), '1');

  -- the cursor for the API: one row per member (rows 1,2,3 + 6,8)
  PKG_DM_DUPLICATE.GET_DUPLICATE_GROUPS_PRC(l_a, l_cur);
  l_dbms_cur := DBMS_SQL.TO_CURSOR_NUMBER(l_cur);
  l_count := 0;
  WHILE DBMS_SQL.FETCH_ROWS(l_dbms_cur) > 0 LOOP
    l_count := l_count + 1;
  END LOOP;
  DBMS_SQL.CLOSE_CURSOR(l_dbms_cur);
  check_equal('GET_DUPLICATE_GROUPS_PRC returns 5 member rows', TO_CHAR(l_count), '5');

  DBMS_OUTPUT.PUT_LINE('--- Running it again ---');
  PKG_DM_DUPLICATE.DETECT_BATCH_DUPLICATES_PRC(l_a, l_status, l_msg);
  check_equal('second run succeeds',          TO_CHAR(l_status) || l_msg, '0');
  check_equal('still 2 groups (replaced, not doubled)', groups_of(l_a), '2');
  check_equal('row 2 still DUPLICATE',        row_status(l_a, 2), 'DUPLICATE');

  DBMS_OUTPUT.PUT_LINE('--- Duplicate of an existing customer ---');
  INSERT INTO DM_CUSTOMER_MASTER (CUSTOMER_CODE, CUSTOMER_NAME, EMAIL, PHONE, DATE_OF_BIRTH, SOURCE_BATCH_ID, SOURCE_STAGING_ID)
  VALUES ('M01', 'Ravi Kumar', 'ravi@mail.in', '9123456780', DATE '1980-01-01', l_a, -1)
  RETURNING CUSTOMER_ID INTO l_cust_id;
  COMMIT;

  l_b := ready_batch('TEST_BATCH dup master', q'[{"customers": [
   {"customer_code":"E01","customer_name":"Ravi Kumar","email":"Ravi@Mail.in","phone":"+91 91234 56780","customer_type":"SME","date_of_birth":"1980-01-01"},
   {"customer_code":"E02","customer_name":"New Person","email":"new@mail.in","phone":"9333333333","customer_type":"SME","date_of_birth":"1999-09-09"}
  ]}]');
  PKG_DM_DUPLICATE.DETECT_BATCH_DUPLICATES_PRC(l_b, l_status, l_msg);
  check_equal('detection succeeds', TO_CHAR(l_status) || l_msg, '0');
  check_equal('1 group found',      groups_of(l_b), '1');
  check_equal('row 1 matches existing customer -> 100', row_member(l_b, 1), 'CANDIDATE:100');
  check_equal('row 1 held: DUPLICATE',                  row_status(l_b, 1), 'DUPLICATE');
  check_equal('new person stays VALID',                 row_status(l_b, 2), 'VALID');

  l_grp := row_group(l_b, 1);
  SELECT COUNT(*) INTO l_count FROM DM_DUPLICATE_MEMBER
   WHERE GROUP_ID = l_grp AND CUSTOMER_ID = l_cust_id AND MEMBER_ROLE = 'ORIGINAL';
  check_equal('existing customer is the ORIGINAL', TO_CHAR(l_count), '1');

  SELECT MATCH_TYPE INTO l_text FROM DM_DUPLICATE_GROUP WHERE BATCH_ID = l_b;
  check_equal('group type EXACT', l_text, 'EXACT');

  DBMS_OUTPUT.PUT_LINE('--- Refusals ---');
  PKG_DM_BATCH.CREATE_BATCH_PRC('TEST_BATCH dup not ready', 'TEST_DUP', NULL, l_count, l_status, l_msg);
  PKG_DM_DUPLICATE.DETECT_BATCH_DUPLICATES_PRC(l_count, l_status, l_msg);
  check_equal('CREATED batch refused', l_msg,
              'Duplicates can only be detected for READY batches (batch ' || l_count || ' is CREATED)');
  PKG_DM_DUPLICATE.DETECT_BATCH_DUPLICATES_PRC(-1, l_status, l_msg);
  check_equal('missing batch refused', l_msg, 'Batch -1 not found');
  PKG_DM_DUPLICATE.DETECT_BATCH_DUPLICATES_PRC(NULL, l_status, l_msg);
  check_equal('no batch id refused', l_msg, 'Batch id is required');

  -- Clean up everything the test batches created
  DELETE FROM DM_DUPLICATE_MEMBER WHERE GROUP_ID IN
    (SELECT g.GROUP_ID FROM DM_DUPLICATE_GROUP g JOIN DM_BATCH_MASTER b ON b.BATCH_ID = g.BATCH_ID
      WHERE b.BATCH_NAME LIKE 'TEST\_BATCH dup%' ESCAPE '\');
  DELETE FROM DM_DUPLICATE_GROUP WHERE BATCH_ID IN
    (SELECT BATCH_ID FROM DM_BATCH_MASTER WHERE BATCH_NAME LIKE 'TEST\_BATCH dup%' ESCAPE '\');
  FOR b IN (SELECT BATCH_ID FROM DM_BATCH_MASTER WHERE BATCH_NAME LIKE 'TEST\_BATCH dup%' ESCAPE '\') LOOP
    DELETE FROM DM_VALIDATION_RESULT WHERE BATCH_ID = b.BATCH_ID;
    DELETE FROM DM_CUSTOMER_MASTER   WHERE SOURCE_BATCH_ID = b.BATCH_ID;
    DELETE FROM DM_STAGING_CUSTOMER  WHERE BATCH_ID = b.BATCH_ID;
    DELETE FROM DM_BATCH_DETAILS     WHERE BATCH_ID = b.BATCH_ID;
    DELETE FROM DM_AUDIT_LOG WHERE OBJECT_NAME = 'DM_BATCH_MASTER' AND OBJECT_ID = TO_CHAR(b.BATCH_ID);
    DELETE FROM DM_BATCH_MASTER      WHERE BATCH_ID = b.BATCH_ID;
  END LOOP;
  COMMIT;

  DBMS_OUTPUT.PUT_LINE('-----------------------------------');
  IF g_failures > 0 THEN
    RAISE_APPLICATION_ERROR(-20999, g_failures || ' test(s) FAILED');
  END IF;
  DBMS_OUTPUT.PUT_LINE('ALL PKG_DM_DUPLICATE TESTS PASSED');
END;
/
EXIT
