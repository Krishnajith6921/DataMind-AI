-- =====================================================================
-- DataMind AI | DM_BATCH_SUMMARY_V
-- One row per batch with everything the dashboard needs:
-- header data, live row counts from staging, validation findings,
-- attempts, open incidents, duration and the statuses it may move to.
-- Used by PKG_DM_BATCH.GET_BATCH_SUMMARY_PRC.
-- Install order: after the PKG_DM_BATCH spec (uses IS_VALID_TRANSITION_FN).
-- =====================================================================
CREATE OR REPLACE VIEW DM_BATCH_SUMMARY_V AS
SELECT
    m.BATCH_ID,
    m.BATCH_NAME,
    m.SOURCE_NAME,
    m.SOURCE_FILE_NAME,
    m.BATCH_STATUS,
    -- counters kept on the batch header
    m.TOTAL_RECORDS,
    m.PROCESSED_RECORDS,
    m.SUCCESS_RECORDS,
    m.FAILED_RECORDS,
    m.WARNING_RECORDS,
    ROUND(m.SUCCESS_RECORDS * 100 / NULLIF(m.TOTAL_RECORDS, 0), 2) AS SUCCESS_PCT,
    -- live counts from the staging rows
    NVL(s.STAGED_ROWS, 0)    AS STAGED_ROWS,
    NVL(s.ROWS_NEW, 0)       AS ROWS_NEW,
    NVL(s.ROWS_VALID, 0)     AS ROWS_VALID,
    NVL(s.ROWS_WARNING, 0)   AS ROWS_WARNING,
    NVL(s.ROWS_INVALID, 0)   AS ROWS_INVALID,
    NVL(s.ROWS_DUPLICATE, 0) AS ROWS_DUPLICATE,
    NVL(s.ROWS_PROCESSED, 0) AS ROWS_PROCESSED,
    NVL(s.ROWS_FAILED, 0)    AS ROWS_FAILED,
    -- validation findings
    NVL(v.VALIDATION_ERRORS, 0)   AS VALIDATION_ERRORS,
    NVL(v.VALIDATION_WARNINGS, 0) AS VALIDATION_WARNINGS,
    -- history and problems
    (SELECT COUNT(*) FROM DM_BATCH_DETAILS d
      WHERE d.BATCH_ID = m.BATCH_ID) AS ATTEMPTS,
    (SELECT COUNT(*) FROM DM_DUPLICATE_GROUP g
      WHERE g.BATCH_ID = m.BATCH_ID AND g.GROUP_STATUS = 'PENDING') AS PENDING_REVIEWS,
    (SELECT COUNT(*) FROM DM_DATABASE_INCIDENT i
      WHERE i.BATCH_ID = m.BATCH_ID
        AND i.INCIDENT_STATUS IN ('OPEN', 'ANALYZING')) AS OPEN_INCIDENTS,
    -- timing
    m.CREATED_BY,
    m.CREATED_DATE,
    m.START_DATE,
    m.END_DATE,
    -- elapsed: first work started -> finished (includes waiting between steps)
    CASE WHEN m.START_DATE IS NOT NULL THEN
      ROUND((CAST(NVL(m.END_DATE, SYSTIMESTAMP) AS DATE) - CAST(m.START_DATE AS DATE)) * 86400)
    END AS DURATION_SECONDS,
    -- work time: how long the steps themselves ran, summed from the attempt history
    (SELECT ROUND(SUM(EXTRACT(DAY    FROM (d.END_DATE - d.START_DATE)) * 86400
                    + EXTRACT(HOUR   FROM (d.END_DATE - d.START_DATE)) * 3600
                    + EXTRACT(MINUTE FROM (d.END_DATE - d.START_DATE)) * 60
                    + EXTRACT(SECOND FROM (d.END_DATE - d.START_DATE))), 2)
       FROM DM_BATCH_DETAILS d
      WHERE d.BATCH_ID = m.BATCH_ID AND d.END_DATE IS NOT NULL) AS PROCESSING_SECONDS,
    -- which buttons the dashboard may show
    (SELECT LISTAGG(t.COLUMN_VALUE, ',') WITHIN GROUP (ORDER BY t.COLUMN_VALUE)
       FROM TABLE(SYS.ODCIVARCHAR2LIST('CREATED','UPLOADED','VALIDATING','READY','PROCESSING',
                                       'COMPLETED','PARTIAL','FAILED','CANCELLED')) t
      WHERE PKG_DM_BATCH.IS_VALID_TRANSITION_FN(m.BATCH_STATUS, t.COLUMN_VALUE) = 'Y'
    ) AS NEXT_ALLOWED_STATUSES,
    m.CORRELATION_ID,
    m.ERROR_MESSAGE
FROM DM_BATCH_MASTER m
LEFT JOIN (
    SELECT BATCH_ID,
           COUNT(*) AS STAGED_ROWS,
           COUNT(CASE WHEN RECORD_STATUS = 'NEW'       THEN 1 END) AS ROWS_NEW,
           COUNT(CASE WHEN RECORD_STATUS = 'VALID'     THEN 1 END) AS ROWS_VALID,
           COUNT(CASE WHEN RECORD_STATUS = 'WARNING'   THEN 1 END) AS ROWS_WARNING,
           COUNT(CASE WHEN RECORD_STATUS = 'INVALID'   THEN 1 END) AS ROWS_INVALID,
           COUNT(CASE WHEN RECORD_STATUS = 'DUPLICATE' THEN 1 END) AS ROWS_DUPLICATE,
           COUNT(CASE WHEN RECORD_STATUS = 'PROCESSED' THEN 1 END) AS ROWS_PROCESSED,
           COUNT(CASE WHEN RECORD_STATUS = 'FAILED'    THEN 1 END) AS ROWS_FAILED
      FROM DM_STAGING_CUSTOMER
     GROUP BY BATCH_ID
) s ON s.BATCH_ID = m.BATCH_ID
LEFT JOIN (
    SELECT BATCH_ID,
           COUNT(CASE WHEN SEVERITY = 'ERROR'   THEN 1 END) AS VALIDATION_ERRORS,
           COUNT(CASE WHEN SEVERITY = 'WARNING' THEN 1 END) AS VALIDATION_WARNINGS
      FROM DM_VALIDATION_RESULT
     WHERE VALIDATION_STATUS = 'FAIL'
     GROUP BY BATCH_ID
) v ON v.BATCH_ID = m.BATCH_ID;

COMMENT ON TABLE DM_BATCH_SUMMARY_V IS 'One row per batch: header, live staging counts, findings, attempts, incidents, duration, allowed next statuses.';
