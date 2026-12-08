-- =====================================================================
-- DataMind AI | Phase 2 indexes (validation / duplicates)
-- =====================================================================

-- UNIQUE rule: "is this customer code used by an earlier row in the batch?"
CREATE INDEX DM_STAGING_CODE_IX ON DM_STAGING_CUSTOMER (BATCH_ID, CUSTOMER_CODE);

-- Duplicate groups: FKs and "groups of batch X"
CREATE INDEX DM_DUPLICATE_BATCH_IX    ON DM_DUPLICATE_GROUP  (BATCH_ID, GROUP_STATUS);
CREATE INDEX DM_DUP_MEMBER_GROUP_IX   ON DM_DUPLICATE_MEMBER (GROUP_ID);
CREATE INDEX DM_DUP_MEMBER_STAGING_IX ON DM_DUPLICATE_MEMBER (STAGING_ID);
CREATE INDEX DM_DUP_MEMBER_CUST_IX    ON DM_DUPLICATE_MEMBER (CUSTOMER_ID);
