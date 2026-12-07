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

END PKG_DM_INGESTION;
/
