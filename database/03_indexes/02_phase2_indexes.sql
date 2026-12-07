-- =====================================================================
-- DataMind AI | Phase 2 indexes (validation / duplicates)
-- =====================================================================

-- UNIQUE rule: "is this customer code used by an earlier row in the batch?"
CREATE INDEX DM_STAGING_CODE_IX ON DM_STAGING_CUSTOMER (BATCH_ID, CUSTOMER_CODE);
