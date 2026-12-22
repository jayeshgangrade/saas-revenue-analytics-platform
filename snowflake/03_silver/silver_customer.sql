-- =============================================================================
-- PROJECT     : SaaS Revenue & Customer Intelligence Platform
-- MODULE      : 03 - Silver Layer
-- FILE        : silver_customer.sql
--
-- PURPOSE     :
--   1. Create the typed customer table.
--   2. Standardize and validate raw customer attributes.
--   3. Deduplicate valid customer records.
--   4. Load historical customers into Silver.
--   5. Capture rejected records for auditing.
--   6. Reconcile historical source and target counts.
--
-- PREREQUISITES:
--   - Complete environment setup.
--   - Complete historical Bronze ingestion.
--
-- DESIGN PRINCIPLES:
--   - Preserve raw attributes for rejected-record investigation.
--   - Use safe conversions to avoid transformation failures.
--   - Apply deterministic ordering during deduplication.
--   - Retain source-file and ingestion metadata.
--   - Evaluate business-date validation using UTC.
--
-- EXECUTION NOTES:
--   - This script initializes the historical customer dataset.
--   - Execute historical INSERT statements only once against
--     empty Silver and corresponding audit tables.
--   - Do not rerun this initialization script after switching
--     to incremental processing.
--   - Incremental setup redirects the validation view to
--     UTILS.STG_CUSTOMERS.
--   - Subsequent customer processing uses transactional MERGE.
--   - Primary key uniqueness is not enforced on standard
--     Snowflake tables.
-- =============================================================================


-- =============================================================================
-- SECTION 1: SESSION CONFIGURATION
-- =============================================================================

USE ROLE ACCOUNTADMIN;
USE WAREHOUSE TRANSFORM_WH;
USE DATABASE SAAS_ANALYTICS_DB;
USE SCHEMA SILVER;


-- =============================================================================
-- SECTION 2: SILVER CUSTOMER TABLE
-- =============================================================================

-- Store validated customer attributes using appropriate data types.
-- Retain ingestion metadata for traceability.

CREATE TABLE IF NOT EXISTS SILVER.CUSTOMERS
(
    CUSTOMER_ID NUMBER(38,0) NOT NULL,
    CUSTOMER_NAME VARCHAR NOT NULL,
    COUNTRY VARCHAR NOT NULL,
    SIGNUP_DATE DATE NOT NULL,

    SOURCE_FILE VARCHAR,
    SCAN_TIME TIMESTAMP_LTZ,
    PROCESSED_AT TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP(),

    PRIMARY KEY (CUSTOMER_ID)
);


-- =============================================================================
-- SECTION 3: REJECTED CUSTOMER TABLE
-- =============================================================================

-- Preserve original source attributes instead of converted values.
-- Retain rejection reasons and source-record metadata for
-- investigation and controlled reprocessing.

CREATE TABLE IF NOT EXISTS AUDIT.REJECTED_CUSTOMERS
(
    CUSTOMER_ID VARCHAR,
    CUSTOMER_NAME VARCHAR,
    COUNTRY VARCHAR,
    SIGNUP_DATE VARCHAR,

    SOURCE_FILE VARCHAR,
    FILE_ROW_NUMBER NUMBER,
    SCAN_TIME TIMESTAMP_LTZ,

    REJECTION_REASON VARCHAR,
    REJECTED_AT TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP()
);


-- =============================================================================
-- SECTION 4: CUSTOMER VALIDATION VIEW
-- =============================================================================

-- Validation rules:
--
--   1. Customer ID must be present.
--   2. Customer ID must contain digits and be greater than zero.
--   3. Customer name must not be null or blank.
--   4. Country must not be null or blank.
--   5. Signup date must be a valid date.
--   6. Signup date must not be in the future relative to UTC.
--
-- The CASE expression records the first failed validation rule.
-- A record is marked VALID only when all rules pass.
--
-- Historical processing reads directly from Bronze.
-- Incremental setup later redirects this view to STG_CUSTOMERS.


CREATE OR REPLACE VIEW UTILS.VW_CUSTOMERS_VALIDATED AS

SELECT
    -- Original source attributes.
    CUSTOMER_ID AS RAW_CUSTOMER_ID,
    CUSTOMER_NAME AS RAW_CUSTOMER_NAME,
    COUNTRY AS RAW_COUNTRY,
    SIGNUP_DATE AS RAW_SIGNUP_DATE,

    -- Standardized and converted attributes.
    TRY_TO_NUMBER(CUSTOMER_ID) AS CUSTOMER_ID,
    TRIM(CUSTOMER_NAME) AS CUSTOMER_NAME,
    UPPER(TRIM(COUNTRY)) AS COUNTRY,
    TRY_TO_DATE(SIGNUP_DATE, 'YYYY-MM-DD') AS SIGNUP_DATE,

    -- Source metadata.
    SOURCE_FILE,
    FILE_ROW_NUMBER,
    SCAN_TIME,

    -- Business validation.
    CASE
        WHEN RAW_CUSTOMER_ID IS NULL
            THEN 'Missing customer ID'

        WHEN NOT REGEXP_LIKE(TRIM(RAW_CUSTOMER_ID), '[0-9]+')
            OR TRY_TO_NUMBER(RAW_CUSTOMER_ID) IS NULL
            OR TRY_TO_NUMBER(RAW_CUSTOMER_ID) <= 0
            THEN 'Invalid customer ID'

        WHEN NULLIF(TRIM(RAW_CUSTOMER_NAME), '') IS NULL
            THEN 'Missing customer name'

        WHEN NULLIF(TRIM(RAW_COUNTRY), '') IS NULL
            THEN 'Missing country'

        WHEN TRY_TO_DATE(RAW_SIGNUP_DATE, 'YYYY-MM-DD') IS NULL
            THEN 'Invalid or missing signup date'

        WHEN TRY_TO_DATE(RAW_SIGNUP_DATE, 'YYYY-MM-DD')
            > TO_DATE(CONVERT_TIMEZONE('UTC', CURRENT_TIMESTAMP()))
            THEN 'Future signup date'

        ELSE 'VALID'
    END AS VALIDATION_STATUS

FROM BRONZE.RAW_CUSTOMERS;


-- =============================================================================
-- SECTION 5: PRE-LOAD DATA QUALITY PROFILING
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 5.1 VALIDATION STATUS DISTRIBUTION
-- -----------------------------------------------------------------------------

SELECT
    VALIDATION_STATUS,
    COUNT(*) AS RECORD_COUNT
FROM UTILS.VW_CUSTOMERS_VALIDATED
GROUP BY VALIDATION_STATUS
ORDER BY RECORD_COUNT DESC;


-- -----------------------------------------------------------------------------
-- 5.2 VALID RECORDS AND DUPLICATE PROFILING
-- -----------------------------------------------------------------------------

SELECT
    COUNT(*) AS TOTAL_VALID_RECORDS,
    COUNT(DISTINCT CUSTOMER_ID) AS UNIQUE_VALID_CUSTOMERS,
    COUNT(*) - COUNT(DISTINCT CUSTOMER_ID) AS DUPLICATE_RECORDS
FROM UTILS.VW_CUSTOMERS_VALIDATED
WHERE VALIDATION_STATUS = 'VALID';


-- -----------------------------------------------------------------------------
-- 5.3 INITIALIZATION SAFETY CHECK
-- -----------------------------------------------------------------------------
--
-- Both tables should be empty before the historical INSERT operations.
-- If either count is nonzero, investigate before continuing.
-- This diagnostic query does not automatically block execution.

SELECT
    'SILVER_CUSTOMERS' AS TARGET_TABLE,
    COUNT(*) AS EXISTING_RECORDS
FROM SILVER.CUSTOMERS

UNION ALL

SELECT
    'REJECTED_CUSTOMERS',
    COUNT(*)
FROM AUDIT.REJECTED_CUSTOMERS;


-- =============================================================================
-- SECTION 6: HISTORICAL SILVER LOAD
-- =============================================================================

-- Retain one valid record per CUSTOMER_ID.
--
-- Deduplication priority:
--   1. Most recent ingestion scan timestamp.
--   2. Source filename as a secondary ordering attribute.
--   3. File row number as the final ordering attribute.
--
-- This selects the latest ingested valid customer record.
-- SCAN_TIME is not a source business-event timestamp.
--
-- WARNING:
-- Execute only during historical initialization against
-- an empty Silver customer table.


INSERT INTO SILVER.CUSTOMERS
(
    CUSTOMER_ID,
    CUSTOMER_NAME,
    COUNTRY,
    SIGNUP_DATE,
    SOURCE_FILE,
    SCAN_TIME
)
SELECT
    CUSTOMER_ID,
    CUSTOMER_NAME,
    COUNTRY,
    SIGNUP_DATE,
    SOURCE_FILE,
    SCAN_TIME
FROM UTILS.VW_CUSTOMERS_VALIDATED
WHERE VALIDATION_STATUS = 'VALID'

QUALIFY ROW_NUMBER() OVER (
    PARTITION BY CUSTOMER_ID
    ORDER BY SCAN_TIME DESC,
             SOURCE_FILE DESC,
             FILE_ROW_NUMBER DESC
) = 1;


-- =============================================================================
-- SECTION 7: REJECTED-RECORD HANDLING
-- =============================================================================

-- Preserve invalid records and their original source values.
-- These records remain available for investigation and recovery.
--
-- WARNING:
-- Execute only once during historical initialization.


INSERT INTO AUDIT.REJECTED_CUSTOMERS
(
    CUSTOMER_ID,
    CUSTOMER_NAME,
    COUNTRY,
    SIGNUP_DATE,
    SOURCE_FILE,
    FILE_ROW_NUMBER,
    SCAN_TIME,
    REJECTION_REASON
)
SELECT
    RAW_CUSTOMER_ID,
    RAW_CUSTOMER_NAME,
    RAW_COUNTRY,
    RAW_SIGNUP_DATE,
    SOURCE_FILE,
    FILE_ROW_NUMBER,
    SCAN_TIME,
    VALIDATION_STATUS
FROM UTILS.VW_CUSTOMERS_VALIDATED
WHERE VALIDATION_STATUS <> 'VALID';


-- =============================================================================
-- SECTION 8: POST-LOAD DATA QUALITY VALIDATION
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 8.1 CUSTOMER BUSINESS-KEY UNIQUENESS
-- -----------------------------------------------------------------------------
--
-- Expected result: zero rows.

SELECT
    CUSTOMER_ID,
    COUNT(*) AS RECORD_COUNT
FROM SILVER.CUSTOMERS
GROUP BY CUSTOMER_ID
HAVING COUNT(*) > 1;


-- -----------------------------------------------------------------------------
-- 8.2 REQUIRED ATTRIBUTE COMPLETENESS
-- -----------------------------------------------------------------------------
--
-- Expected result: zero invalid records.

SELECT
    COUNT(*) AS INVALID_RECORD_COUNT
FROM SILVER.CUSTOMERS
WHERE CUSTOMER_ID IS NULL
   OR CUSTOMER_ID <= 0
   OR NULLIF(TRIM(CUSTOMER_NAME), '') IS NULL
   OR NULLIF(TRIM(COUNTRY), '') IS NULL
   OR SIGNUP_DATE IS NULL
   OR SIGNUP_DATE >
      TO_DATE(CONVERT_TIMEZONE('UTC', CURRENT_TIMESTAMP()));


-- -----------------------------------------------------------------------------
-- 8.3 REJECTED-RECORD DISTRIBUTION
-- -----------------------------------------------------------------------------

SELECT
    REJECTION_REASON,
    COUNT(*) AS REJECTED_RECORD_COUNT
FROM AUDIT.REJECTED_CUSTOMERS
GROUP BY REJECTION_REASON
ORDER BY REJECTED_RECORD_COUNT DESC;


-- =============================================================================
-- SECTION 9: HISTORICAL SOURCE-TO-TARGET RECONCILIATION
-- =============================================================================

-- Reconciliation formula:
--
-- Bronze records =
--     Silver records
--   + Rejected records
--   + Duplicate valid records
--
-- Expected difference: 0.
--
-- This formula applies to the initial historical load when:
--   - Silver and audit tables were initially empty.
--   - The validation view reads from Bronze.
--   - No additional incremental files have been loaded.
--   - No rejected records have subsequently been reprocessed.
--
-- It is not a general-purpose reconciliation formula for
-- cumulative incremental processing.


WITH BRONZE_COUNTS AS
(
    SELECT COUNT(*) AS BRONZE_COUNT
    FROM BRONZE.RAW_CUSTOMERS
),

SILVER_COUNTS AS
(
    SELECT COUNT(*) AS SILVER_COUNT
    FROM SILVER.CUSTOMERS
),

REJECTED_COUNTS AS
(
    SELECT COUNT(*) AS REJECTED_COUNT
    FROM AUDIT.REJECTED_CUSTOMERS
),

DUPLICATE_COUNTS AS
(
    SELECT
        COUNT(*) - COUNT(DISTINCT CUSTOMER_ID)
            AS DUPLICATE_COUNT
    FROM UTILS.VW_CUSTOMERS_VALIDATED
    WHERE VALIDATION_STATUS = 'VALID'
)

SELECT
    BRONZE_COUNT,
    SILVER_COUNT,
    REJECTED_COUNT,
    DUPLICATE_COUNT,

    BRONZE_COUNT - (
        SILVER_COUNT +
        REJECTED_COUNT +
        DUPLICATE_COUNT
    ) AS DIFFERENCE,

    CASE
        WHEN DIFFERENCE = 0 THEN 'PASS'
        ELSE 'FAIL'
    END AS RECONCILIATION_STATUS

FROM BRONZE_COUNTS
CROSS JOIN SILVER_COUNTS
CROSS JOIN REJECTED_COUNTS
CROSS JOIN DUPLICATE_COUNTS;


-- =============================================================================
-- SECTION 10: OPTIONAL REUSABLE RECONCILIATION PROCEDURE
-- =============================================================================

-- Execute only after UTILS.SP_RECONCILE_TABLE has been created
-- using the data reconciliation module.
--
-- The historical reconciliation conditions described above
-- must still be satisfied.

-- CALL UTILS.SP_RECONCILE_TABLE(
--     'BRONZE.RAW_CUSTOMERS',
--     'SILVER.CUSTOMERS',
--     'AUDIT.REJECTED_CUSTOMERS',
--     'UTILS.VW_CUSTOMERS_VALIDATED',
--     'CUSTOMER_ID'
-- );


-- =============================================================================
-- SECTION 11: OPTIONAL DATA INSPECTION
-- =============================================================================

SELECT
    CUSTOMER_ID,
    CUSTOMER_NAME,
    COUNTRY,
    SIGNUP_DATE,
    SOURCE_FILE,
    SCAN_TIME,
    PROCESSED_AT
FROM SILVER.CUSTOMERS
LIMIT 10;


-- =============================================================================
-- END OF SCRIPT
-- =============================================================================