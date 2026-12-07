CREATE OR REPLACE PACKAGE PKG_DM_BATCH
as
-- Creates a new batch in DM_BATCH_MASTER (status CREATED) and returns its id.
-- P_ERR_STATUS: 0 = success, 1 = error (see P_ERR_MSG)
PROCEDURE CREATE_BATCH_PRC(
    P_BATCH_NAME IN VARCHAR2,
    P_SOURCE_NAME IN VARCHAR2,
    P_SOURCE_FILE_NAME IN VARCHAR2 DEFAULT NULL,
    P_BATCH_ID OUT NUMBER,
    P_ERR_STATUS OUT NUMBER,
    P_ERR_MSG OUT VARCHAR2

);

-- 'Y' if a batch may move from status P_FROM to status P_TO, else 'N'.
-- Allowed moves:
--   CREATED    -> UPLOADED, CANCELLED, FAILED
--   UPLOADED   -> VALIDATING, CANCELLED, FAILED
--   VALIDATING -> READY, FAILED, CANCELLED
--   READY      -> PROCESSING, CANCELLED
--   PROCESSING -> COMPLETED, PARTIAL, FAILED
--   PARTIAL    -> READY                (retry the failed rows)
--   FAILED     -> UPLOADED, READY      (retry)
--   COMPLETED, CANCELLED -> nothing   (final states)
FUNCTION IS_VALID_TRANSITION_FN(
    P_FROM IN VARCHAR2,
    P_TO   IN VARCHAR2
) RETURN VARCHAR2;

-- Moves a batch to a new status if the move is allowed (see above).
-- Sets START_DATE on first VALIDATING/PROCESSING and END_DATE on
-- COMPLETED/PARTIAL/FAILED/CANCELLED. Writes an audit row.
-- P_ERR_STATUS: 0 = success, 1 = error (see P_ERR_MSG)
PROCEDURE UPDATE_BATCH_STATUS_PRC(
    P_BATCH_ID IN NUMBER,
    P_STATUS IN VARCHAR2,
    P_ERR_STATUS OUT NUMBER,
    P_ERR_MSG OUT VARCHAR2
);

-- Opens P_RESULT with one row from DM_BATCH_SUMMARY_V for the batch
-- (no rows if the batch does not exist). The caller fetches and closes it.
PROCEDURE GET_BATCH_SUMMARY_PRC(
    P_BATCH_ID IN NUMBER,
    P_RESULT OUT SYS_REFCURSOR
);

-- Gives a FAILED or PARTIAL batch another try:
--   PARTIAL -> READY    : only the FAILED rows are reset to VALID
--   FAILED  -> UPLOADED : all rows not yet PROCESSED are reset to NEW
-- PROCESSED rows are never touched, so a retry cannot load them twice.
-- P_ERR_STATUS: 0 = success, 1 = error (see P_ERR_MSG)
PROCEDURE RETRY_FAILED_BATCH_PRC(
    P_BATCH_ID IN NUMBER,
    P_ERR_STATUS OUT NUMBER,
    P_ERR_MSG OUT VARCHAR2
);

END PKG_DM_BATCH;
/
