-- =====================================================================
-- DataMind AI | PKG_DM_VALIDATION (specification)
-- Runs the configured rules (DM_VALIDATION_RULE) against staged rows.
-- =====================================================================
CREATE OR REPLACE PACKAGE PKG_DM_VALIDATION AS

  -- Validates every staged row of a batch that is not yet PROCESSED.
  --   * batch must be UPLOADED; on success it becomes READY
  --   * each active rule runs as ONE set-based statement over the batch
  --   * every failed check is stored in DM_VALIDATION_RESULT (passes are not
  --     stored - with 100k rows x 10 rules that would be 1M useless rows)
  --   * row status: any ERROR finding -> INVALID, only WARNINGs -> WARNING,
  --     none -> VALID; batch FAILED_RECORDS / WARNING_RECORDS are updated
  --   * re-validation (after a retry) first clears the rows' old findings
  -- P_ERR_STATUS: 0 = success, 1 = error (see P_ERR_MSG)
  PROCEDURE VALIDATE_BATCH_PRC (
    P_BATCH_ID   IN  NUMBER,
    P_ERR_STATUS OUT NUMBER,
    P_ERR_MSG    OUT VARCHAR2);

  -- 'Y' valid, 'N' invalid, NULL when the input is NULL.
  -- name@domain.tld; letters may be accented (josé@mail.in is valid).
  FUNCTION VALIDATE_EMAIL_FN (P_EMAIL IN VARCHAR2) RETURN VARCHAR2 DETERMINISTIC;

  -- 'Y' valid, 'N' invalid, NULL when the input is NULL.
  -- Indian mobile: 10 digits starting 6-9, optional +91; spaces, dashes,
  -- brackets and dots are allowed as separators, letters are not.
  FUNCTION VALIDATE_PHONE_FN (P_PHONE IN VARCHAR2) RETURN VARCHAR2 DETERMINISTIC;

END PKG_DM_VALIDATION;
/
