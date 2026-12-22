-- =============================================================================
-- PROJECT     : SaaS Revenue & Customer Intelligence Platform
-- MODULE      : 03 - Silver Layer
-- FILE        : silver_invoices.sql
--
-- PURPOSE     :
--   1. Create the typed invoice table.
--   2. Standardize and validate invoice attributes.
--   3. Validate subscription, customer and plan relationships.
--   4. Validate billing dates, amounts and currency.
--   5. Deduplicate valid invoice records.
--   6. Capture rejected records for auditing.
--   7. Reconcile historical source and target counts.
--
-- PREREQUISITES:
--   - Complete environment setup.
--   - Complete historical Bronze ingestion.
--   - Complete Silver customer initialization.
--   - Complete Silver plan initialization.
--   - Complete Silver subscription initialization.
--
-- DESIGN PRINCIPLES:
--   - Preserve original attributes for rejected records.
--   - Use safe data type conversions.
--   - Validate parent-child relationships.
--   - Evaluate business-date validation using UTC.
--   - Preserve historical invoice pricing and plan associations.
--   - Retain ingestion metadata for traceability.
--
-- EXECUTION NOTES:
--   - This script initializes historical invoices.
--   - Execute historical INSERT statements only once against
--     empty Silver and corresponding audit tables.
--   - Complete invoice initialization before loading payments.
--   - Do not rerun this script after switching to incremental
--     processing.
--   - Incremental setup redirects the validation view to
--     UTILS.STG_INVOICES.
--   - Subsequent invoice processing uses transactional MERGE.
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
-- SECTION 2: SILVER INVOICE TABLE
-- =============================================================================

-- Store validated billing transactions.
--
-- Invoice amounts and plan associations represent billing
-- records rather than the current subscription state.

CREATE TABLE IF NOT EXISTS SILVER.INVOICES
(
    INVOICE_ID NUMBER(38,0) NOT NULL,
    SUBSCRIPTION_ID NUMBER(38,0) NOT NULL,
    CUSTOMER_ID NUMBER(38,0) NOT NULL,
    PLAN_ID NUMBER(38,0) NOT NULL,

    INVOICE_DATE DATE NOT NULL,
    DUE_DATE DATE NOT NULL,

    INVOICE_AMOUNT NUMBER(10,2) NOT NULL,
    CURRENCY VARCHAR(3) NOT NULL,

    -- Ingestion and processing metadata.
    SOURCE_FILE VARCHAR,
    SCAN_TIME TIMESTAMP_LTZ,
    PROCESSED_AT TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP(),

    -- Informational business-key constraint.
    PRIMARY KEY (INVOICE_ID),

    -- Informational parent-child relationships.
    FOREIGN KEY (SUBSCRIPTION_ID)
        REFERENCES SILVER.SUBSCRIPTIONS(SUBSCRIPTION_ID),

    FOREIGN KEY (CUSTOMER_ID)
        REFERENCES SILVER.CUSTOMERS(CUSTOMER_ID),

    FOREIGN KEY (PLAN_ID)
        REFERENCES SILVER.PLANS(PLAN_ID)
);


-- =============================================================================
-- SECTION 3: REJECTED INVOICE TABLE
-- =============================================================================

-- Preserve original source attributes, ingestion metadata
-- and rejection reasons for investigation and recovery.

CREATE TABLE IF NOT EXISTS AUDIT.REJECTED_INVOICES
(
    INVOICE_ID VARCHAR,
    SUBSCRIPTION_ID VARCHAR,
    CUSTOMER_ID VARCHAR,
    PLAN_ID VARCHAR,
    INVOICE_DATE VARCHAR,
    DUE_DATE VARCHAR,
    INVOICE_AMOUNT VARCHAR,
    CURRENCY VARCHAR,

    SOURCE_FILE VARCHAR,
    FILE_ROW_NUMBER NUMBER,
    SCAN_TIME TIMESTAMP_LTZ,

    REJECTION_REASON VARCHAR,
    REJECTED_AT TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP()
);


-- =============================================================================
-- SECTION 4: INVOICE VALIDATION VIEW
-- =============================================================================

-- Validation is performed in three logical stages:
--
--   CLEANED_DATA:
--       Preserve original attributes, standardize values
--       and perform safe data type conversions.
--
--   ENRICHED_DATA:
--       Retrieve subscription, customer and plan attributes
--       required for cross-table validation.
--
--   FINAL SELECT:
--       Apply business validation rules and assign
--       the first applicable rejection reason.
--
-- Historical processing reads directly from Bronze.
-- Incremental setup later redirects the source to
-- UTILS.STG_INVOICES.


CREATE OR REPLACE VIEW UTILS.VW_INVOICES_VALIDATED AS

WITH CLEANED_DATA AS
(
    SELECT
        -- Original source attributes.
        INVOICE_ID AS RAW_INVOICE_ID,
        SUBSCRIPTION_ID AS RAW_SUBSCRIPTION_ID,
        CUSTOMER_ID AS RAW_CUSTOMER_ID,
        PLAN_ID AS RAW_PLAN_ID,
        INVOICE_DATE AS RAW_INVOICE_DATE,
        DUE_DATE AS RAW_DUE_DATE,
        INVOICE_AMOUNT AS RAW_INVOICE_AMOUNT,
        CURRENCY AS RAW_CURRENCY,

        -- Business-key conversion.
        TRY_TO_NUMBER(TRIM(INVOICE_ID))
            AS INVOICE_ID,

        TRY_TO_NUMBER(TRIM(SUBSCRIPTION_ID))
            AS SUBSCRIPTION_ID,

        TRY_TO_NUMBER(TRIM(CUSTOMER_ID))
            AS CUSTOMER_ID,

        TRY_TO_NUMBER(TRIM(PLAN_ID))
            AS PLAN_ID,

        -- Billing dates.
        TRY_TO_DATE(INVOICE_DATE, 'YYYY-MM-DD')
            AS INVOICE_DATE,

        TRY_TO_DATE(DUE_DATE, 'YYYY-MM-DD')
            AS DUE_DATE,

        -- Billing amount and currency.
        TRY_TO_NUMBER(TRIM(INVOICE_AMOUNT), 10, 2)
            AS INVOICE_AMOUNT,

        UPPER(TRIM(CURRENCY))
            AS CURRENCY,

        -- Source metadata.
        SOURCE_FILE,
        FILE_ROW_NUMBER,
        SCAN_TIME

    FROM BRONZE.RAW_INVOICES
),

ENRICHED_DATA AS
(
    SELECT
        i.*,

        -- Subscription relationship and lifecycle.
        s.SUBSCRIPTION_ID AS MATCHED_SUBSCRIPTION_ID,
        s.CUSTOMER_ID AS SUBSCRIPTION_CUSTOMER_ID,
        s.START_DATE AS SUBSCRIPTION_START_DATE,

        s.CANCELLATION_DATE
            AS SUBSCRIPTION_CANCELLATION_DATE,

        -- Customer relationship and signup date.
        c.CUSTOMER_ID AS MATCHED_CUSTOMER_ID,
        c.SIGNUP_DATE AS CUSTOMER_SIGNUP_DATE,

        -- Plan relationship and currency.
        p.PLAN_ID AS MATCHED_PLAN_ID,
        p.CURRENCY AS PLAN_CURRENCY

    FROM CLEANED_DATA i

    LEFT JOIN SILVER.SUBSCRIPTIONS s
        ON i.SUBSCRIPTION_ID = s.SUBSCRIPTION_ID

    LEFT JOIN SILVER.CUSTOMERS c
        ON i.CUSTOMER_ID = c.CUSTOMER_ID

    LEFT JOIN SILVER.PLANS p
        ON i.PLAN_ID = p.PLAN_ID
)

SELECT
    *,

    CASE

        -- ---------------------------------------------------------------------
        -- 4.1 INVOICE ID VALIDATION
        -- ---------------------------------------------------------------------

        WHEN NULLIF(TRIM(RAW_INVOICE_ID), '') IS NULL
            THEN 'Missing invoice ID'

        WHEN NOT REGEXP_LIKE(
                 TRIM(RAW_INVOICE_ID), '[0-9]+'
             )
            OR INVOICE_ID IS NULL
            OR INVOICE_ID <= 0
            THEN 'Invalid invoice ID'


        -- ---------------------------------------------------------------------
        -- 4.2 SUBSCRIPTION ID AND RELATIONSHIP VALIDATION
        -- ---------------------------------------------------------------------

        WHEN NULLIF(TRIM(RAW_SUBSCRIPTION_ID), '') IS NULL
            THEN 'Missing subscription ID'

        WHEN NOT REGEXP_LIKE(
                 TRIM(RAW_SUBSCRIPTION_ID), '[0-9]+'
             )
            OR SUBSCRIPTION_ID IS NULL
            OR SUBSCRIPTION_ID <= 0
            THEN 'Invalid subscription ID'

        WHEN MATCHED_SUBSCRIPTION_ID IS NULL
            THEN 'Subscription does not exist'


        -- ---------------------------------------------------------------------
        -- 4.3 CUSTOMER ID AND OWNERSHIP VALIDATION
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

        WHEN CUSTOMER_ID <> SUBSCRIPTION_CUSTOMER_ID
            THEN 'Invoice customer does not match subscription owner'


        -- ---------------------------------------------------------------------
        -- 4.4 PLAN ID AND RELATIONSHIP VALIDATION
        -- ---------------------------------------------------------------------
        --
        -- Validate that the invoice plan exists.
        --
        -- Do not compare the invoice plan against the current
        -- subscription plan because historical invoices may
        -- reference plans used before upgrades or downgrades.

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
        -- 4.5 INVOICE DATE VALIDATION
        -- ---------------------------------------------------------------------

        WHEN INVOICE_DATE IS NULL
            THEN 'Invalid or missing invoice date'

        WHEN INVOICE_DATE >
            TO_DATE(CONVERT_TIMEZONE('UTC', CURRENT_TIMESTAMP()))
            THEN 'Future invoice date'

        WHEN INVOICE_DATE < CUSTOMER_SIGNUP_DATE
            THEN 'Invoice generated before customer signup'

        WHEN INVOICE_DATE < SUBSCRIPTION_START_DATE
            THEN 'Invoice generated before subscription start'

        WHEN SUBSCRIPTION_CANCELLATION_DATE IS NOT NULL
            AND INVOICE_DATE > SUBSCRIPTION_CANCELLATION_DATE
            THEN 'Invoice generated after subscription cancellation'


        -- ---------------------------------------------------------------------
        -- 4.6 DUE DATE VALIDATION
        -- ---------------------------------------------------------------------
        --
        -- Future due dates are permitted.
        -- The due date must not precede the invoice date.

        WHEN DUE_DATE IS NULL
            THEN 'Invalid or missing due date'

        WHEN DUE_DATE < INVOICE_DATE
            THEN 'Due date before invoice date'


        -- ---------------------------------------------------------------------
        -- 4.7 INVOICE AMOUNT VALIDATION
        -- ---------------------------------------------------------------------
        --
        -- Zero-valued invoices are permitted.
        -- Negative amounts and invalid numeric formats
        -- are rejected.
        --
        -- Historical invoice amounts are not required to
        -- match current subscription or plan prices.

        WHEN NULLIF(TRIM(RAW_INVOICE_AMOUNT), '') IS NULL
            THEN 'Missing invoice amount'

        WHEN NOT REGEXP_LIKE(
                 TRIM(RAW_INVOICE_AMOUNT),
                 '[0-9]+([.][0-9]{1,2})?'
             )
            OR INVOICE_AMOUNT IS NULL
            OR INVOICE_AMOUNT < 0
            THEN 'Invalid invoice amount'


        -- ---------------------------------------------------------------------
        -- 4.8 CURRENCY VALIDATION
        -- ---------------------------------------------------------------------
        --
        -- Validate the three-letter currency format and
        -- consistency with the associated plan.
        --
        -- This uses the current plan catalog and assumes
        -- that plan currencies remain stable.

        WHEN NULLIF(CURRENCY, '') IS NULL
            THEN 'Missing currency'

        WHEN NOT REGEXP_LIKE(CURRENCY, '[A-Z]{3}')
            THEN 'Invalid currency'

        WHEN CURRENCY <> PLAN_CURRENCY
            THEN 'Invoice and plan currency mismatch'


        -- ---------------------------------------------------------------------
        -- 4.9 VALID RECORD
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
FROM UTILS.VW_INVOICES_VALIDATED
GROUP BY VALIDATION_STATUS
ORDER BY RECORD_COUNT DESC;


-- -----------------------------------------------------------------------------
-- 5.2 VALID RECORDS AND DUPLICATE PROFILING
-- -----------------------------------------------------------------------------

SELECT
    COUNT(*) AS TOTAL_VALID_RECORDS,
    COUNT(DISTINCT INVOICE_ID) AS UNIQUE_INVOICES,

    COUNT(*) - COUNT(DISTINCT INVOICE_ID)
        AS DUPLICATE_COUNT

FROM UTILS.VW_INVOICES_VALIDATED
WHERE VALIDATION_STATUS = 'VALID';


-- -----------------------------------------------------------------------------
-- 5.3 INITIALIZATION SAFETY CHECK
-- -----------------------------------------------------------------------------
--
-- Both target tables should be empty before loading.
-- This diagnostic query does not automatically block execution.

SELECT
    'SILVER_INVOICES' AS TARGET_TABLE,
    COUNT(*) AS EXISTING_RECORDS
FROM SILVER.INVOICES

UNION ALL

SELECT
    'REJECTED_INVOICES',
    COUNT(*)
FROM AUDIT.REJECTED_INVOICES;


-- =============================================================================
-- SECTION 6: HISTORICAL SILVER LOAD
-- =============================================================================

-- Retain one valid record per INVOICE_ID.
--
-- Deduplication priority:
--   1. Most recent ingestion scan timestamp.
--   2. Source filename.
--   3. File row number.
--
-- The source does not provide an invoice update timestamp.
-- Therefore, deduplication uses ingestion metadata.
--
-- WARNING:
-- Execute only during historical initialization against
-- an empty Silver invoice table.


INSERT INTO SILVER.INVOICES
(
    INVOICE_ID,
    SUBSCRIPTION_ID,
    CUSTOMER_ID,
    PLAN_ID,
    INVOICE_DATE,
    DUE_DATE,
    INVOICE_AMOUNT,
    CURRENCY,
    SOURCE_FILE,
    SCAN_TIME
)

SELECT
    INVOICE_ID,
    SUBSCRIPTION_ID,
    CUSTOMER_ID,
    PLAN_ID,
    INVOICE_DATE,
    DUE_DATE,
    INVOICE_AMOUNT,
    CURRENCY,
    SOURCE_FILE,
    SCAN_TIME

FROM UTILS.VW_INVOICES_VALIDATED

WHERE VALIDATION_STATUS = 'VALID'

QUALIFY ROW_NUMBER() OVER (
    PARTITION BY INVOICE_ID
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


INSERT INTO AUDIT.REJECTED_INVOICES
(
    INVOICE_ID,
    SUBSCRIPTION_ID,
    CUSTOMER_ID,
    PLAN_ID,
    INVOICE_DATE,
    DUE_DATE,
    INVOICE_AMOUNT,
    CURRENCY,
    SOURCE_FILE,
    FILE_ROW_NUMBER,
    SCAN_TIME,
    REJECTION_REASON
)

SELECT
    RAW_INVOICE_ID,
    RAW_SUBSCRIPTION_ID,
    RAW_CUSTOMER_ID,
    RAW_PLAN_ID,
    RAW_INVOICE_DATE,
    RAW_DUE_DATE,
    RAW_INVOICE_AMOUNT,
    RAW_CURRENCY,
    SOURCE_FILE,
    FILE_ROW_NUMBER,
    SCAN_TIME,
    VALIDATION_STATUS

FROM UTILS.VW_INVOICES_VALIDATED

WHERE VALIDATION_STATUS <> 'VALID';


-- =============================================================================
-- SECTION 8: POST-LOAD DATA QUALITY VALIDATION
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 8.1 INVOICE BUSINESS-KEY UNIQUENESS
-- -----------------------------------------------------------------------------
--
-- Expected result: zero rows.

SELECT
    INVOICE_ID,
    COUNT(*) AS RECORD_COUNT
FROM SILVER.INVOICES
GROUP BY INVOICE_ID
HAVING COUNT(*) > 1;


-- -----------------------------------------------------------------------------
-- 8.2 SUBSCRIPTION REFERENTIAL INTEGRITY
-- -----------------------------------------------------------------------------
--
-- Expected result: zero orphan invoices.

SELECT
    COUNT(*) AS ORPHAN_SUBSCRIPTION_COUNT
FROM SILVER.INVOICES i

LEFT JOIN SILVER.SUBSCRIPTIONS s
    ON i.SUBSCRIPTION_ID = s.SUBSCRIPTION_ID

WHERE s.SUBSCRIPTION_ID IS NULL;


-- -----------------------------------------------------------------------------
-- 8.3 CUSTOMER REFERENTIAL INTEGRITY
-- -----------------------------------------------------------------------------
--
-- Expected result: zero orphan invoices.

SELECT
    COUNT(*) AS ORPHAN_CUSTOMER_COUNT
FROM SILVER.INVOICES i

LEFT JOIN SILVER.CUSTOMERS c
    ON i.CUSTOMER_ID = c.CUSTOMER_ID

WHERE c.CUSTOMER_ID IS NULL;


-- -----------------------------------------------------------------------------
-- 8.4 PLAN REFERENTIAL INTEGRITY
-- -----------------------------------------------------------------------------
--
-- Expected result: zero orphan invoices.

SELECT
    COUNT(*) AS ORPHAN_PLAN_COUNT
FROM SILVER.INVOICES i

LEFT JOIN SILVER.PLANS p
    ON i.PLAN_ID = p.PLAN_ID

WHERE p.PLAN_ID IS NULL;


-- -----------------------------------------------------------------------------
-- 8.5 SUBSCRIPTION OWNERSHIP CONSISTENCY
-- -----------------------------------------------------------------------------
--
-- Expected result: zero ownership mismatches.

SELECT
    COUNT(*) AS CUSTOMER_MISMATCH_COUNT
FROM SILVER.INVOICES i

INNER JOIN SILVER.SUBSCRIPTIONS s
    ON i.SUBSCRIPTION_ID = s.SUBSCRIPTION_ID

WHERE i.CUSTOMER_ID IS DISTINCT FROM s.CUSTOMER_ID;


-- -----------------------------------------------------------------------------
-- 8.6 BILLING DATE AND AMOUNT VALIDATION
-- -----------------------------------------------------------------------------
--
-- Expected result: zero invalid invoices.

SELECT
    COUNT(*) AS INVALID_INVOICE_COUNT
FROM SILVER.INVOICES

WHERE INVOICE_ID IS NULL
   OR INVOICE_ID <= 0
   OR SUBSCRIPTION_ID IS NULL
   OR SUBSCRIPTION_ID <= 0
   OR CUSTOMER_ID IS NULL
   OR CUSTOMER_ID <= 0
   OR PLAN_ID IS NULL
   OR PLAN_ID <= 0

   OR INVOICE_DATE IS NULL

   OR INVOICE_DATE >
       TO_DATE(CONVERT_TIMEZONE('UTC', CURRENT_TIMESTAMP()))

   OR DUE_DATE IS NULL
   OR DUE_DATE < INVOICE_DATE

   OR INVOICE_AMOUNT IS NULL
   OR INVOICE_AMOUNT < 0

   OR CURRENCY IS NULL
   OR NOT REGEXP_LIKE(CURRENCY, '[A-Z]{3}');


-- -----------------------------------------------------------------------------
-- 8.7 CUSTOMER SIGNUP DATE CONSISTENCY
-- -----------------------------------------------------------------------------
--
-- Expected result: zero invalid invoices.

SELECT
    COUNT(*) AS INVALID_SIGNUP_DATE_COUNT
FROM SILVER.INVOICES i

INNER JOIN SILVER.CUSTOMERS c
    ON i.CUSTOMER_ID = c.CUSTOMER_ID

WHERE i.INVOICE_DATE < c.SIGNUP_DATE;


-- -----------------------------------------------------------------------------
-- 8.8 SUBSCRIPTION LIFECYCLE CONSISTENCY
-- -----------------------------------------------------------------------------
--
-- Expected result: zero invalid invoices during initialization.
--
-- This check uses the current subscription state.

SELECT
    COUNT(*) AS INVALID_LIFECYCLE_COUNT
FROM SILVER.INVOICES i

INNER JOIN SILVER.SUBSCRIPTIONS s
    ON i.SUBSCRIPTION_ID = s.SUBSCRIPTION_ID

WHERE i.INVOICE_DATE < s.START_DATE

   OR (
       s.CANCELLATION_DATE IS NOT NULL
       AND i.INVOICE_DATE > s.CANCELLATION_DATE
   );


-- -----------------------------------------------------------------------------
-- 8.9 PLAN CURRENCY CONSISTENCY
-- -----------------------------------------------------------------------------
--
-- Expected result: zero currency mismatches.

SELECT
    COUNT(*) AS CURRENCY_MISMATCH_COUNT
FROM SILVER.INVOICES i

INNER JOIN SILVER.PLANS p
    ON i.PLAN_ID = p.PLAN_ID

WHERE i.CURRENCY IS DISTINCT FROM p.CURRENCY;


-- -----------------------------------------------------------------------------
-- 8.10 REJECTED-RECORD DISTRIBUTION
-- -----------------------------------------------------------------------------

SELECT
    REJECTION_REASON,
    COUNT(*) AS REJECTED_RECORD_COUNT
FROM AUDIT.REJECTED_INVOICES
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
-- when the validation view reads from Bronze, parent keys
-- are unique, target tables were initially empty, and no
-- incremental ingestion or rejected-record recovery
-- has occurred.


WITH BRONZE_COUNTS AS
(
    SELECT COUNT(*) AS BRONZE_COUNT
    FROM BRONZE.RAW_INVOICES
),

SILVER_COUNTS AS
(
    SELECT COUNT(*) AS SILVER_COUNT
    FROM SILVER.INVOICES
),

REJECTED_COUNTS AS
(
    SELECT COUNT(*) AS REJECTED_COUNT
    FROM AUDIT.REJECTED_INVOICES
),

DUPLICATE_COUNTS AS
(
    SELECT
        COUNT(*) - COUNT(DISTINCT INVOICE_ID)
            AS DUPLICATE_COUNT
    FROM UTILS.VW_INVOICES_VALIDATED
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
--     'BRONZE.RAW_INVOICES',
--     'SILVER.INVOICES',
--     'AUDIT.REJECTED_INVOICES',
--     'UTILS.VW_INVOICES_VALIDATED',
--     'INVOICE_ID'
-- );


-- =============================================================================
-- SECTION 11: INVOICE AND BILLING PROFILING
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 11.1 OVERALL BILLING SUMMARY
-- -----------------------------------------------------------------------------
--
-- Invoice amounts represent billed amounts.
-- They do not represent collected payments or MRR.
--
-- Monetary amounts are grouped by currency.


SELECT
    CURRENCY,

    COUNT(*) AS TOTAL_INVOICES,

    COUNT(DISTINCT CUSTOMER_ID)
        AS BILLED_CUSTOMERS,

    COUNT(DISTINCT SUBSCRIPTION_ID)
        AS BILLED_SUBSCRIPTIONS,

    SUM(INVOICE_AMOUNT)
        AS TOTAL_BILLED_AMOUNT,

    ROUND(AVG(INVOICE_AMOUNT), 2)
        AS AVG_INVOICE_AMOUNT,

    MIN(INVOICE_DATE)
        AS FIRST_INVOICE_DATE,

    MAX(INVOICE_DATE)
        AS LAST_INVOICE_DATE

FROM SILVER.INVOICES

GROUP BY CURRENCY

ORDER BY CURRENCY;


-- -----------------------------------------------------------------------------
-- 11.2 MONTHLY BILLING DISTRIBUTION
-- -----------------------------------------------------------------------------
--
-- Summarize invoice amounts by billing month.
-- This is an invoice-based diagnostic, not historical MRR
-- reconstruction or recognized revenue.
--
-- The synthetic invoice dataset is not a complete billing ledger.


SELECT
    DATE_TRUNC('MONTH', INVOICE_DATE)::DATE
        AS BILLING_MONTH,

    CURRENCY,

    COUNT(*) AS TOTAL_INVOICES,

    COUNT(DISTINCT CUSTOMER_ID)
        AS BILLED_CUSTOMERS,

    SUM(INVOICE_AMOUNT)
        AS TOTAL_BILLED_AMOUNT

FROM SILVER.INVOICES

GROUP BY
    BILLING_MONTH,
    CURRENCY

ORDER BY
    BILLING_MONTH,
    CURRENCY;


-- =============================================================================
-- END OF SCRIPT
-- =============================================================================