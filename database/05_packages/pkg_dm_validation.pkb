-- =====================================================================
-- DataMind AI | PKG_DM_VALIDATION (body)
--
-- How a rule runs: for each RULE_TYPE there is a FIXED SQL template.
-- The only things taken from the rule row are:
--   * the column name - checked against an allowlist, never free text
--   * settings from RULE_CONFIG (min, max, values, pattern) - always passed
--     as bind variables, never glued into the SQL text
-- So a rule can never inject or run arbitrary SQL.
-- =====================================================================
CREATE OR REPLACE PACKAGE BODY PKG_DM_VALIDATION AS

  C_MODULE CONSTANT VARCHAR2(30) := 'PKG_DM_VALIDATION';
  C_TABLE  CONSTANT VARCHAR2(30) := 'DM_STAGING_CUSTOMER';

  -- -------------------------------------------------------------------
  FUNCTION VALIDATE_EMAIL_FN (P_EMAIL IN VARCHAR2) RETURN VARCHAR2 DETERMINISTIC IS
  BEGIN
    IF P_EMAIL IS NULL THEN
      RETURN NULL;
    END IF;
    IF REGEXP_LIKE(TRIM(P_EMAIL),
                   '^[[:alnum:]._%+-]+@[[:alnum:]-]+(\.[[:alnum:]-]+)*\.[[:alpha:]]{2,}$') THEN
      RETURN 'Y';
    END IF;
    RETURN 'N';
  END VALIDATE_EMAIL_FN;

  -- -------------------------------------------------------------------
  FUNCTION VALIDATE_PHONE_FN (P_PHONE IN VARCHAR2) RETURN VARCHAR2 DETERMINISTIC IS
  BEGIN
    IF P_PHONE IS NULL THEN
      RETURN NULL;
    END IF;
    -- only digits and separators allowed (letters such as 'N/A' fail here)
    IF NOT REGEXP_LIKE(P_PHONE, '^[0-9 +().-]+$') THEN
      RETURN 'N';
    END IF;
    IF REGEXP_LIKE(PKG_DM_UTIL.NORMALIZE_PHONE_FN(P_PHONE), '^(\+91)?[6-9][0-9]{9}$') THEN
      RETURN 'Y';
    END IF;
    RETURN 'N';
  END VALIDATE_PHONE_FN;

  -- -------------------------------------------------------------------
  -- Runs ONE rule over all not-yet-processed rows of a batch and stores
  -- a FAIL finding for every row that breaks it. Raises on a broken rule.
  -- -------------------------------------------------------------------
  PROCEDURE run_rule (p_batch_id IN NUMBER, p_rule_id IN NUMBER) IS
    l_rule    DM_VALIDATION_RULE%ROWTYPE;
    l_column  VARCHAR2(128);
    l_col     VARCHAR2(140);
    l_is_date BOOLEAN;
    l_value   VARCHAR2(400);
    l_head    VARCHAR2(4000);
    l_cond    VARCHAR2(4000);
    l_min_num NUMBER;
    l_max_num NUMBER;
    l_min_txt VARCHAR2(100);
    l_max_txt VARCHAR2(100);
    l_min_dt  DATE;
    l_max_dt  DATE;
    l_pattern VARCHAR2(4000);
  BEGIN
    SELECT * INTO l_rule FROM DM_VALIDATION_RULE WHERE RULE_ID = p_rule_id;

    -- 1. Column: allowlist only
    l_column := UPPER(TRIM(l_rule.COLUMN_NAME));
    IF l_column IS NULL OR l_column NOT IN
       ('CUSTOMER_CODE', 'CUSTOMER_NAME', 'EMAIL', 'PHONE', 'CUSTOMER_TYPE', 'DATE_OF_BIRTH') THEN
      RAISE_APPLICATION_ERROR(-20101, 'Rule ' || l_rule.RULE_CODE || ': column '
                              || NVL(l_rule.COLUMN_NAME, '(none)') || ' cannot be validated');
    END IF;
    l_col     := 's.' || DBMS_ASSERT.SIMPLE_SQL_NAME(l_column);
    l_is_date := (l_column = 'DATE_OF_BIRTH');
    -- how the offending value is shown in the message
    l_value   := CASE WHEN l_is_date THEN 'TO_CHAR(' || l_col || ', ''YYYY-MM-DD'')'
                      ELSE 'SUBSTR(' || l_col || ', 1, 100)' END;

    -- 2. Common part: one FAIL row per staged row that matches the condition
    --    binds, in order: :rule_id, :rule_version, :severity, :message, :batch_id
    l_head :=
         'INSERT INTO DM_VALIDATION_RESULT '
      || '  (BATCH_ID, STAGING_ID, RULE_ID, RULE_VERSION, VALIDATION_STATUS, SEVERITY, ERROR_MESSAGE) '
      || 'SELECT s.BATCH_ID, s.STAGING_ID, :rule_id, :rule_version, ''FAIL'', :severity, '
      || '       SUBSTR(:message || NVL2(' || l_value || ', '' (value: '' || ' || l_value || ' || '')'', NULL), 1, 2000) '
      || '  FROM DM_STAGING_CUSTOMER s '
      || ' WHERE s.BATCH_ID = :batch_id '
      || '   AND s.RECORD_STATUS <> ''PROCESSED'' '
      || '   AND ';

    -- 3. Rule-specific condition (fixed template per type)
    CASE l_rule.RULE_TYPE
      WHEN 'REQUIRED' THEN
        l_cond := CASE WHEN l_is_date THEN l_col || ' IS NULL'
                       ELSE 'TRIM(' || l_col || ') IS NULL' END;
        EXECUTE IMMEDIATE l_head || l_cond
          USING l_rule.RULE_ID, l_rule.RULE_VERSION, l_rule.SEVERITY, l_rule.RULE_NAME, p_batch_id;

      WHEN 'EMAIL' THEN
        l_cond := 'PKG_DM_VALIDATION.VALIDATE_EMAIL_FN(' || l_col || ') = ''N''';
        EXECUTE IMMEDIATE l_head || l_cond
          USING l_rule.RULE_ID, l_rule.RULE_VERSION, l_rule.SEVERITY, l_rule.RULE_NAME, p_batch_id;

      WHEN 'PHONE' THEN
        l_cond := 'PKG_DM_VALIDATION.VALIDATE_PHONE_FN(' || l_col || ') = ''N''';
        EXECUTE IMMEDIATE l_head || l_cond
          USING l_rule.RULE_ID, l_rule.RULE_VERSION, l_rule.SEVERITY, l_rule.RULE_NAME, p_batch_id;

      WHEN 'UNIQUE' THEN
        -- used by an EARLIER row of the same batch, or by an existing customer
        l_cond := l_col || ' IS NOT NULL AND ('
               || ' EXISTS (SELECT 1 FROM DM_STAGING_CUSTOMER s2'
               || '          WHERE s2.BATCH_ID = s.BATCH_ID'
               || '            AND s2.' || l_column || ' = ' || l_col
               || '            AND s2.SOURCE_ROW_NO < s.SOURCE_ROW_NO)'
               || ' OR EXISTS (SELECT 1 FROM DM_CUSTOMER_MASTER m'
               || '          WHERE m.' || l_column || ' = ' || l_col
               || '            AND m.SOURCE_STAGING_ID <> s.STAGING_ID))';
        EXECUTE IMMEDIATE l_head || l_cond
          USING l_rule.RULE_ID, l_rule.RULE_VERSION, l_rule.SEVERITY, l_rule.RULE_NAME, p_batch_id;

      WHEN 'LENGTH' THEN
        SELECT JSON_VALUE(l_rule.RULE_CONFIG, '$.min' RETURNING NUMBER),
               JSON_VALUE(l_rule.RULE_CONFIG, '$.max' RETURNING NUMBER)
          INTO l_min_num, l_max_num
          FROM DUAL;
        l_cond := l_col || ' IS NOT NULL AND (LENGTH(TRIM(' || l_col || ')) < :min_len'
               || ' OR LENGTH(TRIM(' || l_col || ')) > :max_len)';
        EXECUTE IMMEDIATE l_head || l_cond
          USING l_rule.RULE_ID, l_rule.RULE_VERSION, l_rule.SEVERITY, l_rule.RULE_NAME, p_batch_id,
                NVL(l_min_num, 0), NVL(l_max_num, 32767);

      WHEN 'RANGE' THEN
        IF NOT l_is_date THEN
          RAISE_APPLICATION_ERROR(-20102, 'Rule ' || l_rule.RULE_CODE || ': RANGE is only supported for dates');
        END IF;
        SELECT JSON_VALUE(l_rule.RULE_CONFIG, '$.min'),
               JSON_VALUE(l_rule.RULE_CONFIG, '$.max')
          INTO l_min_txt, l_max_txt
          FROM DUAL;
        -- 'TODAY' means the day the validation runs
        l_min_dt := CASE WHEN l_min_txt IS NULL THEN DATE '0001-01-01'
                         WHEN UPPER(l_min_txt) = 'TODAY' THEN TRUNC(SYSDATE)
                         ELSE TO_DATE(l_min_txt, 'YYYY-MM-DD') END;
        l_max_dt := CASE WHEN l_max_txt IS NULL THEN DATE '9999-12-31'
                         WHEN UPPER(l_max_txt) = 'TODAY' THEN TRUNC(SYSDATE)
                         ELSE TO_DATE(l_max_txt, 'YYYY-MM-DD') END;
        l_cond := l_col || ' IS NOT NULL AND (' || l_col || ' < :min_date OR ' || l_col || ' > :max_date)';
        EXECUTE IMMEDIATE l_head || l_cond
          USING l_rule.RULE_ID, l_rule.RULE_VERSION, l_rule.SEVERITY, l_rule.RULE_NAME, p_batch_id,
                l_min_dt, l_max_dt;

      WHEN 'LOOKUP' THEN
        -- exact match against the "values" list in the rule config
        l_cond := l_col || ' IS NOT NULL AND ' || l_col || ' NOT IN ('
               || ' SELECT j.v FROM JSON_TABLE(:config, ''$.values[*]'''
               || ' COLUMNS (v VARCHAR2(4000) PATH ''$'')) j)';
        EXECUTE IMMEDIATE l_head || l_cond
          USING l_rule.RULE_ID, l_rule.RULE_VERSION, l_rule.SEVERITY, l_rule.RULE_NAME, p_batch_id,
                l_rule.RULE_CONFIG;

      WHEN 'REGEX' THEN
        SELECT JSON_VALUE(l_rule.RULE_CONFIG, '$.pattern')
          INTO l_pattern
          FROM DUAL;
        IF l_pattern IS NULL OR l_is_date THEN
          RAISE_APPLICATION_ERROR(-20103, 'Rule ' || l_rule.RULE_CODE || ': REGEX needs a "pattern" and a text column');
        END IF;
        l_cond := l_col || ' IS NOT NULL AND NOT REGEXP_LIKE(' || l_col || ', :pattern)';
        EXECUTE IMMEDIATE l_head || l_cond
          USING l_rule.RULE_ID, l_rule.RULE_VERSION, l_rule.SEVERITY, l_rule.RULE_NAME, p_batch_id,
                l_pattern;

      ELSE
        RAISE_APPLICATION_ERROR(-20104, 'Rule ' || l_rule.RULE_CODE || ': unknown rule type ' || l_rule.RULE_TYPE);
    END CASE;
  END run_rule;

  -- ===================================================================
  -- VALIDATE_BATCH_PRC
  -- Owns its transaction: COMMIT on success, ROLLBACK on failure.
  -- ===================================================================
  PROCEDURE VALIDATE_BATCH_PRC (
    P_BATCH_ID   IN  NUMBER,
    P_ERR_STATUS OUT NUMBER,
    P_ERR_MSG    OUT VARCHAR2)
  IS
    l_started   TIMESTAMP := SYSTIMESTAMP;
    l_status    DM_BATCH_MASTER.BATCH_STATUS%TYPE;
    l_rules     NUMBER := 0;
    l_checked   NUMBER;
    l_valid     NUMBER;
    l_warning   NUMBER;
    l_invalid   NUMBER;
    l_findings  NUMBER;
    l_attempt   NUMBER;
    l_new_json  VARCHAR2(4000);
    l_error_msg VARCHAR2(4000);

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

    IF l_status <> 'UPLOADED' THEN
      refuse('Only UPLOADED batches can be validated (batch ' || P_BATCH_ID || ' is ' || l_status || ')');
      RETURN;
    END IF;

    -- Step 2: forget old findings of the rows we are about to check again
    DELETE FROM DM_VALIDATION_RESULT r
     WHERE r.BATCH_ID = P_BATCH_ID
       AND r.STAGING_ID IN (SELECT s.STAGING_ID FROM DM_STAGING_CUSTOMER s
                             WHERE s.BATCH_ID = P_BATCH_ID
                               AND s.RECORD_STATUS <> 'PROCESSED');

    -- Step 3: run every active rule, in priority order
    FOR r IN (SELECT RULE_ID
                FROM DM_VALIDATION_RULE
               WHERE TABLE_NAME = C_TABLE
                 AND IS_ACTIVE = 'Y'
                 AND EFFECTIVE_FROM <= TRUNC(SYSDATE)
                 AND (EFFECTIVE_TO IS NULL OR EFFECTIVE_TO >= TRUNC(SYSDATE))
               ORDER BY RULE_PRIORITY, RULE_ID) LOOP
      run_rule(P_BATCH_ID, r.RULE_ID);
      l_rules := l_rules + 1;
    END LOOP;

    IF l_rules = 0 THEN
      refuse('No active validation rules for ' || C_TABLE);
      RETURN;
    END IF;

    -- Step 4: give every checked row its status from its worst finding
    UPDATE DM_STAGING_CUSTOMER s
       SET RECORD_STATUS = CASE
             WHEN EXISTS (SELECT 1 FROM DM_VALIDATION_RESULT r
                           WHERE r.STAGING_ID = s.STAGING_ID AND r.SEVERITY = 'ERROR')   THEN 'INVALID'
             WHEN EXISTS (SELECT 1 FROM DM_VALIDATION_RESULT r
                           WHERE r.STAGING_ID = s.STAGING_ID AND r.SEVERITY = 'WARNING') THEN 'WARNING'
             ELSE 'VALID' END
     WHERE s.BATCH_ID = P_BATCH_ID
       AND s.RECORD_STATUS <> 'PROCESSED';
    l_checked := SQL%ROWCOUNT;

    SELECT COUNT(CASE WHEN RECORD_STATUS = 'VALID'   THEN 1 END),
           COUNT(CASE WHEN RECORD_STATUS = 'WARNING' THEN 1 END),
           COUNT(CASE WHEN RECORD_STATUS = 'INVALID' THEN 1 END)
      INTO l_valid, l_warning, l_invalid
      FROM DM_STAGING_CUSTOMER
     WHERE BATCH_ID = P_BATCH_ID;

    SELECT COUNT(*) INTO l_findings FROM DM_VALIDATION_RESULT WHERE BATCH_ID = P_BATCH_ID;

    -- Step 5: batch header (UPLOADED -> READY, as one transaction)
    UPDATE DM_BATCH_MASTER
       SET BATCH_STATUS    = 'READY',
           START_DATE      = NVL(START_DATE, l_started),
           FAILED_RECORDS  = l_invalid,
           WARNING_RECORDS = l_warning,
           UPDATED_DATE    = SYSTIMESTAMP,
           ERROR_MESSAGE   = NULL
     WHERE BATCH_ID = P_BATCH_ID;

    SELECT NVL(MAX(ATTEMPT_NO), 0) + 1 INTO l_attempt
      FROM DM_BATCH_DETAILS
     WHERE BATCH_ID = P_BATCH_ID AND STEP_NAME = 'VALIDATE';

    INSERT INTO DM_BATCH_DETAILS
      (BATCH_ID, STEP_NAME, ATTEMPT_NO, STEP_STATUS, START_DATE, END_DATE,
       PROCESSED_COUNT, SUCCESS_COUNT, FAILED_COUNT)
    VALUES
      (P_BATCH_ID, 'VALIDATE', l_attempt, 'COMPLETED', l_started, SYSTIMESTAMP,
       l_checked, l_valid + l_warning, l_invalid);

    -- Step 6: audit
    SELECT JSON_OBJECT('status' VALUE 'READY', 'rules_run' VALUE l_rules,
                       'rows_checked' VALUE l_checked, 'valid' VALUE l_valid,
                       'warning' VALUE l_warning, 'invalid' VALUE l_invalid,
                       'findings' VALUE l_findings)
      INTO l_new_json
      FROM DUAL;

    PKG_DM_UTIL.LOG_AUDIT_PRC(
      P_ACTION_NAME => 'VALIDATE_BATCH',
      P_OBJECT_NAME => 'DM_BATCH_MASTER',
      P_OBJECT_ID   => TO_CHAR(P_BATCH_ID),
      P_OLD_VALUE   => '{"status":"UPLOADED"}',
      P_NEW_VALUE   => l_new_json);

    COMMIT;
    P_ERR_STATUS := PKG_DM_UTIL.C_SUCCESS;
    P_ERR_MSG    := NULL;

  EXCEPTION
    WHEN OTHERS THEN
      l_error_msg := SUBSTR(SQLERRM, 1, 4000);
      PKG_DM_UTIL.LOG_INCIDENT_PRC(
        P_MODULE_NAME    => C_MODULE,
        P_PROCEDURE_NAME => 'VALIDATE_BATCH_PRC',
        P_BATCH_ID       => P_BATCH_ID);
      ROLLBACK;
      P_ERR_STATUS := PKG_DM_UTIL.C_ERROR;
      P_ERR_MSG    := l_error_msg;
  END VALIDATE_BATCH_PRC;

END PKG_DM_VALIDATION;
/
