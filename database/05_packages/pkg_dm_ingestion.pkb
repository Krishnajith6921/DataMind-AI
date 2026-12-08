-- =====================================================================
-- DataMind AI | PKG_DM_INGESTION (body)
-- =====================================================================
CREATE OR REPLACE PACKAGE BODY PKG_DM_INGESTION AS

  C_MODULE CONSTANT VARCHAR2(30) := 'PKG_DM_INGESTION';

  -- ===================================================================
  -- IMPORT_CUSTOMER_DATA_PRC
  -- Owns its transaction: COMMIT on success, ROLLBACK on failure.
  -- ===================================================================
  PROCEDURE IMPORT_CUSTOMER_DATA_PRC (
    P_BATCH_ID      IN  NUMBER,
    P_CUSTOMER_DATA IN  CLOB,
    P_ERR_STATUS    OUT NUMBER,
    P_ERR_MSG       OUT VARCHAR2)
  IS
    l_started    TIMESTAMP := SYSTIMESTAMP;
    l_status     DM_BATCH_MASTER.BATCH_STATUS%TYPE;
    l_is_json    NUMBER;
    l_has_rows   NUMBER;
    l_rows       NUMBER;
    l_bad_dates  NUMBER;
    l_attempt    NUMBER;
    l_old_json   VARCHAR2(4000);
    l_new_json   VARCHAR2(4000);
    l_error_msg  VARCHAR2(4000);

    PROCEDURE refuse (p_message IN VARCHAR2) IS
    BEGIN
      ROLLBACK;
      P_ERR_STATUS := PKG_DM_UTIL.C_ERROR;
      P_ERR_MSG    := p_message;
    END refuse;
  BEGIN
    -- Step 1: check the inputs
    IF P_BATCH_ID IS NULL THEN
      refuse('Batch id is required');
      RETURN;
    END IF;

    IF P_CUSTOMER_DATA IS NULL OR DBMS_LOB.GETLENGTH(P_CUSTOMER_DATA) = 0 THEN
      refuse('Customer data is empty');
      RETURN;
    END IF;

    -- Is it real JSON? (STRICT = standard JSON only, e.g. double quotes)
    SELECT CASE WHEN P_CUSTOMER_DATA IS JSON STRICT THEN 1 ELSE 0 END
      INTO l_is_json
      FROM DUAL;
    IF l_is_json = 0 THEN
      refuse('Customer data is not valid JSON');
      RETURN;
    END IF;

    -- Does it contain at least one customer?
    SELECT CASE WHEN JSON_EXISTS(P_CUSTOMER_DATA, '$.customers[0]') THEN 1 ELSE 0 END
      INTO l_has_rows
      FROM DUAL;
    IF l_has_rows = 0 THEN
      refuse('No customer records found (expected a non-empty "customers" array)');
      RETURN;
    END IF;

    -- Step 2: lock the batch; only a CREATED batch may receive data
    BEGIN
      SELECT BATCH_STATUS
        INTO l_status
        FROM DM_BATCH_MASTER
       WHERE BATCH_ID = P_BATCH_ID
         FOR UPDATE;
    EXCEPTION
      WHEN NO_DATA_FOUND THEN
        refuse('Batch ' || P_BATCH_ID || ' not found');
        RETURN;
    END;

    IF l_status <> 'CREATED' THEN
      refuse('Data can only be imported into a CREATED batch (batch '
             || P_BATCH_ID || ' is ' || l_status || ')');
      RETURN;
    END IF;

    -- Step 3: JSON -> rows, all records in ONE set-based INSERT
    INSERT INTO DM_STAGING_CUSTOMER
      (BATCH_ID, SOURCE_ROW_NO, CUSTOMER_CODE, CUSTOMER_NAME, EMAIL, PHONE,
       CUSTOMER_TYPE, DATE_OF_BIRTH, SOURCE_PAYLOAD)
    SELECT P_BATCH_ID,
           jt.row_no,
           SUBSTR(jt.customer_code, 1, 100),
           SUBSTR(jt.customer_name, 1, 250),
           SUBSTR(jt.email,         1, 250),
           SUBSTR(jt.phone,         1, 30),
           SUBSTR(jt.customer_type, 1, 50),
           -- not a real YYYY-MM-DD date -> NULL instead of an error
           TO_DATE(jt.date_of_birth DEFAULT NULL ON CONVERSION ERROR, 'FXYYYY-MM-DD'),
           jt.payload
      FROM JSON_TABLE(P_CUSTOMER_DATA, '$.customers[*]'
             COLUMNS (
               row_no        FOR ORDINALITY,
               customer_code VARCHAR2(4000) PATH '$.customer_code',
               customer_name VARCHAR2(4000) PATH '$.customer_name',
               email         VARCHAR2(4000) PATH '$.email',
               phone         VARCHAR2(4000) PATH '$.phone',
               customer_type VARCHAR2(4000) PATH '$.customer_type',
               date_of_birth VARCHAR2(4000) PATH '$.date_of_birth',
               payload       VARCHAR2(4000) FORMAT JSON PATH '$'
             )) jt;
    l_rows := SQL%ROWCOUNT;

    -- Step 4: count dates that could not be read
    SELECT COUNT(*)
      INTO l_bad_dates
      FROM DM_STAGING_CUSTOMER
     WHERE BATCH_ID = P_BATCH_ID
       AND DATE_OF_BIRTH IS NULL
       AND JSON_VALUE(SOURCE_PAYLOAD, '$.date_of_birth') IS NOT NULL;

    -- Step 5: batch header + attempt history
    -- (direct UPDATE, because PKG_DM_BATCH.UPDATE_BATCH_STATUS_PRC commits
    --  on its own and this must be one all-or-nothing transaction;
    --  CREATED -> UPLOADED is an allowed move in IS_VALID_TRANSITION_FN)
    UPDATE DM_BATCH_MASTER
       SET BATCH_STATUS  = 'UPLOADED',
           TOTAL_RECORDS = l_rows,
           UPDATED_DATE  = SYSTIMESTAMP,
           ERROR_MESSAGE = NULL
     WHERE BATCH_ID = P_BATCH_ID;

    SELECT NVL(MAX(ATTEMPT_NO), 0) + 1
      INTO l_attempt
      FROM DM_BATCH_DETAILS
     WHERE BATCH_ID = P_BATCH_ID
       AND STEP_NAME = 'UPLOAD';

    INSERT INTO DM_BATCH_DETAILS
      (BATCH_ID, STEP_NAME, ATTEMPT_NO, STEP_STATUS, START_DATE, END_DATE,
       PROCESSED_COUNT, SUCCESS_COUNT, FAILED_COUNT)
    VALUES
      (P_BATCH_ID, 'UPLOAD', l_attempt, 'COMPLETED', l_started, SYSTIMESTAMP,
       l_rows, l_rows, 0);

    -- Step 6: audit note
    SELECT JSON_OBJECT('status' VALUE 'CREATED'),
           JSON_OBJECT('status'           VALUE 'UPLOADED',
                       'rows_loaded'      VALUE l_rows,
                       'unreadable_dates' VALUE l_bad_dates)
      INTO l_old_json, l_new_json
      FROM DUAL;

    PKG_DM_UTIL.LOG_AUDIT_PRC(
      P_ACTION_NAME => 'IMPORT_CUSTOMER_DATA',
      P_OBJECT_NAME => 'DM_BATCH_MASTER',
      P_OBJECT_ID   => TO_CHAR(P_BATCH_ID),
      P_OLD_VALUE   => l_old_json,
      P_NEW_VALUE   => l_new_json);

    -- Step 7: save and report success
    COMMIT;
    P_ERR_STATUS := PKG_DM_UTIL.C_SUCCESS;
    P_ERR_MSG    := NULL;

  EXCEPTION
    -- Step 8: unexpected failure - log it, undo everything, report it
    WHEN OTHERS THEN
      l_error_msg := SUBSTR(SQLERRM, 1, 4000);
      PKG_DM_UTIL.LOG_INCIDENT_PRC(
        P_MODULE_NAME    => C_MODULE,
        P_PROCEDURE_NAME => 'IMPORT_CUSTOMER_DATA_PRC',
        P_BATCH_ID       => P_BATCH_ID);
      ROLLBACK;
      P_ERR_STATUS := PKG_DM_UTIL.C_ERROR;
      P_ERR_MSG    := l_error_msg;
  END IMPORT_CUSTOMER_DATA_PRC;

  -- ===================================================================
  -- PROCESS_CUSTOMER_BATCH_PRC
  -- Owns its transaction: COMMIT on success, ROLLBACK on failure.
  -- ===================================================================
  PROCEDURE PROCESS_CUSTOMER_BATCH_PRC (
    P_BATCH_ID   IN  NUMBER,
    P_ERR_STATUS OUT NUMBER,
    P_ERR_MSG    OUT VARCHAR2)
  IS
    C_CHUNK CONSTANT PLS_INTEGER := 5000;   -- rows fetched and inserted per round

    -- one cleaned row on its way to the master table
    TYPE t_row IS RECORD (
      staging_id    NUMBER,
      source_row_no NUMBER,
      customer_code VARCHAR2(100),
      customer_name VARCHAR2(250),
      email         VARCHAR2(250),
      phone         VARCHAR2(30),
      customer_type VARCHAR2(50),
      date_of_birth DATE);
    TYPE t_rows IS TABLE OF t_row;
    TYPE t_ids  IS TABLE OF NUMBER;

    -- ORA-24381 = "error(s) in array DML": raised by FORALL ... SAVE EXCEPTIONS
    e_bulk_errors EXCEPTION;
    PRAGMA EXCEPTION_INIT(e_bulk_errors, -24381);

    CURSOR c_rows IS
      SELECT s.STAGING_ID,
             s.SOURCE_ROW_NO,
             TRIM(s.CUSTOMER_CODE),
             TRIM(REGEXP_REPLACE(s.CUSTOMER_NAME, '[[:space:]]+', ' ')),
             PKG_DM_UTIL.NORMALIZE_EMAIL_FN(s.EMAIL),
             CASE WHEN LENGTH(PKG_DM_UTIL.NORMALIZE_PHONE_FN(s.PHONE)) = 10
                  THEN '+91' || PKG_DM_UTIL.NORMALIZE_PHONE_FN(s.PHONE)
                  ELSE PKG_DM_UTIL.NORMALIZE_PHONE_FN(s.PHONE) END,
             TRIM(s.CUSTOMER_TYPE),
             s.DATE_OF_BIRTH
        FROM DM_STAGING_CUSTOMER s
       WHERE s.BATCH_ID = P_BATCH_ID
         AND s.RECORD_STATUS IN ('VALID', 'WARNING')
         AND NOT EXISTS (SELECT 1 FROM DM_CUSTOMER_MASTER m
                          WHERE m.SOURCE_STAGING_ID = s.STAGING_ID)
       ORDER BY s.SOURCE_ROW_NO;

    l_started     TIMESTAMP := SYSTIMESTAMP;
    l_status      DM_BATCH_MASTER.BATCH_STATUS%TYPE;
    l_rows        t_rows;
    l_failed_ids  t_ids := t_ids();
    l_first_error VARCHAR2(4000);
    l_loaded      NUMBER := 0;
    l_failed_now  NUMBER;
    l_processed   NUMBER;
    l_failed      NUMBER;
    l_invalid     NUMBER;
    l_duplicate   NUMBER;
    l_new_status  DM_BATCH_MASTER.BATCH_STATUS%TYPE;
    l_attempt     NUMBER;
    l_new_json    VARCHAR2(4000);
    l_error_msg   VARCHAR2(4000);
    l_idx         PLS_INTEGER;

    PROCEDURE refuse (p_message IN VARCHAR2) IS
    BEGIN
      ROLLBACK;
      P_ERR_STATUS := PKG_DM_UTIL.C_ERROR;
      P_ERR_MSG    := p_message;
    END refuse;
  BEGIN
    -- Step 1: check the input and lock the batch
    IF P_BATCH_ID IS NULL THEN
      refuse('Batch id is required');
      RETURN;
    END IF;

    BEGIN
      SELECT BATCH_STATUS INTO l_status
        FROM DM_BATCH_MASTER
       WHERE BATCH_ID = P_BATCH_ID
         FOR UPDATE;
    EXCEPTION
      WHEN NO_DATA_FOUND THEN
        refuse('Batch ' || P_BATCH_ID || ' not found');
        RETURN;
    END;

    IF l_status <> 'READY' THEN
      refuse('Only READY batches can be processed (batch ' || P_BATCH_ID || ' is ' || l_status || ')');
      RETURN;
    END IF;

    -- Step 2: bulk load in chunks
    OPEN c_rows;
    LOOP
      FETCH c_rows BULK COLLECT INTO l_rows LIMIT C_CHUNK;
      EXIT WHEN l_rows.COUNT = 0;

      BEGIN
        -- one round trip for the whole chunk; bad rows are set aside, not fatal
        FORALL i IN 1 .. l_rows.COUNT SAVE EXCEPTIONS
          INSERT INTO DM_CUSTOMER_MASTER
            (CUSTOMER_CODE, CUSTOMER_NAME, EMAIL, PHONE, CUSTOMER_TYPE,
             DATE_OF_BIRTH, SOURCE_BATCH_ID, SOURCE_STAGING_ID)
          VALUES
            (l_rows(i).customer_code, l_rows(i).customer_name, l_rows(i).email,
             l_rows(i).phone, l_rows(i).customer_type, l_rows(i).date_of_birth,
             P_BATCH_ID, l_rows(i).staging_id);
        l_loaded := l_loaded + SQL%ROWCOUNT;
      EXCEPTION
        WHEN e_bulk_errors THEN
          l_loaded := l_loaded + SQL%ROWCOUNT;        -- the rows that DID go in
          FOR j IN 1 .. SQL%BULK_EXCEPTIONS.COUNT LOOP
            l_idx := SQL%BULK_EXCEPTIONS(j).ERROR_INDEX;
            l_failed_ids.EXTEND;
            l_failed_ids(l_failed_ids.COUNT) := l_rows(l_idx).staging_id;
            IF l_first_error IS NULL THEN
              l_first_error := 'Row ' || l_rows(l_idx).source_row_no || ': '
                               || SQLERRM(-SQL%BULK_EXCEPTIONS(j).ERROR_CODE);
            END IF;
          END LOOP;
      END;
    END LOOP;
    CLOSE c_rows;

    -- Step 3: row statuses
    FORALL i IN 1 .. l_failed_ids.COUNT
      UPDATE DM_STAGING_CUSTOMER
         SET RECORD_STATUS = 'FAILED', PROCESSED_DATE = SYSTIMESTAMP
       WHERE STAGING_ID = l_failed_ids(i);

    UPDATE DM_STAGING_CUSTOMER s
       SET RECORD_STATUS = 'PROCESSED', PROCESSED_DATE = SYSTIMESTAMP
     WHERE s.BATCH_ID = P_BATCH_ID
       AND s.RECORD_STATUS IN ('VALID', 'WARNING')
       AND EXISTS (SELECT 1 FROM DM_CUSTOMER_MASTER m WHERE m.SOURCE_STAGING_ID = s.STAGING_ID);

    SELECT COUNT(CASE WHEN RECORD_STATUS = 'PROCESSED' THEN 1 END),
           COUNT(CASE WHEN RECORD_STATUS = 'FAILED'    THEN 1 END),
           COUNT(CASE WHEN RECORD_STATUS = 'INVALID'   THEN 1 END),
           COUNT(CASE WHEN RECORD_STATUS = 'DUPLICATE' THEN 1 END)
      INTO l_processed, l_failed, l_invalid, l_duplicate
      FROM DM_STAGING_CUSTOMER
     WHERE BATCH_ID = P_BATCH_ID;

    -- Step 4: finish the batch (READY -> COMPLETED or PARTIAL)
    -- Note: held DUPLICATE rows do not make the batch PARTIAL in the MVP;
    -- loading them after review is a later feature.
    l_new_status := CASE WHEN l_failed > 0 THEN 'PARTIAL' ELSE 'COMPLETED' END;

    UPDATE DM_BATCH_MASTER
       SET BATCH_STATUS      = l_new_status,
           SUCCESS_RECORDS   = l_processed,
           FAILED_RECORDS    = l_invalid + l_failed,
           PROCESSED_RECORDS = l_processed + l_failed + l_invalid + l_duplicate,
           START_DATE        = NVL(START_DATE, l_started),
           END_DATE          = SYSTIMESTAMP,
           UPDATED_DATE      = SYSTIMESTAMP,
           ERROR_MESSAGE     = CASE WHEN l_failed > 0
                                    THEN SUBSTR(l_failed || ' row(s) failed to load. First: ' || l_first_error, 1, 4000)
                               END
     WHERE BATCH_ID = P_BATCH_ID;

    l_failed_now := l_failed_ids.COUNT;   -- SQL cannot read a PL/SQL collection directly

    SELECT NVL(MAX(ATTEMPT_NO), 0) + 1 INTO l_attempt
      FROM DM_BATCH_DETAILS
     WHERE BATCH_ID = P_BATCH_ID AND STEP_NAME = 'PROCESS';

    INSERT INTO DM_BATCH_DETAILS
      (BATCH_ID, STEP_NAME, ATTEMPT_NO, STEP_STATUS, START_DATE, END_DATE,
       PROCESSED_COUNT, SUCCESS_COUNT, FAILED_COUNT, ERROR_MESSAGE)
    VALUES
      (P_BATCH_ID, 'PROCESS', l_attempt, l_new_status, l_started, SYSTIMESTAMP,
       l_loaded + l_failed_now, l_loaded, l_failed_now, l_first_error);

    -- Step 5: audit
    SELECT JSON_OBJECT('status' VALUE l_new_status, 'loaded_now' VALUE l_loaded,
                       'failed_now' VALUE l_failed_now, 'held_duplicates' VALUE l_duplicate)
      INTO l_new_json
      FROM DUAL;

    PKG_DM_UTIL.LOG_AUDIT_PRC(
      P_ACTION_NAME => 'PROCESS_BATCH',
      P_OBJECT_NAME => 'DM_BATCH_MASTER',
      P_OBJECT_ID   => TO_CHAR(P_BATCH_ID),
      P_OLD_VALUE   => '{"status":"READY"}',
      P_NEW_VALUE   => l_new_json);

    COMMIT;
    P_ERR_STATUS := PKG_DM_UTIL.C_SUCCESS;
    P_ERR_MSG    := NULL;

  EXCEPTION
    WHEN OTHERS THEN
      l_error_msg := SUBSTR(SQLERRM, 1, 4000);
      IF c_rows%ISOPEN THEN
        CLOSE c_rows;
      END IF;
      PKG_DM_UTIL.LOG_INCIDENT_PRC(
        P_MODULE_NAME    => C_MODULE,
        P_PROCEDURE_NAME => 'PROCESS_CUSTOMER_BATCH_PRC',
        P_BATCH_ID       => P_BATCH_ID);
      ROLLBACK;
      P_ERR_STATUS := PKG_DM_UTIL.C_ERROR;
      P_ERR_MSG    := l_error_msg;
  END PROCESS_CUSTOMER_BATCH_PRC;

END PKG_DM_INGESTION;
/
