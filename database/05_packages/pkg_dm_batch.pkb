CREATE OR REPLACE PACKAGE BODY PKG_DM_BATCH AS

  C_MODULE CONSTANT VARCHAR2(30) := 'PKG_DM_BATCH';

  -- ===================================================================
  -- CREATE_BATCH_PRC
  -- Creates a new batch (status CREATED) and returns its id.
  -- Owns its transaction: COMMIT on success, ROLLBACK on failure.
  -- ===================================================================
  PROCEDURE CREATE_BATCH_PRC (
    P_BATCH_NAME        IN  VARCHAR2,
    P_SOURCE_NAME       IN  VARCHAR2,
    P_SOURCE_FILE_NAME  IN  VARCHAR2 DEFAULT NULL,
    P_BATCH_ID          OUT NUMBER,
    P_ERR_STATUS        OUT NUMBER,
    P_ERR_MSG           OUT VARCHAR2)
  IS
    l_batch_name  VARCHAR2(4000) := TRIM(P_BATCH_NAME);
    l_source_name VARCHAR2(4000) := TRIM(P_SOURCE_NAME);
    l_file_name   VARCHAR2(4000) := TRIM(P_SOURCE_FILE_NAME);
    l_audit_json  VARCHAR2(4000);
    l_error_msg   VARCHAR2(4000);
  BEGIN
    P_BATCH_ID := NULL;

    -- Step 1: check the inputs (bad input = refuse, no incident needed)
    IF l_batch_name IS NULL THEN
      P_ERR_STATUS := PKG_DM_UTIL.C_ERROR;
      P_ERR_MSG    := 'Batch name is required';
      RETURN;
    END IF;

    IF l_source_name IS NULL THEN
      P_ERR_STATUS := PKG_DM_UTIL.C_ERROR;
      P_ERR_MSG    := 'Source name is required';
      RETURN;
    END IF;

    -- Lengths must fit the table columns
    IF LENGTH(l_batch_name) > 200 THEN
      P_ERR_STATUS := PKG_DM_UTIL.C_ERROR;
      P_ERR_MSG    := 'Batch name must be 200 characters or less';
      RETURN;
    END IF;

    IF LENGTH(l_source_name) > 100 THEN
      P_ERR_STATUS := PKG_DM_UTIL.C_ERROR;
      P_ERR_MSG    := 'Source name must be 100 characters or less';
      RETURN;
    END IF;

    IF LENGTH(l_file_name) > 500 THEN
      P_ERR_STATUS := PKG_DM_UTIL.C_ERROR;
      P_ERR_MSG    := 'Source file name must be 500 characters or less';
      RETURN;
    END IF;

    -- Step 2: insert the batch and get the new id back
    -- (status, counters, created by/date come from the column DEFAULTs)
    INSERT INTO DM_BATCH_MASTER
      (BATCH_NAME, SOURCE_NAME, SOURCE_FILE_NAME, CORRELATION_ID)
    VALUES
      (l_batch_name, l_source_name, l_file_name, PKG_DM_UTIL.GET_CORRELATION_ID_FN)
    RETURNING BATCH_ID INTO P_BATCH_ID;

    -- Step 3: audit note "batch created" (same transaction)
    SELECT JSON_OBJECT('batch_name'  VALUE l_batch_name,
                       'source_name' VALUE l_source_name,
                       'file_name'   VALUE l_file_name,
                       'status'      VALUE 'CREATED')
      INTO l_audit_json
      FROM DUAL;

    PKG_DM_UTIL.LOG_AUDIT_PRC(
      P_ACTION_NAME => 'CREATE_BATCH',
      P_OBJECT_NAME => 'DM_BATCH_MASTER',
      P_OBJECT_ID   => TO_CHAR(P_BATCH_ID),
      P_NEW_VALUE   => l_audit_json);

    -- Step 4: save everything and report success
    COMMIT;
    P_ERR_STATUS := PKG_DM_UTIL.C_SUCCESS;
    P_ERR_MSG    := NULL;

  EXCEPTION
    -- Step 5: unexpected failure - log it, undo, report it
    WHEN OTHERS THEN
      l_error_msg := SUBSTR(SQLERRM, 1, 4000);
      PKG_DM_UTIL.LOG_INCIDENT_PRC(
        P_MODULE_NAME    => C_MODULE,
        P_PROCEDURE_NAME => 'CREATE_BATCH_PRC');
      ROLLBACK;
      P_BATCH_ID   := NULL;
      P_ERR_STATUS := PKG_DM_UTIL.C_ERROR;
      P_ERR_MSG    := l_error_msg;
  END CREATE_BATCH_PRC;

  -- ===================================================================
  -- IS_VALID_TRANSITION_FN
  -- The "traffic rules" for batch statuses. One place, easy to read.
  -- ===================================================================
  FUNCTION IS_VALID_TRANSITION_FN (
    P_FROM IN VARCHAR2,
    P_TO   IN VARCHAR2) RETURN VARCHAR2
  IS
    l_from VARCHAR2(30) := UPPER(TRIM(P_FROM));
    l_to   VARCHAR2(30) := UPPER(TRIM(P_TO));
  BEGIN
    IF (l_from = 'CREATED'    AND l_to IN ('UPLOADED', 'CANCELLED', 'FAILED'))
    OR (l_from = 'UPLOADED'   AND l_to IN ('VALIDATING', 'CANCELLED', 'FAILED'))
    OR (l_from = 'VALIDATING' AND l_to IN ('READY', 'FAILED', 'CANCELLED'))
    OR (l_from = 'READY'      AND l_to IN ('PROCESSING', 'CANCELLED'))
    OR (l_from = 'PROCESSING' AND l_to IN ('COMPLETED', 'PARTIAL', 'FAILED'))
    OR (l_from = 'PARTIAL'    AND l_to IN ('READY'))
    OR (l_from = 'FAILED'     AND l_to IN ('UPLOADED', 'READY'))
    THEN
      RETURN 'Y';
    END IF;
    RETURN 'N';
  END IS_VALID_TRANSITION_FN;

  -- ===================================================================
  -- UPDATE_BATCH_STATUS_PRC
  -- Moves a batch to a new status, only along the allowed paths.
  -- Owns its transaction: COMMIT on success, ROLLBACK on failure.
  -- ===================================================================
  PROCEDURE UPDATE_BATCH_STATUS_PRC (
    P_BATCH_ID   IN  NUMBER,
    P_STATUS     IN  VARCHAR2,
    P_ERR_STATUS OUT NUMBER,
    P_ERR_MSG    OUT VARCHAR2)
  IS
    l_new_status VARCHAR2(4000) := UPPER(TRIM(P_STATUS));
    l_old_status DM_BATCH_MASTER.BATCH_STATUS%TYPE;
    l_old_json   VARCHAR2(4000);
    l_new_json   VARCHAR2(4000);
    l_error_msg  VARCHAR2(4000);

    -- Small helper: refuse with a message (and release the row lock)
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

    IF l_new_status IS NULL THEN
      refuse('New status is required');
      RETURN;
    END IF;

    IF l_new_status NOT IN ('CREATED','UPLOADED','VALIDATING','READY','PROCESSING',
                            'COMPLETED','PARTIAL','FAILED','CANCELLED') THEN
      refuse('Unknown status: ' || SUBSTR(l_new_status, 1, 50));
      RETURN;
    END IF;

    -- Step 2: read the current status and LOCK the row, so nobody else
    -- can change this batch until we COMMIT or ROLLBACK
    BEGIN
      SELECT BATCH_STATUS
        INTO l_old_status
        FROM DM_BATCH_MASTER
       WHERE BATCH_ID = P_BATCH_ID
         FOR UPDATE;
    EXCEPTION
      WHEN NO_DATA_FOUND THEN
        refuse('Batch ' || P_BATCH_ID || ' not found');
        RETURN;
    END;

    -- Step 3: apply the traffic rules
    IF l_old_status = l_new_status THEN
      refuse('Batch ' || P_BATCH_ID || ' is already ' || l_old_status);
      RETURN;
    END IF;

    IF IS_VALID_TRANSITION_FN(l_old_status, l_new_status) = 'N' THEN
      refuse('Status change ' || l_old_status || ' -> ' || l_new_status || ' is not allowed');
      RETURN;
    END IF;

    -- Step 4: change the status and the dates
    UPDATE DM_BATCH_MASTER
       SET BATCH_STATUS = l_new_status,
           UPDATED_DATE = SYSTIMESTAMP,
           -- first time work starts: remember when
           START_DATE   = CASE WHEN l_new_status IN ('VALIDATING', 'PROCESSING')
                               THEN NVL(START_DATE, SYSTIMESTAMP)
                               ELSE START_DATE END,
           -- finished (good or bad): remember when; back to work: clear it
           END_DATE     = CASE WHEN l_new_status IN ('COMPLETED', 'PARTIAL', 'FAILED', 'CANCELLED')
                               THEN SYSTIMESTAMP
                               ELSE NULL END
     WHERE BATCH_ID = P_BATCH_ID;

    -- Step 5: audit note with old and new status
    SELECT JSON_OBJECT('status' VALUE l_old_status),
           JSON_OBJECT('status' VALUE l_new_status)
      INTO l_old_json, l_new_json
      FROM DUAL;

    PKG_DM_UTIL.LOG_AUDIT_PRC(
      P_ACTION_NAME => 'UPDATE_BATCH_STATUS',
      P_OBJECT_NAME => 'DM_BATCH_MASTER',
      P_OBJECT_ID   => TO_CHAR(P_BATCH_ID),
      P_OLD_VALUE   => l_old_json,
      P_NEW_VALUE   => l_new_json);

    -- Step 6: save and report success
    COMMIT;
    P_ERR_STATUS := PKG_DM_UTIL.C_SUCCESS;
    P_ERR_MSG    := NULL;

  EXCEPTION
    -- Step 7: unexpected failure - log it, undo, report it
    WHEN OTHERS THEN
      l_error_msg := SUBSTR(SQLERRM, 1, 4000);
      PKG_DM_UTIL.LOG_INCIDENT_PRC(
        P_MODULE_NAME    => C_MODULE,
        P_PROCEDURE_NAME => 'UPDATE_BATCH_STATUS_PRC',
        P_BATCH_ID       => P_BATCH_ID);
      ROLLBACK;
      P_ERR_STATUS := PKG_DM_UTIL.C_ERROR;
      P_ERR_MSG    := l_error_msg;
  END UPDATE_BATCH_STATUS_PRC;

  -- ===================================================================
  -- GET_BATCH_SUMMARY_PRC
  -- Read-only: opens a cursor on the summary view. No COMMIT needed.
  -- ===================================================================
  PROCEDURE GET_BATCH_SUMMARY_PRC (
    P_BATCH_ID IN  NUMBER,
    P_RESULT   OUT SYS_REFCURSOR)
  IS
  BEGIN
    OPEN P_RESULT FOR
      SELECT *
        FROM DM_BATCH_SUMMARY_V
       WHERE BATCH_ID = P_BATCH_ID;
  EXCEPTION
    WHEN OTHERS THEN
      PKG_DM_UTIL.LOG_INCIDENT_PRC(
        P_MODULE_NAME    => C_MODULE,
        P_PROCEDURE_NAME => 'GET_BATCH_SUMMARY_PRC',
        P_BATCH_ID       => P_BATCH_ID);
      RAISE;
  END GET_BATCH_SUMMARY_PRC;

  -- ===================================================================
  -- RETRY_FAILED_BATCH_PRC
  -- Resets the retryable rows and moves the batch back into the flow.
  -- Owns its transaction: COMMIT on success, ROLLBACK on failure.
  -- (When the validation package is built, it must clear old findings
  --  of a row before validating it again.)
  -- ===================================================================
  PROCEDURE RETRY_FAILED_BATCH_PRC (
    P_BATCH_ID   IN  NUMBER,
    P_ERR_STATUS OUT NUMBER,
    P_ERR_MSG    OUT VARCHAR2)
  IS
    l_old_status DM_BATCH_MASTER.BATCH_STATUS%TYPE;
    l_new_status DM_BATCH_MASTER.BATCH_STATUS%TYPE;
    l_rows_reset NUMBER;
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
    -- Step 1: check the input
    IF P_BATCH_ID IS NULL THEN
      refuse('Batch id is required');
      RETURN;
    END IF;

    -- Step 2: read and lock the batch
    BEGIN
      SELECT BATCH_STATUS
        INTO l_old_status
        FROM DM_BATCH_MASTER
       WHERE BATCH_ID = P_BATCH_ID
         FOR UPDATE;
    EXCEPTION
      WHEN NO_DATA_FOUND THEN
        refuse('Batch ' || P_BATCH_ID || ' not found');
        RETURN;
    END;

    -- Step 3: decide where the batch restarts, and reset its rows
    IF l_old_status = 'PARTIAL' THEN
      -- Rows were validated; only the ones that failed to load go again
      l_new_status := 'READY';
      UPDATE DM_STAGING_CUSTOMER
         SET RECORD_STATUS  = 'VALID',
             PROCESSED_DATE = NULL
       WHERE BATCH_ID      = P_BATCH_ID
         AND RECORD_STATUS = 'FAILED';
      l_rows_reset := SQL%ROWCOUNT;

    ELSIF l_old_status = 'FAILED' THEN
      -- Something broke early: everything not yet loaded starts over
      l_new_status := 'UPLOADED';
      UPDATE DM_STAGING_CUSTOMER
         SET RECORD_STATUS  = 'NEW',
             PROCESSED_DATE = NULL
       WHERE BATCH_ID       = P_BATCH_ID
         AND RECORD_STATUS <> 'PROCESSED';
      l_rows_reset := SQL%ROWCOUNT;

    ELSE
      refuse('Only FAILED or PARTIAL batches can be retried (batch ' || P_BATCH_ID
             || ' is ' || l_old_status || ')');
      RETURN;
    END IF;

    -- Step 4: move the batch back into the flow (same rules as everywhere)
    IF IS_VALID_TRANSITION_FN(l_old_status, l_new_status) = 'N' THEN
      refuse('Status change ' || l_old_status || ' -> ' || l_new_status || ' is not allowed');
      RETURN;
    END IF;

    UPDATE DM_BATCH_MASTER
       SET BATCH_STATUS  = l_new_status,
           UPDATED_DATE  = SYSTIMESTAMP,
           END_DATE      = NULL,
           ERROR_MESSAGE = NULL
     WHERE BATCH_ID = P_BATCH_ID;

    -- Step 5: audit note
    SELECT JSON_OBJECT('status' VALUE l_old_status),
           JSON_OBJECT('status' VALUE l_new_status, 'rows_reset' VALUE l_rows_reset)
      INTO l_old_json, l_new_json
      FROM DUAL;

    PKG_DM_UTIL.LOG_AUDIT_PRC(
      P_ACTION_NAME => 'RETRY_BATCH',
      P_OBJECT_NAME => 'DM_BATCH_MASTER',
      P_OBJECT_ID   => TO_CHAR(P_BATCH_ID),
      P_OLD_VALUE   => l_old_json,
      P_NEW_VALUE   => l_new_json);

    -- Step 6: save and report success
    COMMIT;
    P_ERR_STATUS := PKG_DM_UTIL.C_SUCCESS;
    P_ERR_MSG    := NULL;

  EXCEPTION
    -- Step 7: unexpected failure - log it, undo, report it
    WHEN OTHERS THEN
      l_error_msg := SUBSTR(SQLERRM, 1, 4000);
      PKG_DM_UTIL.LOG_INCIDENT_PRC(
        P_MODULE_NAME    => C_MODULE,
        P_PROCEDURE_NAME => 'RETRY_FAILED_BATCH_PRC',
        P_BATCH_ID       => P_BATCH_ID);
      ROLLBACK;
      P_ERR_STATUS := PKG_DM_UTIL.C_ERROR;
      P_ERR_MSG    := l_error_msg;
  END RETRY_FAILED_BATCH_PRC;

END PKG_DM_BATCH;
/
