-- =====================================================================
-- DataMind AI | Upgrade 001: DM_DUPLICATE_GROUP.REVIEW_NOTE
-- For databases created before the column was added to
-- 01_schema/09_dm_duplicate_group.sql. Safe to run any number of times.
-- =====================================================================
DECLARE
  l_count NUMBER;
BEGIN
  SELECT COUNT(*) INTO l_count
    FROM USER_TAB_COLUMNS
   WHERE TABLE_NAME = 'DM_DUPLICATE_GROUP' AND COLUMN_NAME = 'REVIEW_NOTE';
  IF l_count = 0 THEN
    EXECUTE IMMEDIATE 'ALTER TABLE DM_DUPLICATE_GROUP ADD (REVIEW_NOTE VARCHAR2(500))';
  END IF;
END;
/
