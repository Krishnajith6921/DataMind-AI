-- =====================================================================
-- DataMind AI | Seed: validation rules for DM_STAGING_CUSTOMER
-- Safe to re-run: a rule is only inserted if its RULE_CODE is new.
-- (Changing an existing rule = new RULE_VERSION, done by an admin later.)
-- RULE_NAME is also the message shown to users when the rule fails.
-- =====================================================================
DECLARE
  PROCEDURE add_rule (p_code VARCHAR2, p_name VARCHAR2, p_column VARCHAR2, p_type VARCHAR2,
                      p_config VARCHAR2, p_severity VARCHAR2, p_priority NUMBER) IS
  BEGIN
    INSERT INTO DM_VALIDATION_RULE
      (RULE_CODE, RULE_NAME, TABLE_NAME, COLUMN_NAME, RULE_TYPE, RULE_CONFIG, SEVERITY, RULE_PRIORITY)
    SELECT p_code, p_name, 'DM_STAGING_CUSTOMER', p_column, p_type, p_config, p_severity, p_priority
      FROM DUAL
     WHERE NOT EXISTS (SELECT 1 FROM DM_VALIDATION_RULE WHERE RULE_CODE = p_code);
  END;
BEGIN
  add_rule('CUST_CODE_REQUIRED', 'Customer code is required',
           'CUSTOMER_CODE', 'REQUIRED', NULL, 'ERROR', 10);
  add_rule('CUST_NAME_REQUIRED', 'Customer name is required',
           'CUSTOMER_NAME', 'REQUIRED', NULL, 'ERROR', 20);
  add_rule('CUST_TYPE_REQUIRED', 'Customer type is required',
           'CUSTOMER_TYPE', 'REQUIRED', NULL, 'ERROR', 30);
  add_rule('CUST_DOB_REQUIRED',  'Date of birth is missing or not a valid YYYY-MM-DD date',
           'DATE_OF_BIRTH', 'REQUIRED', NULL, 'ERROR', 40);
  add_rule('CUST_NAME_LENGTH',   'Customer name must be 2 to 250 characters',
           'CUSTOMER_NAME', 'LENGTH', '{"min": 2, "max": 250}', 'ERROR', 50);
  add_rule('CUST_EMAIL_FORMAT',  'Email address is not valid',
           'EMAIL', 'EMAIL', NULL, 'ERROR', 60);
  add_rule('CUST_PHONE_FORMAT',  'Phone is not a valid Indian mobile number',
           'PHONE', 'PHONE', NULL, 'WARNING', 70);
  add_rule('CUST_TYPE_LOOKUP',   'Customer type must be RETAIL, CORPORATE, SME or GOVERNMENT',
           'CUSTOMER_TYPE', 'LOOKUP', '{"values": ["RETAIL", "CORPORATE", "SME", "GOVERNMENT"]}', 'ERROR', 80);
  add_rule('CUST_DOB_RANGE',     'Date of birth must be between 1900-01-01 and today',
           'DATE_OF_BIRTH', 'RANGE', '{"min": "1900-01-01", "max": "TODAY"}', 'ERROR', 90);
  add_rule('CUST_CODE_UNIQUE',   'Customer code already used (earlier row in this batch or an existing customer)',
           'CUSTOMER_CODE', 'UNIQUE', NULL, 'ERROR', 100);
  COMMIT;
END;
/
