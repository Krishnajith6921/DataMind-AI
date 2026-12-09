-- =====================================================================
-- DataMind AI | PKG_DM_DUPLICATE (specification)
-- Finds records that look like the same customer.
--
-- MVP matching (exact + normalised; fuzzy name matching comes later):
--   * two records are compared only if they share a normalised email or
--     the same last 10 phone digits ("blocking" - avoids comparing all pairs)
--   * score = name 40 + email 30 + phone 20 + date of birth 10   (max 100)
--     values are normalised first: 'ASHA  nair ' = 'Asha Nair',
--     '+91 98765 43210' = '9876543210', ' A@Mail.com' = 'a@mail.com'
--   * score >= 60 -> same group
--   * only VALID emails and phones take part (PKG_DM_VALIDATION functions):
--     shared placeholders such as 'x@y', 'N/A' or '999999999999999' would
--     otherwise make unrelated people with a common name look identical
--     (found by the 100k benchmark)
-- =====================================================================
CREATE OR REPLACE PACKAGE PKG_DM_DUPLICATE AS

  C_WEIGHT_NAME  CONSTANT NUMBER := 40;
  C_WEIGHT_EMAIL CONSTANT NUMBER := 30;
  C_WEIGHT_PHONE CONSTANT NUMBER := 20;
  C_WEIGHT_DOB   CONSTANT NUMBER := 10;
  C_THRESHOLD    CONSTANT NUMBER := 60;

  -- Finds duplicate groups for a READY batch (after validation):
  --   * inside the batch (later rows vs earlier rows)
  --   * against existing customers in DM_CUSTOMER_MASTER
  -- Rows that may be duplicates are HELD: status VALID/WARNING -> DUPLICATE,
  -- so processing will not load them until a person reviews the group.
  -- Safe to run again: previous groups of the batch are replaced
  -- (refused once any group of the batch has been reviewed).
  -- The batch stays READY.
  -- P_ERR_STATUS: 0 = success, 1 = error (see P_ERR_MSG)
  PROCEDURE DETECT_BATCH_DUPLICATES_PRC (
    P_BATCH_ID   IN  NUMBER,
    P_ERR_STATUS OUT NUMBER,
    P_ERR_MSG    OUT VARCHAR2);

  -- A person decides about one PENDING group:
  --   CONFIRMED = same customer: held rows stay DUPLICATE (never loaded)
  --   REJECTED  = different customers: held rows are released (status from
  --               their validation findings). If the batch is still READY,
  --               PROCESS_CUSTOMER_BATCH_PRC loads them later; if it is already
  --               COMPLETED or PARTIAL they are loaded here and now. A released
  --               row whose customer code is meanwhile taken becomes FAILED.
  -- Each group is decided once. Counts come back in the P_ROWS_ parameters.
  -- P_ERR_STATUS: 0 = success, 1 = error (see P_ERR_MSG)
  PROCEDURE REVIEW_GROUP_PRC (
    P_GROUP_ID      IN  NUMBER,
    P_DECISION      IN  VARCHAR2,
    P_REVIEWED_BY   IN  VARCHAR2 DEFAULT NULL,
    P_NOTE          IN  VARCHAR2 DEFAULT NULL,
    P_ROWS_RELEASED OUT NUMBER,
    P_ROWS_LOADED   OUT NUMBER,
    P_ROWS_FAILED   OUT NUMBER,
    P_ERR_STATUS    OUT NUMBER,
    P_ERR_MSG       OUT VARCHAR2);

  -- One row per group member: group info + the member's data + evidence.
  PROCEDURE GET_DUPLICATE_GROUPS_PRC (
    P_BATCH_ID IN  NUMBER,
    P_RESULT   OUT SYS_REFCURSOR);

END PKG_DM_DUPLICATE;
/
