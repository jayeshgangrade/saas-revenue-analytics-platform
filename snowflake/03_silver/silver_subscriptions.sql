-- =============================================================================
-- PROJECT     : SaaS Revenue & Customer Intelligence Platform
-- MODULE      : 03 - Silver Layer
-- FILE        : silver_subscriptions.sql
--
-- PURPOSE     :
--   1. Create the typed subscription table.
--   2. Standardize and validate subscription attributes.
--   3. Validate customer and plan relationships.
--   4. Validate subscription lifecycle and revenue attributes.
--   5. Retain the latest valid version of each subscription.
--   6. Capture rejected records for auditing.
--   7. Reconcile historical source and target counts.
--
-- PREREQUISITES:
--   - Complete environment setup.
--   - Complete historical Bronze ingestion.
--   - Complete Silver customer initialization.
--   - Complete Silver plan initialization.
--
-- DESIGN PRINCIPLES:
--   - Preserve original values for rejected records.
--   - Use safe data type conversions.
--   - Validate parent-child relationships.
--   - Normalize timestamps to UTC.
--   - Prioritize business update timestamps during deduplication.
--   - Preserve ingestion metadata for traceability.
--
-- EXECUTION NOTES:
--   - This script initializes historical subscriptions.
--   - Execute historical INSERT statements only once against
--     empty Silver and corresponding audit tables.
--   - Do not rerun this script after switching to incremental
--     processing.
--   - Incremental setup redirects the validation view to
--     UTILS.STG_SUBSCRIPTIONS.
--   - Subsequent processing uses transactional MERGE and
--     subscription version tracking.
--   - Primary and foreign key constraints are informational
--     on standard Snowflake tables.
-- =============================================================================


-- =============================================================================
-- SECTION 1: SESSION CONFIGURATION
-- =============================================================================

USE ROLE ACCOUNTADMIN;
USE WAREHOUSE TRANSFORM_WH;
USE DATABASE SAAS_ANALYTICS_DB;
USE SCHEMA SILVER;


-- =============================================================================
-- SECTION 2: SILVER SUBSCRIPTION TABLE
-- =============================================================================

-- Store the latest valid state of each subscription.
--
-- Historical subscription versions are maintained separately
-- during incremental processing.

CREATE TABLE IF NOT EXISTS SILVER.SUBSCRIPTIONS
(
    SUBSCRIPTION_ID NUMBER(38,0) NOT NULL,
    CUSTOMER_ID NUMBER(38,0) NOT NULL,
    PLAN_ID NUMBER(38,0) NOT NULL,

    START_DATE DATE NOT NULL,
    CANCELLATION_DATE DATE,
    SUBSCRIPTION_STATUS VARCHAR NOT NULL,

    MONTHLY_AMOUNT NUMBER(10,2) NOT NULL,
    CURRENCY VARCHAR(3) NOT NULL,
    UPDATED_AT TIMESTAMP_NTZ NOT NULL,

    -- Ingestion and processing metadata.
    SOURCE_FILE VARCHAR,
    SCAN_TIME TIMESTAMP_LTZ,
    PROCESSED_AT TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP(),

    -- Informational business-key constraint.
    PRIMARY KEY (SUBSCRIPTION_ID),

    -- Informational parent-child relationships.
    FOREIGN KEY (CUSTOMER_ID)
        REFERENCES SILVER.CUSTOMERS(CUSTOMER_ID),

    FOREIGN KEY (PLAN_ID)
        REFERENCES SILVER.PLANS(PLAN_ID)
);


-- =============================================================================
-- SECTION 3: REJECTED SUBSCRIPTION TABLE
-- =============================================================================

-- Preserve original source attributes, ingestion metadata
-- and rejection reasons for investigation and recovery.

CREATE TABLE IF NOT EXISTS AUDIT.REJECTED_SUBSCRIPTIONS
(
    SUBSCRIPTION_ID VARCHAR,
    CUSTOMER_ID VARCHAR,
    PLAN_ID VARCHAR,
    START_DATE VARCHAR,
    CANCELLATION_DATE VARCHAR,
    SUBSCRIPTION_STATUS VARCHAR,
    MONTHLY_AMOUNT VARCHAR,
    CURRENCY VARCHAR,
    UPDATED_AT VARCHAR,

    SOURCE_FILE VARCHAR,
    FILE_ROW_NUMBER NUMBER,
    SCAN_TIME TIMESTAMP_LTZ,

    REJECTION_REASON VARCHAR,
    REJECTED_AT TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP()
);


-- =============================================================================
-- SECTION 4: SUBSCRIPTION VALIDATION VIEW
-- =============================================================================

-- Validation is performed in three logical stages:
--
--   CLEANED_DATA:
--       Preserve original attributes, standardize values
--       and perform safe data type conversions.
--
--   ENRICHED_DATA:
--       Retrieve customer and plan attributes required
--       for cross-table validation.
--
--   FINAL SELECT:
--       Apply business validation rules and assign
--       the first applicable rejection reason.
--
-- Historical processing reads directly from Bronze.
-- Incremental setup later redirects the source to
-- UTILS.STG_SUBSCRIPTIONS.


CREATE OR REPLACE VIEW UTILS.VW_SUBSCRIPTIONS_VALIDATED AS

WITH CLEANED_DATA AS
(
    SELECT
        -- Original source attributes.
        SUBSCRIPTION_ID AS RAW_SUBSCRIPTION_ID,
        CUSTOMER_ID AS RAW_CUSTOMER_ID,
        PLAN_ID AS RAW_PLAN_ID,
        START_DATE AS RAW_START_DATE,
        CANCELLATION_DATE AS RAW_CANCELLATION_DATE,
        SUBSCRIPTION_STATUS AS RAW_SUBSCRIPTION_STATUS,
        MONTHLY_AMOUNT AS RAW_MONTHLY_AMOUNT,
        CURRENCY AS RAW_CURRENCY,
        UPDATED_AT AS RAW_UPDATED_AT,

        -- Business-key conversion.
        TRY_TO_NUMBER(TRIM(SUBSCRIPTION_ID))
            AS SUBSCRIPTION_ID,

        TRY_TO_NUMBER(TRIM(CUSTOMER_ID))
            AS CUSTOMER_ID,

        TRY_TO_NUMBER(TRIM(PLAN_ID))
            AS PLAN_ID,

        -- Subscription lifecycle dates.
        TRY_TO_DATE(START_DATE, 'YYYY-MM-DD')
            AS START_DATE,

        TRY_TO_DATE(CANCELLATION_DATE, 'YYYY-MM-DD')
            AS CANCELLATION_DATE,

        -- Standardized subscription status.
        UPPER(TRIM(SUBSCRIPTION_STATUS))
            AS SUBSCRIPTION_STATUS,

        -- Revenue attributes.
        TRY_TO_NUMBER(TRIM(MONTHLY_AMOUNT), 10, 2)
            AS MONTHLY_AMOUNT,

        UPPER(TRIM(CURRENCY))
            AS CURRENCY,

        -- Normalize explicitly offset-bearing timestamps
        -- to UTC before removing time zone information.
        --
        -- Timestamps without an explicit offset are
        -- assumed to already represent UTC.

        CASE
            WHEN REGEXP_LIKE(
                TRIM(UPDATED_AT),
                '.*([Zz]|[+-][0-9]{2}:?[0-9]{2})$'
            )
            THEN CONVERT_TIMEZONE(
                'UTC',
                TRY_TO_TIMESTAMP_TZ(TRIM(UPDATED_AT))
            )::TIMESTAMP_NTZ

            ELSE TRY_TO_TIMESTAMP_NTZ(TRIM(UPDATED_AT))

        END AS UPDATED_AT,

        -- Source metadata.
        SOURCE_FILE,
        FILE_ROW_NUMBER,
        SCAN_TIME

    FROM BRONZE.RAW_SUBSCRIPTIONS
),

ENRICHED_DATA AS
(
    SELECT
        s.*,

        -- Customer relationship and signup date.
        c.CUSTOMER_ID AS MATCHED_CUSTOMER_ID,
        c.SIGNUP_DATE AS CUSTOMER_SIGNUP_DATE,

        -- Plan relationship and currency.
        p.PLAN_ID AS MATCHED_PLAN_ID,
        p.CURRENCY AS PLAN_CURRENCY

    FROM CLEANED_DATA s

    LEFT JOIN SILVER.CUSTOMERS c
        ON s.CUSTOMER_ID = c.CUSTOMER_ID

    LEFT JOIN SILVER.PLANS p
        ON s.PLAN_ID = p.PLAN_ID
)

SELECT
    *,

    CASE

        -- ---------------------------------------------------------------------
        -- 4.1 SUBSCRIPTION ID VALIDATION
        -- ---------------------------------------------------------------------

        WHEN NULLIF(TRIM(RAW_SUBSCRIPTION_ID), '') IS NULL
            THEN 'Missing subscription ID'

        WHEN NOT REGEXP_LIKE(
                 TRIM(RAW_SUBSCRIPTION_ID), '[0-9]+'
             )
            OR SUBSCRIPTION_ID IS NULL
            OR SUBSCRIPTION_ID <= 0
            THEN 'Invalid subscription ID'


        -- ---------------------------------------------------------------------
        -- 4.2 CUSTOMER ID AND RELATIONSHIP VALIDATION
        -- ---------------------------------------------------------------------

        WHEN NULLIF(TRIM(RAW_CUSTOMER_ID), '') IS NULL
            THEN 'Missing customer ID'

        WHEN NOT REGEXP_LIKE(
                 TRIM(RAW_CUSTOMER_ID), '[0-9]+'
             )
            OR CUSTOMER_ID IS NULL
            OR CUSTOMER_ID <= 0
            THEN 'Invalid customer ID'

        WHEN MATCHED_CUSTOMER_ID IS NULL
            THEN 'Customer does not exist'


        -- ---------------------------------------------------------------------
        -- 4.3 PLAN ID AND RELATIONSHIP VALIDATION
        -- ---------------------------------------------------------------------

        WHEN NULLIF(TRIM(RAW_PLAN_ID), '') IS NULL
            THEN 'Missing plan ID'

        WHEN NOT REGEXP_LIKE(
                 TRIM(RAW_PLAN_ID), '[0-9]+'
             )
            OR PLAN_ID IS NULL
            OR PLAN_ID <= 0
            THEN 'Invalid plan ID'

        WHEN MATCHED_PLAN_ID IS NULL
            THEN 'Plan does not exist'


        -- ---------------------------------------------------------------------
        -- 4.4 SUBSCRIPTION START DATE VALIDATION
        -- ---------------------------------------------------------------------

        WHEN START_DATE IS NULL
            THEN 'Invalid or missing start date'

        WHEN START_DATE >
            TO_DATE(CONVERT_TIMEZONE('UTC', CURRENT_TIMESTAMP()))
            THEN 'Future start date'

        WHEN START_DATE < CUSTOMER_SIGNUP_DATE
            THEN 'Subscription started before customer signup'


        -- ---------------------------------------------------------------------
        -- 4.5 CANCELLATION DATE VALIDATION
        -- ---------------------------------------------------------------------

        WHEN NULLIF(TRIM(RAW_CANCELLATION_DATE), '') IS NOT NULL
            AND CANCELLATION_DATE IS NULL
            THEN 'Invalid cancellation date'

        WHEN CANCELLATION_DATE < START_DATE
            THEN 'Cancellation before subscription start'

        WHEN CANCELLATION_DATE >
            TO_DATE(CONVERT_TIMEZONE('UTC', CURRENT_TIMESTAMP()))
            THEN 'Future cancellation date'


        -- ---------------------------------------------------------------------
        -- 4.6 SUBSCRIPTION STATUS VALIDATION
        -- ---------------------------------------------------------------------

        WHEN NULLIF(SUBSCRIPTION_STATUS, '') IS NULL
            THEN 'Missing subscription status'

        WHEN SUBSCRIPTION_STATUS NOT IN ('ACTIVE', 'CANCELLED')
            THEN 'Invalid subscription status'

        WHEN SUBSCRIPTION_STATUS = 'ACTIVE'
            AND CANCELLATION_DATE IS NOT NULL
            THEN 'Active subscription has cancellation date'

        WHEN SUBSCRIPTION_STATUS = 'CANCELLED'
            AND CANCELLATION_DATE IS NULL
            THEN 'Cancelled subscription missing cancellation date'


        -- ---------------------------------------------------------------------
        -- 4.7 MONTHLY AMOUNT VALIDATION
        -- ---------------------------------------------------------------------
        --
        -- Zero-priced subscriptions are permitted.
        -- Subscription amounts are not required to match
        -- the current plan catalog price.

        WHEN NULLIF(TRIM(RAW_MONTHLY_AMOUNT), '') IS NULL
            THEN 'Missing monthly amount'

        WHEN NOT REGEXP_LIKE(
                 TRIM(RAW_MONTHLY_AMOUNT),
                 '[0-9]+([.][0-9]{1,2})?'
             )
            OR MONTHLY_AMOUNT IS NULL
            OR MONTHLY_AMOUNT < 0
            THEN 'Invalid monthly amount'


        -- ---------------------------------------------------------------------
        -- 4.8 CURRENCY VALIDATION
        -- ---------------------------------------------------------------------
        --
        -- Validate currency format and consistency with
        -- the associated plan.

        WHEN NULLIF(CURRENCY, '') IS NULL
            THEN 'Missing currency'

        WHEN NOT REGEXP_LIKE(CURRENCY, '[A-Z]{3}')
            THEN 'Invalid currency'

        WHEN CURRENCY <> PLAN_CURRENCY
            THEN 'Subscription and plan currency mismatch'


        -- ---------------------------------------------------------------------
        -- 4.9 SOURCE UPDATE TIMESTAMP VALIDATION
        -- ---------------------------------------------------------------------

        WHEN UPDATED_AT IS NULL
            THEN 'Invalid or missing update timestamp'

        WHEN UPDATED_AT < START_DATE::TIMESTAMP_NTZ
            THEN 'Update timestamp before subscription start'

        WHEN UPDATED_AT >
            CONVERT_TIMEZONE(
                'UTC', CURRENT_TIMESTAMP()
            )::TIMESTAMP_NTZ
            THEN 'Future update timestamp'


        -- ---------------------------------------------------------------------
        -- 4.10 VALID RECORD
        -- ---------------------------------------------------------------------

        ELSE 'VALID'

    END AS VALIDATION_STATUS

FROM ENRICHED_DATA;


-- =============================================================================
-- SECTION 5: PRE-LOAD DATA QUALITY PROFILING
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 5.1 VALIDATION STATUS DISTRIBUTION
-- -----------------------------------------------------------------------------

SELECT
    VALIDATION_STATUS,
    COUNT(*) AS RECORD_COUNT
FROM UTILS.VW_SUBSCRIPTIONS_VALIDATED
GROUP BY VALIDATION_STATUS
ORDER BY RECORD_COUNT DESC;


-- -----------------------------------------------------------------------------
-- 5.2 VALID RECORDS AND DUPLICATE PROFILING
-- -----------------------------------------------------------------------------
--
-- Multiple valid records with the same subscription ID
-- may represent repeated records or different versions.
--
-- Historical initialization retains the latest valid state.

SELECT
    COUNT(*) AS TOTAL_VALID_RECORDS,
    COUNT(DISTINCT SUBSCRIPTION_ID) AS UNIQUE_SUBSCRIPTIONS,

    COUNT(*) - COUNT(DISTINCT SUBSCRIPTION_ID)
        AS DUPLICATE_COUNT

FROM UTILS.VW_SUBSCRIPTIONS_VALIDATED
WHERE VALIDATION_STATUS = 'VALID';


-- -----------------------------------------------------------------------------
-- 5.3 INITIALIZATION SAFETY CHECK
-- -----------------------------------------------------------------------------
--
-- Both target tables should be empty before loading.
-- This diagnostic query does not automatically block execution.

SELECT
    'SILVER_SUBSCRIPTIONS' AS TARGET_TABLE,
    COUNT(*) AS EXISTING_RECORDS
FROM SILVER.SUBSCRIPTIONS

UNION ALL

SELECT
    'REJECTED_SUBSCRIPTIONS',
    COUNT(*)
FROM AUDIT.REJECTED_SUBSCRIPTIONS;


-- =============================================================================
-- SECTION 6: HISTORICAL SILVER LOAD
-- =============================================================================

-- Retain the latest valid state per SUBSCRIPTION_ID.
--
-- Deduplication priority:
--   1. Latest business update timestamp.
--   2. Latest ingestion scan timestamp.
--   3. Source filename.
--   4. File row number.
--
-- WARNING:
-- Execute only during historical initialization against
-- an empty Silver subscription table.

INSERT INTO SILVER.SUBSCRIPTIONS
(
    SUBSCRIPTION_ID,
    CUSTOMER_ID,
    PLAN_ID,
    START_DATE,
    CANCELLATION_DATE,
    SUBSCRIPTION_STATUS,
    MONTHLY_AMOUNT,
    CURRENCY,
    UPDATED_AT,
    SOURCE_FILE,
    SCAN_TIME
)

SELECT
    SUBSCRIPTION_ID,
    CUSTOMER_ID,
    PLAN_ID,
    START_DATE,
    CANCELLATION_DATE,
    SUBSCRIPTION_STATUS,
    MONTHLY_AMOUNT,
    CURRENCY,
    UPDATED_AT,
    SOURCE_FILE,
    SCAN_TIME

FROM UTILS.VW_SUBSCRIPTIONS_VALIDATED

WHERE VALIDATION_STATUS = 'VALID'

QUALIFY ROW_NUMBER() OVER (
    PARTITION BY SUBSCRIPTION_ID
    ORDER BY UPDATED_AT DESC,
             SCAN_TIME DESC,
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

INSERT INTO AUDIT.REJECTED_SUBSCRIPTIONS
(
    SUBSCRIPTION_ID,
    CUSTOMER_ID,
    PLAN_ID,
    START_DATE,
    CANCELLATION_DATE,
    SUBSCRIPTION_STATUS,
    MONTHLY_AMOUNT,
    CURRENCY,
    UPDATED_AT,
    SOURCE_FILE,
    FILE_ROW_NUMBER,
    SCAN_TIME,
    REJECTION_REASON
)

SELECT
    RAW_SUBSCRIPTION_ID,
    RAW_CUSTOMER_ID,
    RAW_PLAN_ID,
    RAW_START_DATE,
    RAW_CANCELLATION_DATE,
    RAW_SUBSCRIPTION_STATUS,
    RAW_MONTHLY_AMOUNT,
    RAW_CURRENCY,
    RAW_UPDATED_AT,
    SOURCE_FILE,
    FILE_ROW_NUMBER,
    SCAN_TIME,
    VALIDATION_STATUS

FROM UTILS.VW_SUBSCRIPTIONS_VALIDATED

WHERE VALIDATION_STATUS <> 'VALID';


-- =============================================================================
-- SECTION 8: POST-LOAD DATA QUALITY VALIDATION
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 8.1 SUBSCRIPTION BUSINESS-KEY UNIQUENESS
-- -----------------------------------------------------------------------------
--
-- Expected result: zero rows.

SELECT
    SUBSCRIPTION_ID,
    COUNT(*) AS RECORD_COUNT
FROM SILVER.SUBSCRIPTIONS
GROUP BY SUBSCRIPTION_ID
HAVING COUNT(*) > 1;


-- -----------------------------------------------------------------------------
-- 8.2 CUSTOMER REFERENTIAL INTEGRITY
-- -----------------------------------------------------------------------------
--
-- Expected result: zero orphan subscriptions.

SELECT
    COUNT(*) AS ORPHAN_CUSTOMER_COUNT
FROM SILVER.SUBSCRIPTIONS s

LEFT JOIN SILVER.CUSTOMERS c
    ON s.CUSTOMER_ID = c.CUSTOMER_ID

WHERE c.CUSTOMER_ID IS NULL;


-- -----------------------------------------------------------------------------
-- 8.3 PLAN REFERENTIAL INTEGRITY
-- -----------------------------------------------------------------------------
--
-- Expected result: zero orphan subscriptions.

SELECT
    COUNT(*) AS ORPHAN_PLAN_COUNT
FROM SILVER.SUBSCRIPTIONS s

LEFT JOIN SILVER.PLANS p
    ON s.PLAN_ID = p.PLAN_ID

WHERE p.PLAN_ID IS NULL;


-- -----------------------------------------------------------------------------
-- 8.4 SUBSCRIPTION LIFECYCLE AND REVENUE VALIDATION
-- -----------------------------------------------------------------------------
--
-- Expected result: zero invalid subscriptions.

SELECT
    COUNT(*) AS INVALID_SUBSCRIPTION_COUNT
FROM SILVER.SUBSCRIPTIONS

WHERE SUBSCRIPTION_ID IS NULL
   OR SUBSCRIPTION_ID <= 0
   OR CUSTOMER_ID IS NULL
   OR CUSTOMER_ID <= 0
   OR PLAN_ID IS NULL
   OR PLAN_ID <= 0
   OR START_DATE IS NULL

   OR START_DATE >
       TO_DATE(CONVERT_TIMEZONE('UTC', CURRENT_TIMESTAMP()))

   OR CANCELLATION_DATE < START_DATE

   OR CANCELLATION_DATE >
       TO_DATE(CONVERT_TIMEZONE('UTC', CURRENT_TIMESTAMP()))

   OR SUBSCRIPTION_STATUS IS NULL

   OR SUBSCRIPTION_STATUS NOT IN ('ACTIVE', 'CANCELLED')

   OR (
       SUBSCRIPTION_STATUS = 'ACTIVE'
       AND CANCELLATION_DATE IS NOT NULL
   )

   OR (
       SUBSCRIPTION_STATUS = 'CANCELLED'
       AND CANCELLATION_DATE IS NULL
   )

   OR MONTHLY_AMOUNT IS NULL
   OR MONTHLY_AMOUNT < 0

   OR CURRENCY IS NULL
   OR NOT REGEXP_LIKE(CURRENCY, '[A-Z]{3}')

   OR UPDATED_AT IS NULL
   OR UPDATED_AT < START_DATE::TIMESTAMP_NTZ

   OR UPDATED_AT >
       CONVERT_TIMEZONE(
           'UTC', CURRENT_TIMESTAMP()
       )::TIMESTAMP_NTZ;


-- -----------------------------------------------------------------------------
-- 8.5 CUSTOMER SIGNUP DATE CONSISTENCY
-- -----------------------------------------------------------------------------
--
-- Expected result: zero invalid subscriptions.

SELECT
    COUNT(*) AS INVALID_SIGNUP_DATE_COUNT
FROM SILVER.SUBSCRIPTIONS s

INNER JOIN SILVER.CUSTOMERS c
    ON s.CUSTOMER_ID = c.CUSTOMER_ID

WHERE s.START_DATE < c.SIGNUP_DATE;


-- -----------------------------------------------------------------------------
-- 8.6 PLAN CURRENCY CONSISTENCY
-- -----------------------------------------------------------------------------
--
-- Expected result: zero currency mismatches.

SELECT
    COUNT(*) AS CURRENCY_MISMATCH_COUNT
FROM SILVER.SUBSCRIPTIONS s

INNER JOIN SILVER.PLANS p
    ON s.PLAN_ID = p.PLAN_ID

WHERE s.CURRENCY IS DISTINCT FROM p.CURRENCY;


-- -----------------------------------------------------------------------------
-- 8.7 REJECTED-RECORD DISTRIBUTION
-- -----------------------------------------------------------------------------

SELECT
    REJECTION_REASON,
    COUNT(*) AS REJECTED_RECORD_COUNT
FROM AUDIT.REJECTED_SUBSCRIPTIONS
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
--   + Additional valid records removed by deduplication
--
-- Expected difference: 0.
--
-- This formula applies only to initial historical processing
-- when the validation view reads from Bronze, parent keys
-- are unique, target tables were initially empty, and no
-- incremental ingestion or rejected-record recovery
-- has occurred.

WITH BRONZE_COUNTS AS
(
    SELECT COUNT(*) AS BRONZE_COUNT
    FROM BRONZE.RAW_SUBSCRIPTIONS
),

SILVER_COUNTS AS
(
    SELECT COUNT(*) AS SILVER_COUNT
    FROM SILVER.SUBSCRIPTIONS
),

REJECTED_COUNTS AS
(
    SELECT COUNT(*) AS REJECTED_COUNT
    FROM AUDIT.REJECTED_SUBSCRIPTIONS
),

DUPLICATE_COUNTS AS
(
    SELECT
        COUNT(*) - COUNT(DISTINCT SUBSCRIPTION_ID)
            AS DUPLICATE_COUNT
    FROM UTILS.VW_SUBSCRIPTIONS_VALIDATED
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
--     'BRONZE.RAW_SUBSCRIPTIONS',
--     'SILVER.SUBSCRIPTIONS',
--     'AUDIT.REJECTED_SUBSCRIPTIONS',
--     'UTILS.VW_SUBSCRIPTIONS_VALIDATED',
--     'SUBSCRIPTION_ID'
-- );


-- =============================================================================
-- SECTION 11: SUBSCRIPTION AND REVENUE PROFILING
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 11.1 SUBSCRIPTION STATUS DISTRIBUTION
-- -----------------------------------------------------------------------------

SELECT
    SUBSCRIPTION_STATUS,
    COUNT(*) AS SUBSCRIPTION_COUNT
FROM SILVER.SUBSCRIPTIONS
GROUP BY SUBSCRIPTION_STATUS
ORDER BY SUBSCRIPTION_COUNT DESC;


-- -----------------------------------------------------------------------------
-- 11.2 CURRENT RECURRING REVENUE BASELINE
-- -----------------------------------------------------------------------------
--
-- MRR includes only active subscriptions.
-- ARR represents annualized recurring revenue.
--
-- Revenue is grouped by currency to avoid combining
-- monetary amounts across different currencies.
--
-- This is a current-state diagnostic, not historical
-- revenue reconstruction.

SELECT
    CURRENCY,

    COUNT(*) AS ACTIVE_SUBSCRIPTIONS,

    COUNT(DISTINCT CUSTOMER_ID)
        AS ACTIVE_CUSTOMERS,

    SUM(MONTHLY_AMOUNT) AS TOTAL_MRR,

    SUM(MONTHLY_AMOUNT) * 12 AS TOTAL_ARR,

    ROUND(AVG(MONTHLY_AMOUNT), 2)
        AS AVG_MRR_PER_SUBSCRIPTION

FROM SILVER.SUBSCRIPTIONS

WHERE SUBSCRIPTION_STATUS = 'ACTIVE'

GROUP BY CURRENCY

ORDER BY CURRENCY;


-- -----------------------------------------------------------------------------
-- 11.3 CURRENT REVENUE BY SUBSCRIPTION PLAN
-- -----------------------------------------------------------------------------

SELECT
    p.PLAN_ID,
    p.PLAN_NAME,
    s.CURRENCY,

    COUNT(*) AS ACTIVE_SUBSCRIPTIONS,

    SUM(s.MONTHLY_AMOUNT) AS PLAN_MRR,

    SUM(s.MONTHLY_AMOUNT) * 12 AS PLAN_ARR

FROM SILVER.SUBSCRIPTIONS s

INNER JOIN SILVER.PLANS p
    ON s.PLAN_ID = p.PLAN_ID

WHERE s.SUBSCRIPTION_STATUS = 'ACTIVE'

GROUP BY
    p.PLAN_ID,
    p.PLAN_NAME,
    s.CURRENCY

ORDER BY
    s.CURRENCY,
    PLAN_MRR DESC;


-- =============================================================================
-- END OF SCRIPT
-- =============================================================================