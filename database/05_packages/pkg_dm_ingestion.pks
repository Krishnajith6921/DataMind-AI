-- =====================================================================
-- DataMind AI | PKG_DM_INGESTION (specification)
-- Loads incoming customer data into DM_STAGING_CUSTOMER.
-- =====================================================================
CREATE OR REPLACE PACKAGE PKG_DM_INGESTION AS

  -- Loads customer records from a JSON document into DM_STAGING_CUSTOMER.
  -- Expected format:
  --   {"customers": [ {"customer_code": "...", "customer_name": "...",
  --                    "email": "...", "phone": "...", "customer_type": "...",
  --                    "date_of_birth": "YYYY-MM-DD"}, ... ]}
  -- Rules:
  --   * the batch must be CREATED; on success it becomes UPLOADED and
  --     TOTAL_RECORDS is set (so the same batch cannot be loaded twice)
  --   * all-or-nothing: either every record is staged or none is
  --   * values are stored as received (no cleaning - that is validation's job);
  --     the full original record is kept in SOURCE_PAYLOAD
  --   * a date_of_birth that is not a real YYYY-MM-DD date is stored as NULL
  --     (the original text stays in SOURCE_PAYLOAD and is counted in the audit)
  -- P_ERR_STATUS: 0 = success, 1 = error (see P_ERR_MSG)
  PROCEDURE IMPORT_CUSTOMER_DATA_PRC (
    P_BATCH_ID      IN  NUMBER,
    P_CUSTOMER_DATA IN  CLOB,
    P_ERR_STATUS    OUT NUMBER,
    P_ERR_MSG       OUT VARCHAR2);

  -- Loads the checked rows of a READY batch into DM_CUSTOMER_MASTER.
  --   * loads VALID and WARNING rows; INVALID and DUPLICATE rows stay behind
  --   * values are cleaned on the way in: name spaces collapsed, email
  --     lower-case, phone as +91 + 10 digits
  --   * fast bulk load: BULK COLLECT in chunks + FORALL ... SAVE EXCEPTIONS,
  --     so one bad row does not stop the others
  --   * rows that fail to load become FAILED; the batch ends PARTIAL
  --     (retry with PKG_DM_BATCH.RETRY_FAILED_BATCH_PRC), otherwise COMPLETED
  --   * a row already in the master (SOURCE_STAGING_ID) is never loaded twice
  -- P_ERR_STATUS: 0 = success (also when PARTIAL), 1 = error (see P_ERR_MSG)
  PROCEDURE PROCESS_CUSTOMER_BATCH_PRC (
    P_BATCH_ID   IN  NUMBER,
    P_ERR_STATUS OUT NUMBER,
    P_ERR_MSG    OUT VARCHAR2);

END PKG_DM_INGESTION;
/
