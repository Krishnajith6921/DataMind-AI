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

END PKG_DM_INGESTION;
/
