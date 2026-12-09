-- =====================================================================
-- DataMind AI | PKG_DM_DUPLICATE (body)
-- =====================================================================
CREATE OR REPLACE PACKAGE BODY PKG_DM_DUPLICATE AS

  C_MODULE CONSTANT VARCHAR2(30) := 'PKG_DM_DUPLICATE';

  -- staging_id / customer_id -> group_id, for the batch being processed
  TYPE t_id_map IS TABLE OF NUMBER INDEX BY PLS_INTEGER;
  -- a simple list of ids (for FORALL)
  TYPE t_num_list IS TABLE OF NUMBER;

  -- -------------------------------------------------------------------
  FUNCTION evidence_json (p_with VARCHAR2, p_name NUMBER, p_email NUMBER,
                          p_phone NUMBER, p_dob NUMBER) RETURN VARCHAR2 IS
    FUNCTION b (p NUMBER) RETURN VARCHAR2 IS
    BEGIN
      RETURN CASE WHEN p = 1 THEN 'true' ELSE 'false' END;
    END;
  BEGIN
    RETURN '{"matched_with":"' || p_with || '","name":' || b(p_name) || ',"email":' || b(p_email)
        || ',"phone":' || b(p_phone) || ',"dob":' || b(p_dob) || '}';
  END evidence_json;

  -- -------------------------------------------------------------------
  FUNCTION score (p_name NUMBER, p_email NUMBER, p_phone NUMBER, p_dob NUMBER) RETURN NUMBER IS
  BEGIN
    RETURN p_name * C_WEIGHT_NAME + p_email * C_WEIGHT_EMAIL
         + p_phone * C_WEIGHT_PHONE + p_dob * C_WEIGHT_DOB;
  END score;

  -- -------------------------------------------------------------------
  FUNCTION new_group (p_batch_id NUMBER) RETURN NUMBER IS
    l_group_id NUMBER;
  BEGIN
    INSERT INTO DM_DUPLICATE_GROUP (BATCH_ID) VALUES (p_batch_id)
    RETURNING GROUP_ID INTO l_group_id;
    RETURN l_group_id;
  END new_group;

  -- ===================================================================
  -- DETECT_BATCH_DUPLICATES_PRC
  -- Owns its transaction: COMMIT on success, ROLLBACK on failure.
  -- ===================================================================
  PROCEDURE DETECT_BATCH_DUPLICATES_PRC (
    P_BATCH_ID   IN  NUMBER,
    P_ERR_STATUS OUT NUMBER,
    P_ERR_MSG    OUT VARCHAR2)
  IS
    l_started     TIMESTAMP := SYSTIMESTAMP;
    l_status      DM_BATCH_MASTER.BATCH_STATUS%TYPE;
    l_group_of    t_id_map;   -- staging_id  -> group_id
    l_cust_group  t_id_map;   -- customer_id -> group_id
    l_group_id    NUMBER;
    l_score       NUMBER;
    l_groups      NUMBER;
    l_held        NUMBER;
    l_rows_grouped NUMBER;
    l_attempt     NUMBER;
    l_new_json    VARCHAR2(4000);
    l_error_msg   VARCHAR2(4000);

    PROCEDURE refuse (p_message IN VARCHAR2) IS
    BEGIN
      ROLLBACK;
      P_ERR_STATUS := PKG_DM_UTIL.C_ERROR;
      P_ERR_MSG    := p_message;
    END refuse;

    PROCEDURE add_member (p_group NUMBER, p_staging NUMBER, p_customer NUMBER,
                          p_role VARCHAR2, p_score NUMBER, p_evidence VARCHAR2) IS
    BEGIN
      INSERT INTO DM_DUPLICATE_MEMBER
        (GROUP_ID, STAGING_ID, CUSTOMER_ID, MEMBER_ROLE, MEMBER_SCORE, MATCH_EVIDENCE)
      VALUES
        (p_group, p_staging, p_customer, p_role, p_score, p_evidence);
    END add_member;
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
      refuse('Duplicates can only be detected for READY batches (batch '
             || P_BATCH_ID || ' is ' || l_status || ')');
      RETURN;
    END IF;

    -- re-running would delete the groups, and with them people's decisions
    SELECT COUNT(*) INTO l_groups
      FROM DM_DUPLICATE_GROUP
     WHERE BATCH_ID = P_BATCH_ID AND GROUP_STATUS <> 'PENDING';
    IF l_groups > 0 THEN
      refuse('Duplicates of batch ' || P_BATCH_ID || ' were already reviewed ('
             || l_groups || ' group(s)); detection cannot run again');
      RETURN;
    END IF;

    -- Step 2: start clean - forget earlier groups, release held rows
    DELETE FROM DM_DUPLICATE_MEMBER
     WHERE GROUP_ID IN (SELECT GROUP_ID FROM DM_DUPLICATE_GROUP WHERE BATCH_ID = P_BATCH_ID);
    DELETE FROM DM_DUPLICATE_GROUP WHERE BATCH_ID = P_BATCH_ID;

    -- held rows get back the status their validation findings give them
    UPDATE DM_STAGING_CUSTOMER s
       SET RECORD_STATUS = CASE
             WHEN EXISTS (SELECT 1 FROM DM_VALIDATION_RESULT r
                           WHERE r.STAGING_ID = s.STAGING_ID AND r.SEVERITY = 'ERROR')   THEN 'INVALID'
             WHEN EXISTS (SELECT 1 FROM DM_VALIDATION_RESULT r
                           WHERE r.STAGING_ID = s.STAGING_ID AND r.SEVERITY = 'WARNING') THEN 'WARNING'
             ELSE 'VALID' END
     WHERE s.BATCH_ID = P_BATCH_ID
       AND s.RECORD_STATUS = 'DUPLICATE';

    -- Step 3: pairs INSIDE the batch.
    -- c = normalised rows; p = pairs sharing an email or a phone (blocking);
    -- earlier row = a, later row = b. Ordered so each later row joins the
    -- group of the EARLIEST row it matches.
    FOR pr IN (
      -- MATERIALIZE: compute the cleaned values ONCE into a temporary result
      -- (c is used four times below). Invalid emails/phones become NULL so
      -- placeholders like 'x@y', 'N/A' or '999999999999999' never "match".
      WITH c AS (
        SELECT /*+ MATERIALIZE */ STAGING_ID, SOURCE_ROW_NO,
               PKG_DM_UTIL.NORMALIZE_TEXT_FN(CUSTOMER_NAME)               AS nm,
               CASE WHEN PKG_DM_VALIDATION.VALIDATE_EMAIL_FN(EMAIL) = 'Y'
                    THEN PKG_DM_UTIL.NORMALIZE_EMAIL_FN(EMAIL) END        AS em,
               CASE WHEN PKG_DM_VALIDATION.VALIDATE_PHONE_FN(PHONE) = 'Y'
                    THEN SUBSTR(PKG_DM_UTIL.NORMALIZE_PHONE_FN(PHONE), -10) END AS ph,
               DATE_OF_BIRTH                                              AS dob
          FROM DM_STAGING_CUSTOMER
         WHERE BATCH_ID = P_BATCH_ID
           AND RECORD_STATUS IN ('VALID', 'WARNING', 'INVALID')),
      p AS (
        SELECT a.STAGING_ID AS a_id, b.STAGING_ID AS b_id
          FROM c a JOIN c b ON b.em = a.em AND b.SOURCE_ROW_NO > a.SOURCE_ROW_NO
        UNION
        SELECT a.STAGING_ID, b.STAGING_ID
          FROM c a JOIN c b ON b.ph = a.ph AND b.SOURCE_ROW_NO > a.SOURCE_ROW_NO)
      SELECT a.STAGING_ID AS a_id, a.SOURCE_ROW_NO AS a_row,
             b.STAGING_ID AS b_id, b.SOURCE_ROW_NO AS b_row,
             CASE WHEN a.nm  = b.nm  THEN 1 ELSE 0 END AS m_name,
             CASE WHEN a.em  = b.em  THEN 1 ELSE 0 END AS m_email,
             CASE WHEN a.ph  = b.ph  THEN 1 ELSE 0 END AS m_phone,
             CASE WHEN a.dob = b.dob THEN 1 ELSE 0 END AS m_dob
        FROM p
        JOIN c a ON a.STAGING_ID = p.a_id
        JOIN c b ON b.STAGING_ID = p.b_id
       ORDER BY b.SOURCE_ROW_NO, a.SOURCE_ROW_NO)
    LOOP
      l_score := score(pr.m_name, pr.m_email, pr.m_phone, pr.m_dob);
      -- a row joins only ONE group: the first good match wins
      IF l_score >= C_THRESHOLD AND NOT l_group_of.EXISTS(pr.b_id) THEN
        IF l_group_of.EXISTS(pr.a_id) THEN
          l_group_id := l_group_of(pr.a_id);
        ELSE
          l_group_id := new_group(P_BATCH_ID);
          add_member(l_group_id, pr.a_id, NULL, 'ORIGINAL', NULL, NULL);
          l_group_of(pr.a_id) := l_group_id;
        END IF;
        add_member(l_group_id, pr.b_id, NULL, 'CANDIDATE', l_score,
                   evidence_json('row ' || pr.a_row, pr.m_name, pr.m_email, pr.m_phone, pr.m_dob));
        l_group_of(pr.b_id) := l_group_id;
      END IF;
    END LOOP;

    -- Step 4: pairs against EXISTING customers (from other batches)
    FOR pr IN (
      -- MATERIALIZE: compute the cleaned values ONCE into a temporary result
      -- (c is used four times below). Invalid emails/phones become NULL so
      -- placeholders like 'x@y', 'N/A' or '999999999999999' never "match".
      WITH c AS (
        SELECT /*+ MATERIALIZE */ STAGING_ID, SOURCE_ROW_NO,
               PKG_DM_UTIL.NORMALIZE_TEXT_FN(CUSTOMER_NAME)               AS nm,
               CASE WHEN PKG_DM_VALIDATION.VALIDATE_EMAIL_FN(EMAIL) = 'Y'
                    THEN PKG_DM_UTIL.NORMALIZE_EMAIL_FN(EMAIL) END        AS em,
               CASE WHEN PKG_DM_VALIDATION.VALIDATE_PHONE_FN(PHONE) = 'Y'
                    THEN SUBSTR(PKG_DM_UTIL.NORMALIZE_PHONE_FN(PHONE), -10) END AS ph,
               DATE_OF_BIRTH                                              AS dob
          FROM DM_STAGING_CUSTOMER
         WHERE BATCH_ID = P_BATCH_ID
           AND RECORD_STATUS IN ('VALID', 'WARNING', 'INVALID')),
      m AS (
        SELECT /*+ MATERIALIZE */ CUSTOMER_ID,
               PKG_DM_UTIL.NORMALIZE_TEXT_FN(CUSTOMER_NAME)               AS nm,
               CASE WHEN PKG_DM_VALIDATION.VALIDATE_EMAIL_FN(EMAIL) = 'Y'
                    THEN PKG_DM_UTIL.NORMALIZE_EMAIL_FN(EMAIL) END        AS em,
               CASE WHEN PKG_DM_VALIDATION.VALIDATE_PHONE_FN(PHONE) = 'Y'
                    THEN SUBSTR(PKG_DM_UTIL.NORMALIZE_PHONE_FN(PHONE), -10) END AS ph,
               DATE_OF_BIRTH                                              AS dob
          FROM DM_CUSTOMER_MASTER
         WHERE SOURCE_BATCH_ID <> P_BATCH_ID),
      p AS (
        SELECT m.CUSTOMER_ID AS m_id, c.STAGING_ID AS c_id FROM m JOIN c ON c.em = m.em
        UNION
        SELECT m.CUSTOMER_ID, c.STAGING_ID FROM m JOIN c ON c.ph = m.ph)
      SELECT m.CUSTOMER_ID AS m_id, c.STAGING_ID AS c_id,
             CASE WHEN m.nm  = c.nm  THEN 1 ELSE 0 END AS m_name,
             CASE WHEN m.em  = c.em  THEN 1 ELSE 0 END AS m_email,
             CASE WHEN m.ph  = c.ph  THEN 1 ELSE 0 END AS m_phone,
             CASE WHEN m.dob = c.dob THEN 1 ELSE 0 END AS m_dob
        FROM p
        JOIN m ON m.CUSTOMER_ID = p.m_id
        JOIN c ON c.STAGING_ID  = p.c_id
       ORDER BY c.SOURCE_ROW_NO, m.CUSTOMER_ID)
    LOOP
      l_score := score(pr.m_name, pr.m_email, pr.m_phone, pr.m_dob);
      IF l_score >= C_THRESHOLD THEN
        IF l_group_of.EXISTS(pr.c_id) THEN
          -- row is already in a batch group: link the customer to that group
          l_group_id := l_group_of(pr.c_id);
          IF NOT l_cust_group.EXISTS(pr.m_id) THEN
            add_member(l_group_id, NULL, pr.m_id, 'ORIGINAL', NULL, NULL);
            l_cust_group(pr.m_id) := l_group_id;
          END IF;
        ELSE
          IF l_cust_group.EXISTS(pr.m_id) THEN
            l_group_id := l_cust_group(pr.m_id);
          ELSE
            l_group_id := new_group(P_BATCH_ID);
            add_member(l_group_id, NULL, pr.m_id, 'ORIGINAL', NULL, NULL);
            l_cust_group(pr.m_id) := l_group_id;
          END IF;
          add_member(l_group_id, pr.c_id, NULL, 'CANDIDATE', l_score,
                     evidence_json('customer ' || pr.m_id, pr.m_name, pr.m_email, pr.m_phone, pr.m_dob));
          l_group_of(pr.c_id) := l_group_id;
        END IF;
      END IF;
    END LOOP;

    -- Step 5: group score and type from its candidates
    UPDATE DM_DUPLICATE_GROUP g
       SET (MATCH_SCORE, MATCH_TYPE) =
           (SELECT MAX(mb.MEMBER_SCORE),
                   CASE WHEN MIN(mb.MEMBER_SCORE) = 100 THEN 'EXACT' ELSE 'POTENTIAL' END
              FROM DM_DUPLICATE_MEMBER mb
             WHERE mb.GROUP_ID = g.GROUP_ID AND mb.MEMBER_ROLE = 'CANDIDATE')
     WHERE g.BATCH_ID = P_BATCH_ID;

    -- Step 6: hold rows for review (only loadable rows; INVALID stays INVALID)
    --   * every CANDIDATE row
    --   * every staged row in a group that contains an existing customer
    UPDATE DM_STAGING_CUSTOMER s
       SET RECORD_STATUS = 'DUPLICATE'
     WHERE s.BATCH_ID = P_BATCH_ID
       AND s.RECORD_STATUS IN ('VALID', 'WARNING')
       AND EXISTS (
             SELECT 1
               FROM DM_DUPLICATE_MEMBER mb
               JOIN DM_DUPLICATE_GROUP g ON g.GROUP_ID = mb.GROUP_ID
              WHERE g.BATCH_ID = P_BATCH_ID
                AND mb.STAGING_ID = s.STAGING_ID
                AND (mb.MEMBER_ROLE = 'CANDIDATE'
                     OR EXISTS (SELECT 1 FROM DM_DUPLICATE_MEMBER m2
                                 WHERE m2.GROUP_ID = mb.GROUP_ID AND m2.CUSTOMER_ID IS NOT NULL)));
    l_held := SQL%ROWCOUNT;

    SELECT COUNT(*) INTO l_groups FROM DM_DUPLICATE_GROUP WHERE BATCH_ID = P_BATCH_ID;
    l_rows_grouped := l_group_of.COUNT;   -- SQL cannot read a PL/SQL collection directly

    -- Step 7: attempt history + audit
    SELECT NVL(MAX(ATTEMPT_NO), 0) + 1 INTO l_attempt
      FROM DM_BATCH_DETAILS
     WHERE BATCH_ID = P_BATCH_ID AND STEP_NAME = 'DEDUPLICATE';

    INSERT INTO DM_BATCH_DETAILS
      (BATCH_ID, STEP_NAME, ATTEMPT_NO, STEP_STATUS, START_DATE, END_DATE,
       PROCESSED_COUNT, SUCCESS_COUNT, FAILED_COUNT)
    VALUES
      (P_BATCH_ID, 'DEDUPLICATE', l_attempt, 'COMPLETED', l_started, SYSTIMESTAMP,
       l_rows_grouped, l_groups, l_held);

    SELECT JSON_OBJECT('groups' VALUE l_groups, 'rows_held' VALUE l_held,
                       'threshold' VALUE C_THRESHOLD)
      INTO l_new_json
      FROM DUAL;

    PKG_DM_UTIL.LOG_AUDIT_PRC(
      P_ACTION_NAME => 'DETECT_DUPLICATES',
      P_OBJECT_NAME => 'DM_BATCH_MASTER',
      P_OBJECT_ID   => TO_CHAR(P_BATCH_ID),
      P_NEW_VALUE   => l_new_json);

    UPDATE DM_BATCH_MASTER SET UPDATED_DATE = SYSTIMESTAMP WHERE BATCH_ID = P_BATCH_ID;

    COMMIT;
    P_ERR_STATUS := PKG_DM_UTIL.C_SUCCESS;
    P_ERR_MSG    := NULL;

  EXCEPTION
    WHEN OTHERS THEN
      l_error_msg := SUBSTR(SQLERRM, 1, 4000);
      PKG_DM_UTIL.LOG_INCIDENT_PRC(
        P_MODULE_NAME    => C_MODULE,
        P_PROCEDURE_NAME => 'DETECT_BATCH_DUPLICATES_PRC',
        P_BATCH_ID       => P_BATCH_ID);
      ROLLBACK;
      P_ERR_STATUS := PKG_DM_UTIL.C_ERROR;
      P_ERR_MSG    := l_error_msg;
  END DETECT_BATCH_DUPLICATES_PRC;

  -- ===================================================================
  -- REVIEW_GROUP_PRC
  -- Owns its transaction: COMMIT on success, ROLLBACK on failure.
  -- ===================================================================
  PROCEDURE REVIEW_GROUP_PRC (
    P_GROUP_ID      IN  NUMBER,
    P_DECISION      IN  VARCHAR2,
    P_REVIEWED_BY   IN  VARCHAR2 DEFAULT NULL,
    P_NOTE          IN  VARCHAR2 DEFAULT NULL,
    P_ROWS_RELEASED OUT NUMBER,
    P_ROWS_LOADED   OUT NUMBER,
    P_ROWS_FAILED   OUT NUMBER,
    P_ERR_STATUS    OUT NUMBER,
    P_ERR_MSG       OUT VARCHAR2)
  IS
    l_decision     VARCHAR2(4000) := UPPER(TRIM(P_DECISION));
    l_reviewer     VARCHAR2(100)  := NVL(SUBSTR(TRIM(P_REVIEWED_BY), 1, 100),
                                         SYS_CONTEXT('USERENV', 'SESSION_USER'));
    l_group        DM_DUPLICATE_GROUP%ROWTYPE;
    l_batch_status DM_BATCH_MASTER.BATCH_STATUS%TYPE;
    l_released     t_num_list := t_num_list();
    l_loaded       NUMBER := 0;
    l_failed       NUMBER := 0;
    l_processed    NUMBER;
    l_row_failed   NUMBER;
    l_invalid      NUMBER;
    l_duplicate    NUMBER;
    l_new_json     VARCHAR2(4000);
    l_error_msg    VARCHAR2(4000);

    PROCEDURE refuse (p_message IN VARCHAR2) IS
    BEGIN
      ROLLBACK;
      P_ERR_STATUS := PKG_DM_UTIL.C_ERROR;
      P_ERR_MSG    := p_message;
    END refuse;
  BEGIN
    P_ROWS_RELEASED := 0;
    P_ROWS_LOADED   := 0;
    P_ROWS_FAILED   := 0;

    -- Step 1: check the inputs, lock the group and its batch
    IF P_GROUP_ID IS NULL THEN
      refuse('Group id is required');
      RETURN;
    END IF;

    IF l_decision IS NULL OR l_decision NOT IN ('CONFIRMED', 'REJECTED') THEN
      refuse('Decision must be CONFIRMED (same customer) or REJECTED (different customers)');
      RETURN;
    END IF;

    BEGIN
      SELECT * INTO l_group FROM DM_DUPLICATE_GROUP WHERE GROUP_ID = P_GROUP_ID FOR UPDATE;
    EXCEPTION
      WHEN NO_DATA_FOUND THEN
        refuse('Duplicate group ' || P_GROUP_ID || ' not found');
        RETURN;
    END;

    IF l_group.GROUP_STATUS <> 'PENDING' THEN
      refuse('Group ' || P_GROUP_ID || ' is already ' || l_group.GROUP_STATUS);
      RETURN;
    END IF;

    SELECT BATCH_STATUS INTO l_batch_status
      FROM DM_BATCH_MASTER
     WHERE BATCH_ID = l_group.BATCH_ID
       FOR UPDATE;

    IF l_batch_status NOT IN ('READY', 'COMPLETED', 'PARTIAL') THEN
      refuse('Groups can only be reviewed while the batch is READY, COMPLETED or PARTIAL (batch '
             || l_group.BATCH_ID || ' is ' || l_batch_status || ')');
      RETURN;
    END IF;

    -- Step 2: record the decision
    UPDATE DM_DUPLICATE_GROUP
       SET GROUP_STATUS  = l_decision,
           REVIEWED_BY   = l_reviewer,
           REVIEWED_DATE = SYSTIMESTAMP,
           REVIEW_NOTE   = SUBSTR(P_NOTE, 1, 500)
     WHERE GROUP_ID = P_GROUP_ID;

    -- Step 3: different customers -> release the held rows
    IF l_decision = 'REJECTED' THEN
      SELECT mb.STAGING_ID
        BULK COLLECT INTO l_released
        FROM DM_DUPLICATE_MEMBER mb
        JOIN DM_STAGING_CUSTOMER s ON s.STAGING_ID = mb.STAGING_ID
       WHERE mb.GROUP_ID = P_GROUP_ID
         AND s.RECORD_STATUS = 'DUPLICATE';
      P_ROWS_RELEASED := l_released.COUNT;

      -- back to the status their validation findings give them
      FORALL i IN 1 .. l_released.COUNT
        UPDATE DM_STAGING_CUSTOMER s
           SET RECORD_STATUS = CASE
                 WHEN EXISTS (SELECT 1 FROM DM_VALIDATION_RESULT r
                               WHERE r.STAGING_ID = s.STAGING_ID AND r.SEVERITY = 'ERROR')   THEN 'INVALID'
                 WHEN EXISTS (SELECT 1 FROM DM_VALIDATION_RESULT r
                               WHERE r.STAGING_ID = s.STAGING_ID AND r.SEVERITY = 'WARNING') THEN 'WARNING'
                 ELSE 'VALID' END
         WHERE s.STAGING_ID = l_released(i);

      -- Step 4: the batch already finished loading -> load these rows now
      IF l_batch_status IN ('COMPLETED', 'PARTIAL') THEN
        FOR r IN (
          SELECT s.STAGING_ID,
                 TRIM(s.CUSTOMER_CODE)                      AS customer_code,
                 PKG_DM_UTIL.CLEAN_NAME_FN(s.CUSTOMER_NAME) AS customer_name,
                 PKG_DM_UTIL.NORMALIZE_EMAIL_FN(s.EMAIL)    AS email,
                 PKG_DM_UTIL.CLEAN_PHONE_FN(s.PHONE)        AS phone,
                 TRIM(s.CUSTOMER_TYPE)                      AS customer_type,
                 s.DATE_OF_BIRTH
            FROM DM_DUPLICATE_MEMBER mb
            JOIN DM_STAGING_CUSTOMER s ON s.STAGING_ID = mb.STAGING_ID
           WHERE mb.GROUP_ID = P_GROUP_ID
             AND s.RECORD_STATUS IN ('VALID', 'WARNING')
             AND NOT EXISTS (SELECT 1 FROM DM_CUSTOMER_MASTER m WHERE m.SOURCE_STAGING_ID = s.STAGING_ID))
        LOOP
          BEGIN
            INSERT INTO DM_CUSTOMER_MASTER
              (CUSTOMER_CODE, CUSTOMER_NAME, EMAIL, PHONE, CUSTOMER_TYPE,
               DATE_OF_BIRTH, SOURCE_BATCH_ID, SOURCE_STAGING_ID)
            VALUES
              (r.customer_code, r.customer_name, r.email, r.phone, r.customer_type,
               r.DATE_OF_BIRTH, l_group.BATCH_ID, r.STAGING_ID);
            UPDATE DM_STAGING_CUSTOMER
               SET RECORD_STATUS = 'PROCESSED', PROCESSED_DATE = SYSTIMESTAMP
             WHERE STAGING_ID = r.STAGING_ID;
            l_loaded := l_loaded + 1;
          EXCEPTION
            -- e.g. its customer code was taken by another batch in the meantime
            WHEN DUP_VAL_ON_INDEX THEN
              UPDATE DM_STAGING_CUSTOMER
                 SET RECORD_STATUS = 'FAILED', PROCESSED_DATE = SYSTIMESTAMP
               WHERE STAGING_ID = r.STAGING_ID;
              l_failed := l_failed + 1;
          END;
        END LOOP;

        -- keep the batch counters true
        SELECT COUNT(CASE WHEN RECORD_STATUS = 'PROCESSED' THEN 1 END),
               COUNT(CASE WHEN RECORD_STATUS = 'FAILED'    THEN 1 END),
               COUNT(CASE WHEN RECORD_STATUS = 'INVALID'   THEN 1 END),
               COUNT(CASE WHEN RECORD_STATUS = 'DUPLICATE' THEN 1 END)
          INTO l_processed, l_row_failed, l_invalid, l_duplicate
          FROM DM_STAGING_CUSTOMER
         WHERE BATCH_ID = l_group.BATCH_ID;

        UPDATE DM_BATCH_MASTER
           SET SUCCESS_RECORDS   = l_processed,
               FAILED_RECORDS    = l_invalid + l_row_failed,
               PROCESSED_RECORDS = l_processed + l_row_failed + l_invalid + l_duplicate,
               UPDATED_DATE      = SYSTIMESTAMP
         WHERE BATCH_ID = l_group.BATCH_ID;
      END IF;
    END IF;

    P_ROWS_LOADED := l_loaded;
    P_ROWS_FAILED := l_failed;

    -- Step 5: audit
    SELECT JSON_OBJECT('status' VALUE l_decision, 'reviewed_by' VALUE l_reviewer,
                       'rows_released' VALUE P_ROWS_RELEASED, 'rows_loaded' VALUE l_loaded,
                       'rows_failed' VALUE l_failed, 'batch_id' VALUE l_group.BATCH_ID)
      INTO l_new_json
      FROM DUAL;

    PKG_DM_UTIL.LOG_AUDIT_PRC(
      P_ACTION_NAME => 'REVIEW_DUPLICATE_GROUP',
      P_OBJECT_NAME => 'DM_DUPLICATE_GROUP',
      P_OBJECT_ID   => TO_CHAR(P_GROUP_ID),
      P_OLD_VALUE   => '{"status":"PENDING"}',
      P_NEW_VALUE   => l_new_json);

    COMMIT;
    P_ERR_STATUS := PKG_DM_UTIL.C_SUCCESS;
    P_ERR_MSG    := NULL;

  EXCEPTION
    WHEN OTHERS THEN
      l_error_msg := SUBSTR(SQLERRM, 1, 4000);
      PKG_DM_UTIL.LOG_INCIDENT_PRC(
        P_MODULE_NAME    => C_MODULE,
        P_PROCEDURE_NAME => 'REVIEW_GROUP_PRC',
        P_BATCH_ID       => l_group.BATCH_ID);
      ROLLBACK;
      P_ROWS_RELEASED := 0;
      P_ROWS_LOADED   := 0;
      P_ROWS_FAILED   := 0;
      P_ERR_STATUS    := PKG_DM_UTIL.C_ERROR;
      P_ERR_MSG       := l_error_msg;
  END REVIEW_GROUP_PRC;

  -- ===================================================================
  -- GET_DUPLICATE_GROUPS_PRC  (read-only)
  -- ===================================================================
  PROCEDURE GET_DUPLICATE_GROUPS_PRC (
    P_BATCH_ID IN  NUMBER,
    P_RESULT   OUT SYS_REFCURSOR)
  IS
  BEGIN
    OPEN P_RESULT FOR
      SELECT g.GROUP_ID, g.MATCH_TYPE, g.MATCH_SCORE, g.GROUP_STATUS,
             g.REVIEWED_BY, g.REVIEWED_DATE, g.REVIEW_NOTE,
             mb.MEMBER_ID, mb.MEMBER_ROLE, mb.MEMBER_SCORE, mb.MATCH_EVIDENCE,
             CASE WHEN mb.STAGING_ID IS NOT NULL THEN 'STAGING' ELSE 'CUSTOMER' END AS MEMBER_SOURCE,
             mb.STAGING_ID, s.SOURCE_ROW_NO, s.RECORD_STATUS,
             mb.CUSTOMER_ID,
             NVL(s.CUSTOMER_CODE, c.CUSTOMER_CODE) AS CUSTOMER_CODE,
             NVL(s.CUSTOMER_NAME, c.CUSTOMER_NAME) AS CUSTOMER_NAME,
             NVL(s.EMAIL,         c.EMAIL)         AS EMAIL,
             NVL(s.PHONE,         c.PHONE)         AS PHONE,
             NVL(s.DATE_OF_BIRTH, c.DATE_OF_BIRTH) AS DATE_OF_BIRTH
        FROM DM_DUPLICATE_GROUP g
        JOIN DM_DUPLICATE_MEMBER mb ON mb.GROUP_ID = g.GROUP_ID
        LEFT JOIN DM_STAGING_CUSTOMER s ON s.STAGING_ID  = mb.STAGING_ID
        LEFT JOIN DM_CUSTOMER_MASTER  c ON c.CUSTOMER_ID = mb.CUSTOMER_ID
       WHERE g.BATCH_ID = P_BATCH_ID
       ORDER BY g.GROUP_ID,
                CASE mb.MEMBER_ROLE WHEN 'ORIGINAL' THEN 0 ELSE 1 END,
                s.SOURCE_ROW_NO, mb.MEMBER_ID;
  EXCEPTION
    WHEN OTHERS THEN
      PKG_DM_UTIL.LOG_INCIDENT_PRC(
        P_MODULE_NAME    => C_MODULE,
        P_PROCEDURE_NAME => 'GET_DUPLICATE_GROUPS_PRC',
        P_BATCH_ID       => P_BATCH_ID);
      RAISE;
  END GET_DUPLICATE_GROUPS_PRC;

END PKG_DM_DUPLICATE;
/
