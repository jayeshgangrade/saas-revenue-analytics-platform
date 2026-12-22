-- =============================================================================
-- PROJECT     : SaaS Revenue & Customer Intelligence Platform
-- MODULE      : 03 - Silver Layer
-- FILE        : silver_payments.sql
--
-- PURPOSE     :
--   1. Create the typed payment table.
--   2. Extract and standardize JSON payment attributes.
--   3. Validate invoice and customer relationships.
--   4. Validate payment dates, amounts, status and currency.
--   5. Preserve legitimate payment retry attempts.
--   6. Deduplicate valid payment records.
--   7. Capture rejected records for auditing.
--   8. Reconcile historical source and target counts.
--
-- PREREQUISITES:
--   - Complete environment setup.
--   - Complete historical Bronze ingestion.
--   - Complete Silver customer initialization.
--   - Complete Silver invoice initialization.
--
-- DESIGN PRINCIPLES:
--   - Preserve complete JSON payloads for rejected records.
--   - Use safe data type conversions.
--   - Normalize payment timestamps to UTC.
--   - Validate parent-child relationships.
--   - Preserve individual payment attempts.
--   - Retain ingestion metadata for traceability.
--
-- EXECUTION NOTES:
--   - This script initializes historical payment records.
--   - Execute historical INSERT statements only once against
--     empty Silver and corresponding audit tables.
--   - Do not rerun this script after switching to incremental
--     processing.
--   - Incremental setup redirects the validation view to
--     UTILS.STG_PAYMENTS.
--   - Subsequent payment processing uses transactional MERGE.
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
-- SECTION 2: SILVER PAYMENT TABLE
-- =============================================================================

-- Store one record per payment attempt.
--
-- Multiple payment IDs may reference the same invoice.
-- Failed attempts and subsequent retries are retained.

CREATE TABLE IF NOT EXISTS SILVER.PAYMENTS
(
    PAYMENT_ID NUMBER(38,0) NOT NULL,
    INVOICE_ID NUMBER(38,0) NOT NULL,
    CUSTOMER_ID NUMBER(38,0) NOT NULL,

    PAYMENT_DATE DATE NOT NULL,
    PAYMENT_AMOUNT NUMBER(10,2) NOT NULL,

    PAYMENT_STATUS VARCHAR NOT NULL,
    PAYMENT_METHOD VARCHAR NOT NULL,
    FAILURE_REASON VARCHAR,

    CURRENCY VARCHAR(3) NOT NULL,

    -- Ingestion and processing metadata.
    SOURCE_FILE VARCHAR,
    SCAN_TIME TIMESTAMP_LTZ,
    PROCESSED_AT TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP(),

    -- Informational business-key constraint.
    PRIMARY KEY (PAYMENT_ID),

    -- Informational parent-child relationships.
    FOREIGN KEY (INVOICE_ID)
        REFERENCES SILVER.INVOICES(INVOICE_ID),

    FOREIGN KEY (CUSTOMER_ID)
        REFERENCES SILVER.CUSTOMERS(CUSTOMER_ID)
);


-- =============================================================================
-- SECTION 3: REJECTED PAYMENT TABLE
-- =============================================================================

-- Preserve the complete original JSON payload.
--
-- This retains source attributes even when records contain
-- missing, malformed or unexpected JSON fields.

CREATE TABLE IF NOT EXISTS AUDIT.REJECTED_PAYMENTS
(
    RAW_DATA VARIANT,

    SOURCE_FILE VARCHAR,
    FILE_ROW_NUMBER NUMBER,
    SCAN_TIME TIMESTAMP_LTZ,

    REJECTION_REASON VARCHAR,
    REJECTED_AT TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP()
);


-- =============================================================================
-- SECTION 4: PAYMENT VALIDATION VIEW
-- =============================================================================

-- Validation is performed in three logical stages:
--
--   CLEANED_DATA:
--       Extract JSON attributes, normalize text values,
--       handle JSON nulls and perform safe conversions.
--
--   ENRICHED_DATA:
--       Retrieve invoice and customer attributes required
--       for cross-table validation.
--
--   FINAL SELECT:
--       Apply business validation rules and assign
--       the first applicable rejection reason.
--
-- JSON attribute names are case-sensitive.
--
-- Historical processing reads directly from Bronze.
-- Incremental setup later redirects the source to
-- UTILS.STG_PAYMENTS.


CREATE OR REPLACE VIEW UTILS.VW_PAYMENTS_VALIDATED AS

WITH CLEANED_DATA AS
(
    SELECT
        -- Preserve the complete original JSON payload.
        RAW_DATA,

        -- Business-key conversion.
        TRY_TO_NUMBER(RAW_DATA:payment_id::VARCHAR)
            AS PAYMENT_ID,

        TRY_TO_NUMBER(RAW_DATA:invoice_id::VARCHAR)
            AS INVOICE_ID,

        TRY_TO_NUMBER(RAW_DATA:customer_id::VARCHAR)
            AS CUSTOMER_ID,

        -- Normalize explicitly offset-bearing timestamps
        -- to UTC before extracting the payment date.
        --
        -- Timestamps without an explicit offset are
        -- assumed to already represent UTC.

        CASE
            WHEN REGEXP_LIKE(
                TRIM(RAW_DATA:payment_date::VARCHAR),
                '.*([Zz]|[+-][0-9]{2}:?[0-9]{2})$'
            )
            THEN CONVERT_TIMEZONE(
                'UTC',
                TRY_TO_TIMESTAMP_TZ(
                    TRIM(RAW_DATA:payment_date::VARCHAR)
                )
            )::TIMESTAMP_NTZ

            ELSE TRY_TO_TIMESTAMP_NTZ(
                TRIM(RAW_DATA:payment_date::VARCHAR)
            )

        END::DATE AS PAYMENT_DATE,

        -- Payment amount conversion.
        TRY_TO_NUMBER(
            RAW_DATA:payment_amount::VARCHAR, 10, 2
        ) AS PAYMENT_AMOUNT,

        -- Normalize equivalent successful payment statuses.
        CASE
            WHEN UPPER(TRIM(RAW_DATA:payment_status::VARCHAR))
                IN ('SUCCESSFUL', 'SUCCESS')
                THEN 'SUCCESS'

            ELSE UPPER(TRIM(RAW_DATA:payment_status::VARCHAR))

        END AS PAYMENT_STATUS,

        -- Standardize payment method.
        UPPER(TRIM(RAW_DATA:payment_method::VARCHAR))
            AS PAYMENT_METHOD,

        -- Normalize JSON null to SQL NULL.
        --
        -- Missing attributes also return SQL NULL.
        -- Literal strings such as 'null' remain strings
        -- and are evaluated by the validation rules.

        CASE
            WHEN IS_NULL_VALUE(RAW_DATA:failure_reason)
                THEN NULL

            ELSE TRIM(RAW_DATA:failure_reason::VARCHAR)

        END AS FAILURE_REASON,

        -- Standardize currency.
        UPPER(TRIM(RAW_DATA:currency::VARCHAR))
            AS CURRENCY,

        -- Source metadata.
        SOURCE_FILE,
        FILE_ROW_NUMBER,
        SCAN_TIME

    FROM BRONZE.RAW_PAYMENTS
),

ENRICHED_DATA AS
(
    SELECT
        p.*,

        -- Invoice relationship and billing attributes.
        s.INVOICE_ID AS MATCHED_INVOICE_ID,
        s.CUSTOMER_ID AS INVOICE_CUSTOMER_ID,
        s.INVOICE_DATE AS INVOICE_DATE,
        s.INVOICE_AMOUNT AS INVOICE_AMOUNT,
        s.CURRENCY AS INVOICE_CURRENCY,

        -- Customer relationship.
        c.CUSTOMER_ID AS MATCHED_CUSTOMER_ID

    FROM CLEANED_DATA p

    LEFT JOIN SILVER.INVOICES s
        ON p.INVOICE_ID = s.INVOICE_ID

    LEFT JOIN SILVER.CUSTOMERS c
        ON p.CUSTOMER_ID = c.CUSTOMER_ID
)

SELECT
    *,

    CASE

        -- ---------------------------------------------------------------------
        -- 4.1 PAYMENT ID VALIDATION
        -- ---------------------------------------------------------------------

        WHEN RAW_DATA:payment_id IS NULL
            OR IS_NULL_VALUE(RAW_DATA:payment_id)
            OR NULLIF(
                TRIM(RAW_DATA:payment_id::VARCHAR), ''
            ) IS NULL
            THEN 'Missing payment ID'

        WHEN NOT REGEXP_LIKE(
                 TRIM(RAW_DATA:payment_id::VARCHAR),
                 '[0-9]+'
             )
            OR PAYMENT_ID IS NULL
            OR PAYMENT_ID <= 0
            THEN 'Invalid payment ID'


        -- ---------------------------------------------------------------------
        -- 4.2 INVOICE ID AND RELATIONSHIP VALIDATION
        -- ---------------------------------------------------------------------

        WHEN RAW_DATA:invoice_id IS NULL
            OR IS_NULL_VALUE(RAW_DATA:invoice_id)
            OR NULLIF(
                TRIM(RAW_DATA:invoice_id::VARCHAR), ''
            ) IS NULL
            THEN 'Missing invoice ID'

        WHEN NOT REGEXP_LIKE(
                 TRIM(RAW_DATA:invoice_id::VARCHAR),
                 '[0-9]+'
             )
            OR INVOICE_ID IS NULL
            OR INVOICE_ID <= 0
            THEN 'Invalid invoice ID'

        WHEN MATCHED_INVOICE_ID IS NULL
            THEN 'Invoice does not exist'


        -- ---------------------------------------------------------------------
        -- 4.3 CUSTOMER ID AND OWNERSHIP VALIDATION
        -- ---------------------------------------------------------------------

        WHEN RAW_DATA:customer_id IS NULL
            OR IS_NULL_VALUE(RAW_DATA:customer_id)
            OR NULLIF(
                TRIM(RAW_DATA:customer_id::VARCHAR), ''
            ) IS NULL
            THEN 'Missing customer ID'

        WHEN NOT REGEXP_LIKE(
                 TRIM(RAW_DATA:customer_id::VARCHAR),
                 '[0-9]+'
             )
            OR CUSTOMER_ID IS NULL
            OR CUSTOMER_ID <= 0
            THEN 'Invalid customer ID'

        WHEN MATCHED_CUSTOMER_ID IS NULL
            THEN 'Customer does not exist'

        WHEN CUSTOMER_ID <> INVOICE_CUSTOMER_ID
            THEN 'Payment customer does not match invoice owner'


        -- ---------------------------------------------------------------------
        -- 4.4 PAYMENT DATE VALIDATION
        -- ---------------------------------------------------------------------

        WHEN PAYMENT_DATE IS NULL
            THEN 'Invalid or missing payment date'

        WHEN PAYMENT_DATE >
            TO_DATE(CONVERT_TIMEZONE('UTC', CURRENT_TIMESTAMP()))
            THEN 'Future payment date'

        WHEN PAYMENT_DATE < INVOICE_DATE
            THEN 'Payment made before invoice generation'


        -- ---------------------------------------------------------------------
        -- 4.5 PAYMENT AMOUNT VALIDATION
        -- ---------------------------------------------------------------------
        --
        -- Zero-valued payments are permitted.
        -- Negative amounts and invalid numeric formats
        -- are rejected.
        --
        -- Payment amounts are not required to equal the
        -- associated invoice amount.
        --
        -- Full invoice settlement reconciliation is outside
        -- the scope of this validation view.

        WHEN RAW_DATA:payment_amount IS NULL
            OR IS_NULL_VALUE(RAW_DATA:payment_amount)
            OR NULLIF(
                TRIM(RAW_DATA:payment_amount::VARCHAR), ''
            ) IS NULL
            THEN 'Missing payment amount'

        WHEN NOT REGEXP_LIKE(
                 TRIM(RAW_DATA:payment_amount::VARCHAR),
                 '[0-9]+([.][0-9]{1,2})?'
             )
            OR PAYMENT_AMOUNT IS NULL
            OR PAYMENT_AMOUNT < 0
            THEN 'Invalid payment amount'


        -- ---------------------------------------------------------------------
        -- 4.6 PAYMENT STATUS VALIDATION
        -- ---------------------------------------------------------------------

        WHEN IS_NULL_VALUE(RAW_DATA:payment_status)
            OR NULLIF(PAYMENT_STATUS, '') IS NULL
            THEN 'Missing payment status'

        WHEN PAYMENT_STATUS NOT IN ('SUCCESS', 'FAILED')
            THEN 'Invalid payment status'


        -- ---------------------------------------------------------------------
        -- 4.7 PAYMENT METHOD VALIDATION
        -- ---------------------------------------------------------------------
        --
        -- Validate that a payment method is provided.
        -- No fixed payment-method reference list is enforced.

        WHEN IS_NULL_VALUE(RAW_DATA:payment_method)
            OR NULLIF(PAYMENT_METHOD, '') IS NULL
            OR PAYMENT_METHOD = 'NULL'
            THEN 'Missing payment method'


        -- ---------------------------------------------------------------------
        -- 4.8 CONDITIONAL FAILURE REASON VALIDATION
        -- ---------------------------------------------------------------------
        --
        -- Failed attempts require a meaningful failure reason.
        -- Successful attempts must not contain a failure reason.

        WHEN PAYMENT_STATUS = 'FAILED'
            AND (
                NULLIF(TRIM(FAILURE_REASON), '') IS NULL
                OR LOWER(TRIM(FAILURE_REASON)) = 'null'
            )
            THEN 'Failed payment missing failure reason'

        WHEN PAYMENT_STATUS = 'SUCCESS'
            AND FAILURE_REASON IS NOT NULL
            THEN 'Successful payment has failure reason'


        -- ---------------------------------------------------------------------
        -- 4.9 CURRENCY VALIDATION
        -- ---------------------------------------------------------------------
        --
        -- Validate currency format and consistency with
        -- the associated invoice.

        WHEN IS_NULL_VALUE(RAW_DATA:currency)
            OR NULLIF(CURRENCY, '') IS NULL
            THEN 'Missing currency'

        WHEN NOT REGEXP_LIKE(CURRENCY, '[A-Z]{3}')
            THEN 'Invalid currency'

        WHEN CURRENCY <> INVOICE_CURRENCY
            THEN 'Payment and invoice currency mismatch'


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
FROM UTILS.VW_PAYMENTS_VALIDATED
GROUP BY VALIDATION_STATUS
ORDER BY RECORD_COUNT DESC;


-- -----------------------------------------------------------------------------
-- 5.2 VALID RECORDS AND DUPLICATE PROFILING
-- -----------------------------------------------------------------------------
--
-- Deduplicate using PAYMENT_ID rather than INVOICE_ID.
-- Multiple payment attempts for an invoice are legitimate.

SELECT
    COUNT(*) AS TOTAL_VALID_RECORDS,
    COUNT(DISTINCT PAYMENT_ID) AS UNIQUE_PAYMENTS,

    COUNT(*) - COUNT(DISTINCT PAYMENT_ID)
        AS DUPLICATE_COUNT

FROM UTILS.VW_PAYMENTS_VALIDATED
WHERE VALIDATION_STATUS = 'VALID';


-- -----------------------------------------------------------------------------
-- 5.3 INITIALIZATION SAFETY CHECK
-- -----------------------------------------------------------------------------
--
-- Both target tables should be empty before loading.
-- This diagnostic query does not automatically block execution.

SELECT
    'SILVER_PAYMENTS' AS TARGET_TABLE,
    COUNT(*) AS EXISTING_RECORDS
FROM SILVER.PAYMENTS

UNION ALL

SELECT
    'REJECTED_PAYMENTS',
    COUNT(*)
FROM AUDIT.REJECTED_PAYMENTS;


-- =============================================================================
-- SECTION 6: HISTORICAL SILVER LOAD
-- =============================================================================

-- Retain one valid record per PAYMENT_ID.
--
-- Deduplication priority:
--   1. Most recent ingestion scan timestamp.
--   2. Source filename.
--   3. File row number.
--
-- Different payment IDs associated with the same invoice
-- remain separate payment attempts.
--
-- WARNING:
-- Execute only during historical initialization against
-- an empty Silver payment table.


INSERT INTO SILVER.PAYMENTS
(
    PAYMENT_ID,
    INVOICE_ID,
    CUSTOMER_ID,
    PAYMENT_DATE,
    PAYMENT_AMOUNT,
    PAYMENT_STATUS,
    PAYMENT_METHOD,
    FAILURE_REASON,
    CURRENCY,
    SOURCE_FILE,
    SCAN_TIME
)

SELECT
    PAYMENT_ID,
    INVOICE_ID,
    CUSTOMER_ID,
    PAYMENT_DATE,
    PAYMENT_AMOUNT,
    PAYMENT_STATUS,
    PAYMENT_METHOD,
    FAILURE_REASON,
    CURRENCY,
    SOURCE_FILE,
    SCAN_TIME

FROM UTILS.VW_PAYMENTS_VALIDATED

WHERE VALIDATION_STATUS = 'VALID'

QUALIFY ROW_NUMBER() OVER (
    PARTITION BY PAYMENT_ID
    ORDER BY SCAN_TIME DESC,
             SOURCE_FILE DESC,
             FILE_ROW_NUMBER DESC
) = 1;


-- =============================================================================
-- SECTION 7: REJECTED-RECORD HANDLING
-- =============================================================================

-- Preserve complete JSON payloads for invalid records.
--
-- WARNING:
-- Execute only once during historical initialization.


INSERT INTO AUDIT.REJECTED_PAYMENTS
(
    RAW_DATA,
    SOURCE_FILE,
    FILE_ROW_NUMBER,
    SCAN_TIME,
    REJECTION_REASON
)

SELECT
    RAW_DATA,
    SOURCE_FILE,
    FILE_ROW_NUMBER,
    SCAN_TIME,
    VALIDATION_STATUS

FROM UTILS.VW_PAYMENTS_VALIDATED

WHERE VALIDATION_STATUS <> 'VALID';


-- =============================================================================
-- SECTION 8: POST-LOAD DATA QUALITY VALIDATION
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 8.1 PAYMENT BUSINESS-KEY UNIQUENESS
-- -----------------------------------------------------------------------------
--
-- Expected result: zero rows.

SELECT
    PAYMENT_ID,
    COUNT(*) AS RECORD_COUNT
FROM SILVER.PAYMENTS
GROUP BY PAYMENT_ID
HAVING COUNT(*) > 1;


-- -----------------------------------------------------------------------------
-- 8.2 INVOICE REFERENTIAL INTEGRITY
-- -----------------------------------------------------------------------------
--
-- Expected result: zero orphan payments.

SELECT
    COUNT(*) AS ORPHAN_INVOICE_COUNT
FROM SILVER.PAYMENTS p

LEFT JOIN SILVER.INVOICES i
    ON p.INVOICE_ID = i.INVOICE_ID

WHERE i.INVOICE_ID IS NULL;


-- -----------------------------------------------------------------------------
-- 8.3 CUSTOMER REFERENTIAL INTEGRITY
-- -----------------------------------------------------------------------------
--
-- Expected result: zero orphan payments.

SELECT
    COUNT(*) AS ORPHAN_CUSTOMER_COUNT
FROM SILVER.PAYMENTS p

LEFT JOIN SILVER.CUSTOMERS c
    ON p.CUSTOMER_ID = c.CUSTOMER_ID

WHERE c.CUSTOMER_ID IS NULL;


-- -----------------------------------------------------------------------------
-- 8.4 INVOICE OWNERSHIP CONSISTENCY
-- -----------------------------------------------------------------------------
--
-- Expected result: zero ownership mismatches.

SELECT
    COUNT(*) AS CUSTOMER_MISMATCH_COUNT
FROM SILVER.PAYMENTS p

INNER JOIN SILVER.INVOICES i
    ON p.INVOICE_ID = i.INVOICE_ID

WHERE p.CUSTOMER_ID IS DISTINCT FROM i.CUSTOMER_ID;


-- -----------------------------------------------------------------------------
-- 8.5 PAYMENT ATTRIBUTE VALIDATION
-- -----------------------------------------------------------------------------
--
-- Expected result: zero invalid payment records.

SELECT
    COUNT(*) AS INVALID_PAYMENT_COUNT
FROM SILVER.PAYMENTS

WHERE PAYMENT_ID IS NULL
   OR PAYMENT_ID <= 0
   OR INVOICE_ID IS NULL
   OR INVOICE_ID <= 0
   OR CUSTOMER_ID IS NULL
   OR CUSTOMER_ID <= 0

   OR PAYMENT_DATE IS NULL

   OR PAYMENT_DATE >
       TO_DATE(CONVERT_TIMEZONE('UTC', CURRENT_TIMESTAMP()))

   OR PAYMENT_AMOUNT IS NULL
   OR PAYMENT_AMOUNT < 0

   OR PAYMENT_STATUS IS NULL
   OR PAYMENT_STATUS NOT IN ('SUCCESS', 'FAILED')

   OR NULLIF(TRIM(PAYMENT_METHOD), '') IS NULL
   OR UPPER(TRIM(PAYMENT_METHOD)) = 'NULL'

   OR CURRENCY IS NULL
   OR NOT REGEXP_LIKE(CURRENCY, '[A-Z]{3}');


-- -----------------------------------------------------------------------------
-- 8.6 PAYMENT DATE CONSISTENCY
-- -----------------------------------------------------------------------------
--
-- Expected result: zero payments preceding invoice generation.

SELECT
    COUNT(*) AS INVALID_PAYMENT_DATE_COUNT
FROM SILVER.PAYMENTS p

INNER JOIN SILVER.INVOICES i
    ON p.INVOICE_ID = i.INVOICE_ID

WHERE p.PAYMENT_DATE < i.INVOICE_DATE;


-- -----------------------------------------------------------------------------
-- 8.7 FAILURE REASON CONSISTENCY
-- -----------------------------------------------------------------------------
--
-- Expected result: zero invalid payment records.

SELECT
    COUNT(*) AS INVALID_FAILURE_REASON_COUNT
FROM SILVER.PAYMENTS

WHERE (
    PAYMENT_STATUS = 'FAILED'
    AND (
        NULLIF(TRIM(FAILURE_REASON), '') IS NULL
        OR LOWER(TRIM(FAILURE_REASON)) = 'null'
    )
)

OR (
    PAYMENT_STATUS = 'SUCCESS'
    AND FAILURE_REASON IS NOT NULL
);


-- -----------------------------------------------------------------------------
-- 8.8 INVOICE CURRENCY CONSISTENCY
-- -----------------------------------------------------------------------------
--
-- Expected result: zero currency mismatches.

SELECT
    COUNT(*) AS CURRENCY_MISMATCH_COUNT
FROM SILVER.PAYMENTS p

INNER JOIN SILVER.INVOICES i
    ON p.INVOICE_ID = i.INVOICE_ID

WHERE p.CURRENCY IS DISTINCT FROM i.CURRENCY;


-- -----------------------------------------------------------------------------
-- 8.9 REJECTED-RECORD DISTRIBUTION
-- -----------------------------------------------------------------------------

SELECT
    REJECTION_REASON,
    COUNT(*) AS REJECTED_RECORD_COUNT
FROM AUDIT.REJECTED_PAYMENTS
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
--
-- This is record-count reconciliation, not financial
-- settlement reconciliation.


WITH BRONZE_COUNTS AS
(
    SELECT COUNT(*) AS BRONZE_COUNT
    FROM BRONZE.RAW_PAYMENTS
),

SILVER_COUNTS AS
(
    SELECT COUNT(*) AS SILVER_COUNT
    FROM SILVER.PAYMENTS
),

REJECTED_COUNTS AS
(
    SELECT COUNT(*) AS REJECTED_COUNT
    FROM AUDIT.REJECTED_PAYMENTS
),

DUPLICATE_COUNTS AS
(
    SELECT
        COUNT(*) - COUNT(DISTINCT PAYMENT_ID)
            AS DUPLICATE_COUNT
    FROM UTILS.VW_PAYMENTS_VALIDATED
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
--     'BRONZE.RAW_PAYMENTS',
--     'SILVER.PAYMENTS',
--     'AUDIT.REJECTED_PAYMENTS',
--     'UTILS.VW_PAYMENTS_VALIDATED',
--     'PAYMENT_ID'
-- );


-- =============================================================================
-- SECTION 11: PAYMENT PERFORMANCE PROFILING
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 11.1 PAYMENT ATTEMPT PERFORMANCE
-- -----------------------------------------------------------------------------
--
-- Success and failure rates are calculated at the
-- payment-attempt level, including legitimate retries.
--
-- Successful payment amounts are grouped by currency.
-- They do not represent recognized revenue or MRR.


SELECT
    CURRENCY,

    COUNT(*) AS TOTAL_PAYMENT_ATTEMPTS,

    COUNT(DISTINCT INVOICE_ID)
        AS DISTINCT_INVOICES,

    COUNT_IF(PAYMENT_STATUS = 'SUCCESS')
        AS SUCCESSFUL_PAYMENTS,

    COUNT_IF(PAYMENT_STATUS = 'FAILED')
        AS FAILED_PAYMENTS,

    ROUND(
        100.0 * COUNT_IF(PAYMENT_STATUS = 'SUCCESS')
        / NULLIF(COUNT(*), 0),
        2
    ) AS SUCCESS_RATE_PCT,

    ROUND(
        100.0 * COUNT_IF(PAYMENT_STATUS = 'FAILED')
        / NULLIF(COUNT(*), 0),
        2
    ) AS FAILURE_RATE_PCT,

    SUM(
        CASE
            WHEN PAYMENT_STATUS = 'SUCCESS'
                THEN PAYMENT_AMOUNT
            ELSE 0
        END
    ) AS SUCCESSFUL_PAYMENT_AMOUNT

FROM SILVER.PAYMENTS

GROUP BY CURRENCY

ORDER BY CURRENCY;


-- -----------------------------------------------------------------------------
-- 11.2 MULTIPLE PAYMENT ATTEMPTS
-- -----------------------------------------------------------------------------
--
-- Identify invoices associated with multiple payment attempts.
-- Multiple attempts may represent retries or other legitimate
-- payment activity.
--
-- This is not a duplicate-record check.


SELECT
    INVOICE_ID,

    COUNT(*) AS TOTAL_PAYMENT_ATTEMPTS,

    COALESCE(
        COUNT_IF(PAYMENT_STATUS = 'SUCCESS'), 0
    ) AS SUCCESSFUL_ATTEMPTS,

    COALESCE(
        COUNT_IF(PAYMENT_STATUS = 'FAILED'), 0
    ) AS FAILED_ATTEMPTS

FROM SILVER.PAYMENTS

GROUP BY INVOICE_ID

HAVING COUNT(*) > 1

ORDER BY TOTAL_PAYMENT_ATTEMPTS DESC, INVOICE_ID

LIMIT 20;


-- -----------------------------------------------------------------------------
-- 11.3 PAYMENT FAILURE REASON DISTRIBUTION
-- -----------------------------------------------------------------------------

SELECT
    FAILURE_REASON,
    COUNT(*) AS FAILED_PAYMENT_COUNT
FROM SILVER.PAYMENTS
WHERE PAYMENT_STATUS = 'FAILED'
GROUP BY FAILURE_REASON
ORDER BY FAILED_PAYMENT_COUNT DESC;


-- -----------------------------------------------------------------------------
-- 11.4 MONTHLY PAYMENT PERFORMANCE
-- -----------------------------------------------------------------------------
--
-- Monthly payment-attempt metrics.
-- Includes all available months, including partial months.
-- Production reporting applies its own reporting-period filters.


SELECT
    DATE_TRUNC('MONTH', PAYMENT_DATE)::DATE
        AS PAYMENT_MONTH,

    CURRENCY,

    COUNT(*) AS TOTAL_PAYMENT_ATTEMPTS,

    COALESCE(
        COUNT_IF(PAYMENT_STATUS = 'SUCCESS'), 0
    ) AS SUCCESSFUL_PAYMENTS,

    COALESCE(
        COUNT_IF(PAYMENT_STATUS = 'FAILED'), 0
    ) AS FAILED_PAYMENTS,

    ROUND(
        100.0 * COALESCE(
            COUNT_IF(PAYMENT_STATUS = 'SUCCESS'), 0
        ) / NULLIF(COUNT(*), 0),
        2
    ) AS SUCCESS_RATE_PCT,

    ROUND(
        100.0 * COALESCE(
            COUNT_IF(PAYMENT_STATUS = 'FAILED'), 0
        ) / NULLIF(COUNT(*), 0),
        2
    ) AS FAILURE_RATE_PCT

FROM SILVER.PAYMENTS

GROUP BY
    PAYMENT_MONTH,
    CURRENCY

ORDER BY
    PAYMENT_MONTH,
    CURRENCY;


-- =============================================================================
-- END OF SCRIPT
-- =============================================================================