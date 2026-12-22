-- =============================================================================
-- PROJECT     : SaaS Revenue & Customer Intelligence Platform
-- MODULE      : 03 - Silver Layer
-- FILE        : silver_plan.sql
--
-- PURPOSE     :
--   1. Create the typed subscription plan table.
--   2. Standardize and validate raw plan attributes.
--   3. Deduplicate valid plan records.
--   4. Load historical plans into Silver.
--   5. Capture rejected records for auditing.
--   6. Reconcile historical source and target counts.
--
-- PREREQUISITES:
--   - Complete environment setup.
--   - Complete historical Bronze ingestion.
--
-- DESIGN PRINCIPLES:
--   - Use safe conversions for numeric attributes.
--   - Preserve original values for rejected records.
--   - Standardize currency codes.
--   - Retain one valid record per plan ID.
--   - Preserve ingestion metadata for traceability.
--
-- EXECUTION NOTES:
--   - This script initializes the historical plan dataset.
--   - Execute historical INSERT statements only once against
--     empty Silver and corresponding audit tables.
--   - Complete plan initialization before loading dependent
--     subscription and invoice records.
--   - Do not rerun this initialization script after switching
--     to incremental processing.
--   - Incremental setup redirects the validation view to
--     UTILS.STG_PLANS.
--   - Subsequent plan processing uses transactional MERGE.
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
-- SECTION 2: SILVER PLAN TABLE
-- =============================================================================

-- Store validated subscription plan attributes.
-- Monthly prices use fixed-point numeric precision.

CREATE TABLE IF NOT EXISTS SILVER.PLANS
(
    PLAN_ID NUMBER(38,0) NOT NULL,
    PLAN_NAME VARCHAR NOT NULL,
    MONTHLY_PRICE NUMBER(10,2) NOT NULL,
    CURRENCY VARCHAR(3) NOT NULL,
    MAX_USERS NUMBER(38,0) NOT NULL,

    SOURCE_FILE VARCHAR,
    SCAN_TIME TIMESTAMP_LTZ,
    PROCESSED_AT TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP(),

    PRIMARY KEY (PLAN_ID)
);


-- =============================================================================
-- SECTION 3: REJECTED PLAN TABLE
-- =============================================================================

-- Preserve original source attributes, ingestion metadata
-- and rejection reasons for investigation and recovery.

CREATE TABLE IF NOT EXISTS AUDIT.REJECTED_PLANS
(
    PLAN_ID VARCHAR,
    PLAN_NAME VARCHAR,
    MONTHLY_PRICE VARCHAR,
    CURRENCY VARCHAR,
    MAX_USERS VARCHAR,

    SOURCE_FILE VARCHAR,
    FILE_ROW_NUMBER NUMBER,
    SCAN_TIME TIMESTAMP_LTZ,

    REJECTION_REASON VARCHAR,
    REJECTED_AT TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP()
);


-- =============================================================================
-- SECTION 4: PLAN VALIDATION VIEW
-- =============================================================================

-- Validation rules:
--
--   1. Plan ID must be present and a positive integer.
--   2. Plan name must not be null or blank.
--   3. Monthly price must be present and non-negative,
--      with no more than two decimal places.
--   4. Currency must contain exactly three alphabetic characters.
--   5. Maximum users must be a positive integer.
--
-- Zero-priced plans are permitted.
--
-- Currency validation checks the three-letter format only.
-- It does not verify membership in the ISO 4217 currency list.
--
-- The CASE expression captures the first failed validation rule.
--
-- Historical processing reads directly from Bronze.
-- Incremental setup later redirects this view to STG_PLANS.


CREATE OR REPLACE VIEW UTILS.VW_PLANS_VALIDATED AS

SELECT
    -- Original source attributes.
    PLAN_ID AS RAW_PLAN_ID,
    PLAN_NAME AS RAW_PLAN_NAME,
    MONTHLY_PRICE AS RAW_MONTHLY_PRICE,
    CURRENCY AS RAW_CURRENCY,
    MAX_USERS AS RAW_MAX_USERS,

    -- Standardized and converted attributes.
    TRY_TO_NUMBER(TRIM(PLAN_ID)) AS PLAN_ID,
    TRIM(PLAN_NAME) AS PLAN_NAME,
    TRY_TO_NUMBER(TRIM(MONTHLY_PRICE), 10, 2) AS MONTHLY_PRICE,
    UPPER(TRIM(CURRENCY)) AS CURRENCY,
    TRY_TO_NUMBER(TRIM(MAX_USERS)) AS MAX_USERS,

    -- Source metadata.
    SOURCE_FILE,
    FILE_ROW_NUMBER,
    SCAN_TIME,

    -- Business validation.
    CASE
        WHEN NULLIF(TRIM(RAW_PLAN_ID), '') IS NULL
            THEN 'Missing PLAN ID'

        WHEN NOT REGEXP_LIKE(TRIM(RAW_PLAN_ID), '[0-9]+')
            OR TRY_TO_NUMBER(TRIM(RAW_PLAN_ID)) IS NULL
            OR TRY_TO_NUMBER(TRIM(RAW_PLAN_ID)) <= 0
            THEN 'Invalid PLAN ID'

        WHEN NULLIF(TRIM(RAW_PLAN_NAME), '') IS NULL
            THEN 'Missing PLAN name'

        WHEN NULLIF(TRIM(RAW_MONTHLY_PRICE), '') IS NULL
            THEN 'Missing MONTHLY PRICE'

        WHEN NOT REGEXP_LIKE(
                 TRIM(RAW_MONTHLY_PRICE),
                 '[0-9]+([.][0-9]{1,2})?'
             )
            OR TRY_TO_NUMBER(
                TRIM(RAW_MONTHLY_PRICE), 10, 2
            ) IS NULL
            THEN 'Invalid MONTHLY PRICE'

        WHEN NULLIF(TRIM(RAW_CURRENCY), '') IS NULL
            THEN 'Missing CURRENCY'

        WHEN NOT REGEXP_LIKE(
                 UPPER(TRIM(RAW_CURRENCY)),
                 '[A-Z]{3}'
             )
            THEN 'Invalid CURRENCY'

        WHEN NULLIF(TRIM(RAW_MAX_USERS), '') IS NULL
            THEN 'Missing USERS COUNT'

        WHEN NOT REGEXP_LIKE(TRIM(RAW_MAX_USERS), '[0-9]+')
            OR TRY_TO_NUMBER(TRIM(RAW_MAX_USERS)) IS NULL
            OR TRY_TO_NUMBER(TRIM(RAW_MAX_USERS)) <= 0
            THEN 'Invalid USERS COUNT'

        ELSE 'VALID'

    END AS VALIDATION_STATUS

FROM BRONZE.RAW_PLANS;


-- =============================================================================
-- SECTION 5: PRE-LOAD DATA QUALITY PROFILING
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 5.1 VALIDATION STATUS DISTRIBUTION
-- -----------------------------------------------------------------------------

SELECT
    VALIDATION_STATUS,
    COUNT(*) AS RECORD_COUNT
FROM UTILS.VW_PLANS_VALIDATED
GROUP BY VALIDATION_STATUS
ORDER BY RECORD_COUNT DESC;


-- -----------------------------------------------------------------------------
-- 5.2 VALID RECORDS AND DUPLICATE PROFILING
-- -----------------------------------------------------------------------------

SELECT
    COUNT(*) AS TOTAL_VALID_RECORDS,
    COUNT(DISTINCT PLAN_ID) AS UNIQUE_VALID_PLANS,
    COUNT(*) - COUNT(DISTINCT PLAN_ID) AS DUPLICATE_RECORDS
FROM UTILS.VW_PLANS_VALIDATED
WHERE VALIDATION_STATUS = 'VALID';


-- -----------------------------------------------------------------------------
-- 5.3 INITIALIZATION SAFETY CHECK
-- -----------------------------------------------------------------------------
--
-- Both target tables should be empty before historical loading.
-- This diagnostic query does not automatically block execution.

SELECT
    'SILVER_PLANS' AS TARGET_TABLE,
    COUNT(*) AS EXISTING_RECORDS
FROM SILVER.PLANS

UNION ALL

SELECT
    'REJECTED_PLANS',
    COUNT(*)
FROM AUDIT.REJECTED_PLANS;


-- =============================================================================
-- SECTION 6: HISTORICAL SILVER LOAD
-- =============================================================================

-- Retain one valid record per PLAN_ID.
--
-- Deduplication priority:
--   1. Most recent ingestion scan timestamp.
--   2. Source filename.
--   3. File row number.
--
-- WARNING:
-- Execute only during historical initialization against
-- an empty Silver plan table.


INSERT INTO SILVER.PLANS
(
    PLAN_ID,
    PLAN_NAME,
    MONTHLY_PRICE,
    CURRENCY,
    MAX_USERS,
    SOURCE_FILE,
    SCAN_TIME
)
SELECT
    PLAN_ID,
    PLAN_NAME,
    MONTHLY_PRICE,
    CURRENCY,
    MAX_USERS,
    SOURCE_FILE,
    SCAN_TIME
FROM UTILS.VW_PLANS_VALIDATED
WHERE VALIDATION_STATUS = 'VALID'

QUALIFY ROW_NUMBER() OVER (
    PARTITION BY PLAN_ID
    ORDER BY SCAN_TIME DESC,
             SOURCE_FILE DESC,
             FILE_ROW_NUMBER DESC
) = 1;


-- =============================================================================
-- SECTION 7: REJECTED-RECORD HANDLING
-- =============================================================================

-- Preserve invalid records using their original source values.
--
-- WARNING:
-- Execute only once during historical initialization.


INSERT INTO AUDIT.REJECTED_PLANS
(
    PLAN_ID,
    PLAN_NAME,
    MONTHLY_PRICE,
    CURRENCY,
    MAX_USERS,
    SOURCE_FILE,
    FILE_ROW_NUMBER,
    SCAN_TIME,
    REJECTION_REASON
)
SELECT
    RAW_PLAN_ID,
    RAW_PLAN_NAME,
    RAW_MONTHLY_PRICE,
    RAW_CURRENCY,
    RAW_MAX_USERS,
    SOURCE_FILE,
    FILE_ROW_NUMBER,
    SCAN_TIME,
    VALIDATION_STATUS
FROM UTILS.VW_PLANS_VALIDATED
WHERE VALIDATION_STATUS <> 'VALID';


-- =============================================================================
-- SECTION 8: POST-LOAD DATA QUALITY VALIDATION
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 8.1 PLAN BUSINESS-KEY UNIQUENESS
-- -----------------------------------------------------------------------------
--
-- Expected result: zero rows.

SELECT
    PLAN_ID,
    COUNT(*) AS RECORD_COUNT
FROM SILVER.PLANS
GROUP BY PLAN_ID
HAVING COUNT(*) > 1;


-- -----------------------------------------------------------------------------
-- 8.2 REQUIRED ATTRIBUTES AND BUSINESS RULES
-- -----------------------------------------------------------------------------
--
-- Expected result: zero invalid records.

SELECT
    COUNT(*) AS INVALID_RECORD_COUNT
FROM SILVER.PLANS
WHERE PLAN_ID IS NULL
   OR PLAN_ID <= 0
   OR NULLIF(TRIM(PLAN_NAME), '') IS NULL
   OR MONTHLY_PRICE IS NULL
   OR MONTHLY_PRICE < 0
   OR CURRENCY IS NULL
   OR NOT REGEXP_LIKE(CURRENCY, '[A-Z]{3}')
   OR MAX_USERS IS NULL
   OR MAX_USERS <= 0;


-- -----------------------------------------------------------------------------
-- 8.3 REJECTED-RECORD DISTRIBUTION
-- -----------------------------------------------------------------------------

SELECT
    REJECTION_REASON,
    COUNT(*) AS REJECTED_RECORD_COUNT
FROM AUDIT.REJECTED_PLANS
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
-- This formula applies only to initial historical processing
-- when the validation view reads from Bronze, target tables
-- were initially empty, and no incremental ingestion or
-- rejected-record recovery has occurred.


WITH BRONZE_COUNTS AS
(
    SELECT COUNT(*) AS BRONZE_COUNT
    FROM BRONZE.RAW_PLANS
),

SILVER_COUNTS AS
(
    SELECT COUNT(*) AS SILVER_COUNT
    FROM SILVER.PLANS
),

REJECTED_COUNTS AS
(
    SELECT COUNT(*) AS REJECTED_COUNT
    FROM AUDIT.REJECTED_PLANS
),

DUPLICATE_COUNTS AS
(
    SELECT
        COUNT(*) - COUNT(DISTINCT PLAN_ID)
            AS DUPLICATE_COUNT
    FROM UTILS.VW_PLANS_VALIDATED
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

-- Execute only after UTILS.SP_RECONCILE_TABLE has been created.
-- The historical reconciliation conditions must still apply.

-- CALL UTILS.SP_RECONCILE_TABLE(
--     'BRONZE.RAW_PLANS',
--     'SILVER.PLANS',
--     'AUDIT.REJECTED_PLANS',
--     'UTILS.VW_PLANS_VALIDATED',
--     'PLAN_ID'
-- );


-- =============================================================================
-- SECTION 11: PLAN CATALOG INSPECTION
-- =============================================================================

-- Inspect the validated subscription plan catalog.
-- The original synthetic dataset contains three plans:
-- Basic, Professional and Enterprise.
--
-- Actual catalog values depend on the generated source data.

SELECT
    PLAN_ID,
    PLAN_NAME,
    MONTHLY_PRICE,
    CURRENCY,
    MAX_USERS,
    SOURCE_FILE,
    SCAN_TIME,
    PROCESSED_AT
FROM SILVER.PLANS
ORDER BY PLAN_ID;


-- =============================================================================
-- END OF SCRIPT
-- =============================================================================