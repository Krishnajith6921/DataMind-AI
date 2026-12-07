-- =====================================================================
-- DataMind AI | Tests for PKG_DM_BATCH
-- Run from the project root, connected as DATAMIND_AI:
--   sqlplus DATAMIND_AI@127.0.0.1:1521/FREEPDB1 "@database/09_test_scripts/test_pkg_dm_batch.sql"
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
  l_row      DM_BATCH_MASTER%ROWTYPE;
  l_count    NUMBER;
  l_before   NUMBER;

  PROCEDURE check_equal (p_name VARCHAR2, p_actual VARCHAR2, p_expected VARCHAR2) IS
  BEGIN
    IF (p_actual = p_expected) OR (p_actual IS NULL AND p_expected IS NULL) THEN
      DBMS_OUTPUT.PUT_LINE('PASS  ' || p_name);
    ELSE
      g_failures := g_failures + 1;
      DBMS_OUTPUT.PUT_LINE('FAIL  ' || p_name || '  expected [' || p_expected || '] got [' || p_actual || ']');
    END IF;
  END;

  -- Calls CREATE_BATCH_PRC and checks it was refused with the given message
  PROCEDURE expect_refused (p_name VARCHAR2, p_batch VARCHAR2, p_source VARCHAR2,
                            p_file VARCHAR2, p_expected_msg VARCHAR2) IS
    l_id2 NUMBER; l_status2 NUMBER; l_msg2 VARCHAR2(4000);
  BEGIN
    PKG_DM_BATCH.CREATE_BATCH_PRC(p_batch, p_source, p_file, l_id2, l_status2, l_msg2);
    check_equal(p_name || ' -> status 1', TO_CHAR(l_status2), '1');
    check_equal(p_name || ' -> message',  l_msg2, p_expected_msg);
    check_equal(p_name || ' -> no id',    TO_CHAR(l_id2), NULL);
  END;
BEGIN
  SELECT COUNT(*) INTO l_before FROM DM_BATCH_MASTER;

  DBMS_OUTPUT.PUT_LINE('--- CREATE_BATCH_PRC: valid batch ---');
  PKG_DM_BATCH.CREATE_BATCH_PRC('  TEST_BATCH customers nov ', 'TEST_CRM', 'customers.csv', l_id, l_status, l_msg);
  check_equal('status is 0 (success)', TO_CHAR(l_status), '0');
  check_equal('no error message',      l_msg, NULL);
  check_equal('batch id returned',     CASE WHEN l_id IS NOT NULL THEN 'Y' END, 'Y');

  SELECT * INTO l_row FROM DM_BATCH_MASTER WHERE BATCH_ID = l_id;
  check_equal('name stored trimmed',      l_row.BATCH_NAME, 'TEST_BATCH customers nov');
  check_equal('starts in status CREATED', l_row.BATCH_STATUS, 'CREATED');
  check_equal('counters start at 0',      TO_CHAR(l_row.TOTAL_RECORDS + l_row.FAILED_RECORDS), '0');
  check_equal('created by DATAMIND_AI',   l_row.CREATED_BY, 'DATAMIND_AI');
  check_equal('correlation id stored',    CASE WHEN l_row.CORRELATION_ID IS NOT NULL THEN 'Y' END, 'Y');

  SELECT COUNT(*) INTO l_count FROM DM_AUDIT_LOG
   WHERE ACTION_NAME = 'CREATE_BATCH' AND OBJECT_ID = TO_CHAR(l_id);
  check_equal('audit row written', TO_CHAR(l_count), '1');

  DBMS_OUTPUT.PUT_LINE('--- CREATE_BATCH_PRC: optional file name ---');
  PKG_DM_BATCH.CREATE_BATCH_PRC(P_BATCH_NAME => 'TEST_BATCH no file', P_SOURCE_NAME => 'TEST_API',
                                P_BATCH_ID => l_id, P_ERR_STATUS => l_status, P_ERR_MSG => l_msg);
  check_equal('created without a file name', TO_CHAR(l_status), '0');

  DBMS_OUTPUT.PUT_LINE('--- CREATE_BATCH_PRC: bad input is refused ---');
  expect_refused('empty name',        NULL,  'TEST_CRM', NULL, 'Batch name is required');
  expect_refused('spaces-only name',  '   ', 'TEST_CRM', NULL, 'Batch name is required');
  expect_refused('empty source',      'TEST_BATCH x', NULL, NULL, 'Source name is required');
  expect_refused('spaces-only source','TEST_BATCH x', '  ',  NULL, 'Source name is required');
  expect_refused('name too long',     RPAD('TEST_', 201, 'x'), 'TEST_CRM', NULL, 'Batch name must be 200 characters or less');

  SELECT COUNT(*) INTO l_count FROM DM_BATCH_MASTER;
  check_equal('only the 2 valid batches were created', TO_CHAR(l_count - l_before), '2');

  DBMS_OUTPUT.PUT_LINE('--- IS_VALID_TRANSITION_FN: traffic rules ---');
  check_equal('CREATED -> UPLOADED allowed',      PKG_DM_BATCH.IS_VALID_TRANSITION_FN('CREATED', 'UPLOADED'), 'Y');
  check_equal('CREATED -> COMPLETED blocked',     PKG_DM_BATCH.IS_VALID_TRANSITION_FN('CREATED', 'COMPLETED'), 'N');
  check_equal('COMPLETED -> anything blocked',    PKG_DM_BATCH.IS_VALID_TRANSITION_FN('COMPLETED', 'PROCESSING'), 'N');
  check_equal('CANCELLED -> anything blocked',    PKG_DM_BATCH.IS_VALID_TRANSITION_FN('CANCELLED', 'CREATED'), 'N');
  check_equal('lower case accepted',              PKG_DM_BATCH.IS_VALID_TRANSITION_FN('ready', 'processing'), 'Y');

  DBMS_OUTPUT.PUT_LINE('--- UPDATE_BATCH_STATUS_PRC: happy path ---');
  PKG_DM_BATCH.CREATE_BATCH_PRC('TEST_BATCH status flow', 'TEST_CRM', NULL, l_id, l_status, l_msg);

  PKG_DM_BATCH.UPDATE_BATCH_STATUS_PRC(l_id, 'UPLOADED', l_status, l_msg);
  check_equal('CREATED -> UPLOADED', TO_CHAR(l_status) || l_msg, '0');
  PKG_DM_BATCH.UPDATE_BATCH_STATUS_PRC(l_id, ' validating ', l_status, l_msg);
  check_equal('UPLOADED -> VALIDATING (lower case, spaces)', TO_CHAR(l_status) || l_msg, '0');

  SELECT * INTO l_row FROM DM_BATCH_MASTER WHERE BATCH_ID = l_id;
  check_equal('START_DATE set when work starts', CASE WHEN l_row.START_DATE IS NOT NULL THEN 'Y' END, 'Y');
  check_equal('END_DATE still empty',            CASE WHEN l_row.END_DATE IS NULL THEN 'Y' END, 'Y');

  PKG_DM_BATCH.UPDATE_BATCH_STATUS_PRC(l_id, 'READY', l_status, l_msg);
  check_equal('VALIDATING -> READY', TO_CHAR(l_status) || l_msg, '0');
  PKG_DM_BATCH.UPDATE_BATCH_STATUS_PRC(l_id, 'PROCESSING', l_status, l_msg);
  check_equal('READY -> PROCESSING', TO_CHAR(l_status) || l_msg, '0');
  PKG_DM_BATCH.UPDATE_BATCH_STATUS_PRC(l_id, 'COMPLETED', l_status, l_msg);
  check_equal('PROCESSING -> COMPLETED', TO_CHAR(l_status) || l_msg, '0');

  SELECT * INTO l_row FROM DM_BATCH_MASTER WHERE BATCH_ID = l_id;
  check_equal('status is COMPLETED',     l_row.BATCH_STATUS, 'COMPLETED');
  check_equal('END_DATE set when done',  CASE WHEN l_row.END_DATE IS NOT NULL THEN 'Y' END, 'Y');

  SELECT COUNT(*) INTO l_count FROM DM_AUDIT_LOG
   WHERE ACTION_NAME = 'UPDATE_BATCH_STATUS' AND OBJECT_ID = TO_CHAR(l_id);
  check_equal('one audit row per status change', TO_CHAR(l_count), '5');

  DBMS_OUTPUT.PUT_LINE('--- UPDATE_BATCH_STATUS_PRC: refused changes ---');
  PKG_DM_BATCH.UPDATE_BATCH_STATUS_PRC(l_id, 'PROCESSING', l_status, l_msg);
  check_equal('COMPLETED -> PROCESSING refused', l_msg, 'Status change COMPLETED -> PROCESSING is not allowed');
  PKG_DM_BATCH.UPDATE_BATCH_STATUS_PRC(l_id, 'COMPLETED', l_status, l_msg);
  check_equal('same status refused',     l_msg, 'Batch ' || l_id || ' is already COMPLETED');
  PKG_DM_BATCH.UPDATE_BATCH_STATUS_PRC(l_id, 'DONE', l_status, l_msg);
  check_equal('unknown status refused',  l_msg, 'Unknown status: DONE');
  PKG_DM_BATCH.UPDATE_BATCH_STATUS_PRC(-1, 'UPLOADED', l_status, l_msg);
  check_equal('missing batch refused',   l_msg, 'Batch -1 not found');
  PKG_DM_BATCH.UPDATE_BATCH_STATUS_PRC(NULL, 'UPLOADED', l_status, l_msg);
  check_equal('empty batch id refused',  l_msg, 'Batch id is required');
  check_equal('refusals return status 1', TO_CHAR(l_status), '1');

  SELECT BATCH_STATUS INTO l_row.BATCH_STATUS FROM DM_BATCH_MASTER WHERE BATCH_ID = l_id;
  check_equal('refused changes left status untouched', l_row.BATCH_STATUS, 'COMPLETED');

  DBMS_OUTPUT.PUT_LINE('--- UPDATE_BATCH_STATUS_PRC: failure and retry ---');
  PKG_DM_BATCH.CREATE_BATCH_PRC('TEST_BATCH retry flow', 'TEST_CRM', NULL, l_id, l_status, l_msg);
  PKG_DM_BATCH.UPDATE_BATCH_STATUS_PRC(l_id, 'FAILED', l_status, l_msg);
  check_equal('CREATED -> FAILED', TO_CHAR(l_status) || l_msg, '0');
  PKG_DM_BATCH.UPDATE_BATCH_STATUS_PRC(l_id, 'UPLOADED', l_status, l_msg);
  check_equal('FAILED -> UPLOADED (retry)', TO_CHAR(l_status) || l_msg, '0');
  SELECT * INTO l_row FROM DM_BATCH_MASTER WHERE BATCH_ID = l_id;
  check_equal('END_DATE cleared on retry', CASE WHEN l_row.END_DATE IS NULL THEN 'Y' END, 'Y');

  -- Clean up (the procedures commit, so test rows must be deleted)
  DELETE FROM DM_AUDIT_LOG WHERE OBJECT_NAME = 'DM_BATCH_MASTER'
     AND OBJECT_ID IN (SELECT TO_CHAR(BATCH_ID) FROM DM_BATCH_MASTER WHERE BATCH_NAME LIKE 'TEST\_BATCH%' ESCAPE '\');
  DELETE FROM DM_BATCH_MASTER WHERE BATCH_NAME LIKE 'TEST\_BATCH%' ESCAPE '\';
  COMMIT;

  DBMS_OUTPUT.PUT_LINE('-----------------------------------');
  IF g_failures > 0 THEN
    RAISE_APPLICATION_ERROR(-20999, g_failures || ' test(s) FAILED');
  END IF;
  DBMS_OUTPUT.PUT_LINE('ALL PKG_DM_BATCH TESTS PASSED');
END;
/
EXIT
