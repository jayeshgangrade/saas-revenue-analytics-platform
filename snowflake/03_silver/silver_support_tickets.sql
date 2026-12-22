-- =============================================================================
-- PROJECT     : SaaS Revenue & Customer Intelligence Platform
-- MODULE      : 03 - Silver Layer
-- FILE        : silver_support_tickets.sql
--
-- PURPOSE:
--   1. Create the typed support ticket table.
--   2. Extract and standardize JSON ticket attributes.
--   3. Normalize ticket timestamps to UTC.
--   4. Validate customer relationships.
--   5. Validate ticket lifecycle and satisfaction scores.
--   6. Deduplicate valid ticket records.
--   7. Capture rejected records for auditing.
--   8. Reconcile historical source and target counts.
--   9. Review the completed Silver layer inventory.
--
-- PREREQUISITES:
--   - Complete environment setup.
--   - Complete historical Bronze ingestion.
--   - Complete Silver customer initialization.
--
-- DESIGN PRINCIPLES:
--   - Preserve complete JSON payloads for rejected records.
--   - Use safe data type conversions.
--   - Store timestamps using a UTC convention.
--   - Validate ticket lifecycle consistency.
--   - Maintain one current record per ticket.
--   - Retain ingestion metadata for traceability.
--
-- EXECUTION NOTES:
--   - This script initializes historical support tickets.
--   - Execute historical INSERT statements only once against
--     empty Silver and corresponding audit tables.
--   - Do not rerun after switching to incremental processing.
--   - Incremental setup redirects the validation view to
--     UTILS.STG_SUPPORT_TICKETS.
--   - Subsequent ticket updates use transactional MERGE.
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
-- SECTION 2: SILVER SUPPORT TICKET TABLE
-- =============================================================================

-- Store one current record per support ticket.
--
-- Creation and resolution timestamps use TIMESTAMP_NTZ
-- with UTC as the project-wide storage convention.
--
-- Resolution timestamps and satisfaction scores are
-- nullable because unresolved tickets do not contain them.

CREATE TABLE IF NOT EXISTS SILVER.SUPPORT_TICKETS
(
    TICKET_ID NUMBER(38,0) NOT NULL,
    CUSTOMER_ID NUMBER(38,0) NOT NULL,

    CATEGORY VARCHAR NOT NULL,
    PRIORITY VARCHAR NOT NULL,
    TICKET_STATUS VARCHAR NOT NULL,

    CREATED_AT TIMESTAMP_NTZ NOT NULL,
    RESOLVED_AT TIMESTAMP_NTZ,
    SATISFACTION_SCORE NUMBER(38,0),

    -- Ingestion and processing metadata.
    SOURCE_FILE VARCHAR,
    SCAN_TIME TIMESTAMP_LTZ,
    PROCESSED_AT TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP(),

    -- Informational business-key constraint.
    PRIMARY KEY (TICKET_ID),

    -- Informational customer relationship.
    FOREIGN KEY (CUSTOMER_ID)
        REFERENCES SILVER.CUSTOMERS(CUSTOMER_ID)
);


-- =============================================================================
-- SECTION 3: REJECTED SUPPORT TICKET TABLE
-- =============================================================================

-- Preserve complete JSON payloads, ingestion metadata
-- and rejection reasons for investigation and recovery.

CREATE TABLE IF NOT EXISTS AUDIT.REJECTED_SUPPORT_TICKETS
(
    RAW_DATA VARIANT,

    SOURCE_FILE VARCHAR,
    FILE_ROW_NUMBER NUMBER,
    SCAN_TIME TIMESTAMP_LTZ,

    REJECTION_REASON VARCHAR,
    REJECTED_AT TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP()
);


-- =============================================================================
-- SECTION 4: SUPPORT TICKET VALIDATION VIEW
-- =============================================================================

-- Validation is performed in three logical stages:
--
--   CLEANED_DATA:
--       Extract JSON attributes, standardize values,
--       normalize timestamps and perform safe conversions.
--
--   ENRICHED_DATA:
--       Retrieve customer attributes required for
--       cross-table validation.
--
--   FINAL SELECT:
--       Apply business validation rules and assign
--       the first applicable rejection reason.
--
-- Historical processing reads directly from Bronze.
-- Incremental setup later redirects the source to
-- UTILS.STG_SUPPORT_TICKETS.


CREATE OR REPLACE VIEW UTILS.VW_SUPPORT_TICKETS_VALIDATED AS

WITH CLEANED_DATA AS
(
    SELECT
        -- Preserve the complete original JSON payload.
        RAW_DATA,

        -- Business-key conversion.
        TRY_TO_NUMBER(RAW_DATA:ticket_id::VARCHAR)
            AS TICKET_ID,

        TRY_TO_NUMBER(RAW_DATA:customer_id::VARCHAR)
            AS CUSTOMER_ID,

        -- Standardize ticket attributes.
        UPPER(TRIM(RAW_DATA:category::VARCHAR))
            AS CATEGORY,

        UPPER(TRIM(RAW_DATA:priority::VARCHAR))
            AS PRIORITY,

        UPPER(TRIM(RAW_DATA:ticket_status::VARCHAR))
            AS TICKET_STATUS,

        -- Normalize creation timestamps to UTC.
        --
        -- Timestamps without explicit offsets are assumed
        -- to already represent UTC.

        CASE
            WHEN REGEXP_LIKE(
                TRIM(RAW_DATA:created_at::VARCHAR),
                '.*([Zz]|[+-][0-9]{2}:?[0-9]{2})$'
            )
            THEN CONVERT_TIMEZONE(
                'UTC',
                TRY_TO_TIMESTAMP_TZ(
                    TRIM(RAW_DATA:created_at::VARCHAR)
                )
            )::TIMESTAMP_NTZ

            ELSE TRY_TO_TIMESTAMP_NTZ(
                TRIM(RAW_DATA:created_at::VARCHAR)
            )

        END AS CREATED_AT,

        -- Normalize resolution timestamps to UTC.
        --
        -- Missing attributes and JSON null values
        -- are represented as SQL NULL.

        CASE
            WHEN RAW_DATA:resolved_at IS NULL
                OR IS_NULL_VALUE(RAW_DATA:resolved_at)
                THEN NULL

            WHEN REGEXP_LIKE(
                TRIM(RAW_DATA:resolved_at::VARCHAR),
                '.*([Zz]|[+-][0-9]{2}:?[0-9]{2})$'
            )
            THEN CONVERT_TIMEZONE(
                'UTC',
                TRY_TO_TIMESTAMP_TZ(
                    TRIM(RAW_DATA:resolved_at::VARCHAR)
                )
            )::TIMESTAMP_NTZ

            ELSE TRY_TO_TIMESTAMP_NTZ(
                TRIM(RAW_DATA:resolved_at::VARCHAR)
            )

        END AS RESOLVED_AT,

        -- Optional customer satisfaction score.
        CASE
            WHEN RAW_DATA:satisfaction_score IS NULL
                OR IS_NULL_VALUE(RAW_DATA:satisfaction_score)
                THEN NULL

            ELSE TRY_TO_NUMBER(
                RAW_DATA:satisfaction_score::VARCHAR
            )

        END AS SATISFACTION_SCORE,

        -- Source metadata.
        SOURCE_FILE,
        FILE_ROW_NUMBER,
        SCAN_TIME

    FROM BRONZE.RAW_SUPPORT_TICKETS
),

ENRICHED_DATA AS
(
    SELECT
        t.*,

        -- Customer relationship and signup date.
        c.CUSTOMER_ID AS MATCHED_CUSTOMER_ID,
        c.SIGNUP_DATE AS CUSTOMER_SIGNUP_DATE

    FROM CLEANED_DATA t

    LEFT JOIN SILVER.CUSTOMERS c
        ON t.CUSTOMER_ID = c.CUSTOMER_ID
)

SELECT
    *,

    CASE

        -- ---------------------------------------------------------------------
        -- 4.1 TICKET ID VALIDATION
        -- ---------------------------------------------------------------------

        WHEN RAW_DATA:ticket_id IS NULL
            OR IS_NULL_VALUE(RAW_DATA:ticket_id)
            THEN 'Missing ticket ID'

        WHEN NOT REGEXP_LIKE(
                 TRIM(RAW_DATA:ticket_id::VARCHAR),
                 '[0-9]+'
             )
            OR TICKET_ID IS NULL
            OR TICKET_ID <= 0
            THEN 'Invalid ticket ID'


        -- ---------------------------------------------------------------------
        -- 4.2 CUSTOMER ID AND RELATIONSHIP VALIDATION
        -- ---------------------------------------------------------------------

        WHEN RAW_DATA:customer_id IS NULL
            OR IS_NULL_VALUE(RAW_DATA:customer_id)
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


        -- ---------------------------------------------------------------------
        -- 4.3 CATEGORY VALIDATION
        -- ---------------------------------------------------------------------
        --
        -- Require a meaningful category.
        -- No fixed category reference list is enforced.

        WHEN IS_NULL_VALUE(RAW_DATA:category)
            OR NULLIF(CATEGORY, '') IS NULL
            OR CATEGORY = 'NULL'
            THEN 'Missing category'


        -- ---------------------------------------------------------------------
        -- 4.4 PRIORITY VALIDATION
        -- ---------------------------------------------------------------------
        --
        -- Require a meaningful priority.
        -- No fixed priority reference list is enforced.

        WHEN IS_NULL_VALUE(RAW_DATA:priority)
            OR NULLIF(PRIORITY, '') IS NULL
            OR PRIORITY = 'NULL'
            THEN 'Missing priority'


        -- ---------------------------------------------------------------------
        -- 4.5 TICKET STATUS VALIDATION
        -- ---------------------------------------------------------------------

        WHEN IS_NULL_VALUE(RAW_DATA:ticket_status)
            OR NULLIF(TICKET_STATUS, '') IS NULL
            THEN 'Missing ticket status'

        WHEN TICKET_STATUS NOT IN (
            'OPEN', 'IN_PROGRESS', 'RESOLVED'
        )
            THEN 'Invalid ticket status'


        -- ---------------------------------------------------------------------
        -- 4.6 CREATION TIMESTAMP VALIDATION
        -- ---------------------------------------------------------------------

        WHEN CREATED_AT IS NULL
            THEN 'Invalid or missing creation timestamp'

        WHEN CREATED_AT >
            CONVERT_TIMEZONE(
                'UTC', CURRENT_TIMESTAMP()
            )::TIMESTAMP_NTZ
            THEN 'Future creation timestamp'

        WHEN CREATED_AT::DATE < CUSTOMER_SIGNUP_DATE
            THEN 'Ticket created before customer signup'


        -- ---------------------------------------------------------------------
        -- 4.7 RESOLUTION TIMESTAMP FORMAT VALIDATION
        -- ---------------------------------------------------------------------
        --
        -- Distinguish missing resolution timestamps
        -- from supplied but malformed timestamps.

        WHEN RAW_DATA:resolved_at IS NOT NULL
            AND NOT IS_NULL_VALUE(RAW_DATA:resolved_at)
            AND RESOLVED_AT IS NULL
            THEN 'Invalid resolution timestamp'


        -- ---------------------------------------------------------------------
        -- 4.8 TICKET LIFECYCLE VALIDATION
        -- ---------------------------------------------------------------------
        --
        -- Resolved tickets require a resolution timestamp.
        -- Open and in-progress tickets must not contain one.
        --
        -- Resolution cannot precede creation or occur
        -- in the future.

        WHEN TICKET_STATUS = 'RESOLVED'
            AND RESOLVED_AT IS NULL
            THEN 'Resolved ticket missing resolution timestamp'

        WHEN TICKET_STATUS IN ('OPEN', 'IN_PROGRESS')
            AND RESOLVED_AT IS NOT NULL
            THEN 'Unresolved ticket has resolution timestamp'

        WHEN RESOLVED_AT < CREATED_AT
            THEN 'Ticket resolved before creation'

        WHEN RESOLVED_AT >
            CONVERT_TIMEZONE(
                'UTC', CURRENT_TIMESTAMP()
            )::TIMESTAMP_NTZ
            THEN 'Future resolution timestamp'


        -- ---------------------------------------------------------------------
        -- 4.9 SATISFACTION SCORE VALIDATION
        -- ---------------------------------------------------------------------
        --
        -- Satisfaction scores must be integers from 1 to 5.
        --
        -- Resolved tickets may have no satisfaction score
        -- if customer feedback has not been provided.
        --
        -- Unresolved tickets must not contain a score.

        WHEN RAW_DATA:satisfaction_score IS NOT NULL
            AND NOT IS_NULL_VALUE(RAW_DATA:satisfaction_score)
            AND NOT REGEXP_LIKE(
                RAW_DATA:satisfaction_score::VARCHAR,
                '[1-5]'
            )
            THEN 'Invalid satisfaction score'

        WHEN TICKET_STATUS IN ('OPEN', 'IN_PROGRESS')
            AND SATISFACTION_SCORE IS NOT NULL
            THEN 'Unresolved ticket has satisfaction score'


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
FROM UTILS.VW_SUPPORT_TICKETS_VALIDATED
GROUP BY VALIDATION_STATUS
ORDER BY RECORD_COUNT DESC;


-- -----------------------------------------------------------------------------
-- 5.2 VALID RECORDS AND DUPLICATE PROFILING
-- -----------------------------------------------------------------------------

SELECT
    COUNT(*) AS TOTAL_VALID_RECORDS,

    COUNT(DISTINCT TICKET_ID)
        AS UNIQUE_TICKETS,

    COUNT(*) - COUNT(DISTINCT TICKET_ID)
        AS DUPLICATE_COUNT

FROM UTILS.VW_SUPPORT_TICKETS_VALIDATED
WHERE VALIDATION_STATUS = 'VALID';


-- -----------------------------------------------------------------------------
-- 5.3 INITIALIZATION SAFETY CHECK
-- -----------------------------------------------------------------------------
--
-- Both target tables should be empty before loading.
-- This diagnostic query does not automatically block execution.

SELECT
    'SILVER_SUPPORT_TICKETS' AS TARGET_TABLE,
    COUNT(*) AS EXISTING_RECORDS
FROM SILVER.SUPPORT_TICKETS

UNION ALL

SELECT
    'REJECTED_SUPPORT_TICKETS',
    COUNT(*)
FROM AUDIT.REJECTED_SUPPORT_TICKETS;


-- =============================================================================
-- SECTION 6: HISTORICAL SILVER LOAD
-- =============================================================================

-- Retain one valid record per TICKET_ID.
--
-- Historical deduplication priority:
--   1. Most recent ingestion scan timestamp.
--   2. Source filename.
--   3. File row number.
--
-- Subsequent ticket lifecycle updates are handled by
-- the incremental processing procedure.
--
-- WARNING:
-- Execute only during historical initialization against
-- an empty Silver support ticket table.


INSERT INTO SILVER.SUPPORT_TICKETS
(
    TICKET_ID,
    CUSTOMER_ID,
    CATEGORY,
    PRIORITY,
    TICKET_STATUS,
    CREATED_AT,
    RESOLVED_AT,
    SATISFACTION_SCORE,
    SOURCE_FILE,
    SCAN_TIME
)

SELECT
    TICKET_ID,
    CUSTOMER_ID,
    CATEGORY,
    PRIORITY,
    TICKET_STATUS,
    CREATED_AT,
    RESOLVED_AT,
    SATISFACTION_SCORE,
    SOURCE_FILE,
    SCAN_TIME

FROM UTILS.VW_SUPPORT_TICKETS_VALIDATED

WHERE VALIDATION_STATUS = 'VALID'

QUALIFY ROW_NUMBER() OVER (
    PARTITION BY TICKET_ID
    ORDER BY SCAN_TIME DESC,
             SOURCE_FILE DESC,
             FILE_ROW_NUMBER DESC
) = 1;


-- =============================================================================
-- SECTION 7: REJECTED-RECORD HANDLING
-- =============================================================================

-- Preserve complete JSON payloads for invalid tickets.
--
-- WARNING:
-- Execute only once during historical initialization.


INSERT INTO AUDIT.REJECTED_SUPPORT_TICKETS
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

FROM UTILS.VW_SUPPORT_TICKETS_VALIDATED

WHERE VALIDATION_STATUS <> 'VALID';


-- =============================================================================
-- SECTION 8: POST-LOAD DATA QUALITY VALIDATION
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 8.1 TICKET BUSINESS-KEY UNIQUENESS
-- -----------------------------------------------------------------------------
--
-- Expected result: zero rows.

SELECT
    TICKET_ID,
    COUNT(*) AS RECORD_COUNT
FROM SILVER.SUPPORT_TICKETS
GROUP BY TICKET_ID
HAVING COUNT(*) > 1;


-- -----------------------------------------------------------------------------
-- 8.2 CUSTOMER REFERENTIAL INTEGRITY
-- -----------------------------------------------------------------------------
--
-- Expected result: zero orphan tickets.

SELECT
    COUNT(*) AS ORPHAN_CUSTOMER_COUNT
FROM SILVER.SUPPORT_TICKETS t

LEFT JOIN SILVER.CUSTOMERS c
    ON t.CUSTOMER_ID = c.CUSTOMER_ID

WHERE c.CUSTOMER_ID IS NULL;


-- -----------------------------------------------------------------------------
-- 8.3 TICKET ATTRIBUTE VALIDATION
-- -----------------------------------------------------------------------------
--
-- Expected result: zero invalid tickets.

SELECT
    COUNT(*) AS INVALID_TICKET_COUNT
FROM SILVER.SUPPORT_TICKETS

WHERE TICKET_ID IS NULL
   OR TICKET_ID <= 0

   OR CUSTOMER_ID IS NULL
   OR CUSTOMER_ID <= 0

   OR NULLIF(TRIM(CATEGORY), '') IS NULL
   OR UPPER(TRIM(CATEGORY)) = 'NULL'

   OR NULLIF(TRIM(PRIORITY), '') IS NULL
   OR UPPER(TRIM(PRIORITY)) = 'NULL'

   OR TICKET_STATUS IS NULL
   OR TICKET_STATUS NOT IN (
       'OPEN', 'IN_PROGRESS', 'RESOLVED'
   )

   OR CREATED_AT IS NULL;


-- -----------------------------------------------------------------------------
-- 8.4 CUSTOMER SIGNUP DATE CONSISTENCY
-- -----------------------------------------------------------------------------
--
-- Expected result: zero tickets before customer signup.

SELECT
    COUNT(*) AS INVALID_SIGNUP_DATE_COUNT
FROM SILVER.SUPPORT_TICKETS t

INNER JOIN SILVER.CUSTOMERS c
    ON t.CUSTOMER_ID = c.CUSTOMER_ID

WHERE t.CREATED_AT::DATE < c.SIGNUP_DATE;


-- -----------------------------------------------------------------------------
-- 8.5 TICKET TIMESTAMP CONSISTENCY
-- -----------------------------------------------------------------------------
--
-- Expected result: zero invalid timestamps.

SELECT
    COUNT(*) AS INVALID_TIMESTAMP_COUNT
FROM SILVER.SUPPORT_TICKETS

WHERE CREATED_AT >
    CONVERT_TIMEZONE(
        'UTC', CURRENT_TIMESTAMP()
    )::TIMESTAMP_NTZ

   OR RESOLVED_AT >
       CONVERT_TIMEZONE(
           'UTC', CURRENT_TIMESTAMP()
       )::TIMESTAMP_NTZ

   OR RESOLVED_AT < CREATED_AT;


-- -----------------------------------------------------------------------------
-- 8.6 TICKET LIFECYCLE CONSISTENCY
-- -----------------------------------------------------------------------------
--
-- Expected result: zero invalid ticket states.

SELECT
    COUNT(*) AS INVALID_LIFECYCLE_COUNT
FROM SILVER.SUPPORT_TICKETS

WHERE (
    TICKET_STATUS = 'RESOLVED'
    AND RESOLVED_AT IS NULL
)

OR (
    TICKET_STATUS IN ('OPEN', 'IN_PROGRESS')
    AND RESOLVED_AT IS NOT NULL
);


-- -----------------------------------------------------------------------------
-- 8.7 SATISFACTION SCORE CONSISTENCY
-- -----------------------------------------------------------------------------
--
-- Expected result: zero invalid satisfaction scores.

SELECT
    COUNT(*) AS INVALID_SATISFACTION_COUNT
FROM SILVER.SUPPORT_TICKETS

WHERE SATISFACTION_SCORE NOT BETWEEN 1 AND 5

   OR (
       TICKET_STATUS IN ('OPEN', 'IN_PROGRESS')
       AND SATISFACTION_SCORE IS NOT NULL
   );


-- -----------------------------------------------------------------------------
-- 8.8 REJECTED-RECORD DISTRIBUTION
-- -----------------------------------------------------------------------------

SELECT
    REJECTION_REASON,
    COUNT(*) AS REJECTED_RECORD_COUNT
FROM AUDIT.REJECTED_SUPPORT_TICKETS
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
    FROM BRONZE.RAW_SUPPORT_TICKETS
),

SILVER_COUNTS AS
(
    SELECT COUNT(*) AS SILVER_COUNT
    FROM SILVER.SUPPORT_TICKETS
),

REJECTED_COUNTS AS
(
    SELECT COUNT(*) AS REJECTED_COUNT
    FROM AUDIT.REJECTED_SUPPORT_TICKETS
),

DUPLICATE_COUNTS AS
(
    SELECT
        COUNT(*) - COUNT(DISTINCT TICKET_ID)
            AS DUPLICATE_COUNT
    FROM UTILS.VW_SUPPORT_TICKETS_VALIDATED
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
--     'BRONZE.RAW_SUPPORT_TICKETS',
--     'SILVER.SUPPORT_TICKETS',
--     'AUDIT.REJECTED_SUPPORT_TICKETS',
--     'UTILS.VW_SUPPORT_TICKETS_VALIDATED',
--     'TICKET_ID'
-- );


-- =============================================================================
-- SECTION 11: SUPPORT TICKET PROFILING
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 11.1 OVERALL SUPPORT TICKET SUMMARY
-- -----------------------------------------------------------------------------
--
-- Resolution rate represents the proportion of tickets
-- currently marked as resolved.
--
-- Average satisfaction includes only submitted scores.

SELECT
    COUNT(*) AS TOTAL_TICKETS,

    COUNT(DISTINCT CUSTOMER_ID)
        AS CUSTOMERS_WITH_TICKETS,

    COALESCE(
        COUNT_IF(TICKET_STATUS = 'OPEN'), 0
    ) AS OPEN_TICKETS,

    COALESCE(
        COUNT_IF(TICKET_STATUS = 'IN_PROGRESS'), 0
    ) AS IN_PROGRESS_TICKETS,

    COALESCE(
        COUNT_IF(TICKET_STATUS = 'RESOLVED'), 0
    ) AS RESOLVED_TICKETS,

    ROUND(
        100.0 * COALESCE(
            COUNT_IF(TICKET_STATUS = 'RESOLVED'), 0
        ) / NULLIF(COUNT(*), 0),
        2
    ) AS RESOLUTION_RATE_PCT,

    COUNT(SATISFACTION_SCORE)
        AS TICKETS_WITH_FEEDBACK,

    ROUND(AVG(SATISFACTION_SCORE), 2)
        AS AVG_SATISFACTION_SCORE

FROM SILVER.SUPPORT_TICKETS;


-- -----------------------------------------------------------------------------
-- 11.2 TICKET CATEGORY AND STATUS DISTRIBUTION
-- -----------------------------------------------------------------------------

SELECT
    CATEGORY,
    TICKET_STATUS,
    COUNT(*) AS TOTAL_TICKETS

FROM SILVER.SUPPORT_TICKETS

GROUP BY
    CATEGORY,
    TICKET_STATUS

ORDER BY
    CATEGORY,
    TOTAL_TICKETS DESC;


-- -----------------------------------------------------------------------------
-- 11.3 TICKET PRIORITY DISTRIBUTION
-- -----------------------------------------------------------------------------

SELECT
    PRIORITY,

    COUNT(*) AS TOTAL_TICKETS,

    COALESCE(
        COUNT_IF(TICKET_STATUS = 'RESOLVED'), 0
    ) AS RESOLVED_TICKETS,

    COALESCE(
        COUNT_IF(
            TICKET_STATUS IN ('OPEN', 'IN_PROGRESS')
        ), 0
    ) AS UNRESOLVED_TICKETS

FROM SILVER.SUPPORT_TICKETS

GROUP BY PRIORITY

ORDER BY TOTAL_TICKETS DESC;


-- -----------------------------------------------------------------------------
-- 11.4 RESOLUTION TIME ANALYSIS
-- -----------------------------------------------------------------------------
--
-- Calculate elapsed resolution time in hours.
-- Only resolved tickets are included.
--
-- This measures elapsed time, not business working hours
-- or SLA compliance.

SELECT
    CATEGORY,
    PRIORITY,

    COUNT(*) AS RESOLVED_TICKETS,

    ROUND(
        AVG(
            DATEDIFF(
                'SECOND',
                CREATED_AT,
                RESOLVED_AT
            )
        ) / 3600.0,
        2
    ) AS AVG_RESOLUTION_HOURS

FROM SILVER.SUPPORT_TICKETS

WHERE TICKET_STATUS = 'RESOLVED'
  AND RESOLVED_AT IS NOT NULL

GROUP BY
    CATEGORY,
    PRIORITY

ORDER BY AVG_RESOLUTION_HOURS DESC;


-- -----------------------------------------------------------------------------
-- 11.5 CUSTOMER SATISFACTION DISTRIBUTION
-- -----------------------------------------------------------------------------
--
-- Include only tickets with submitted feedback.

SELECT
    SATISFACTION_SCORE,

    COUNT(*) AS FEEDBACK_COUNT

FROM SILVER.SUPPORT_TICKETS

WHERE TICKET_STATUS = 'RESOLVED'
  AND SATISFACTION_SCORE IS NOT NULL

GROUP BY SATISFACTION_SCORE

ORDER BY SATISFACTION_SCORE;


-- =============================================================================
-- SECTION 12: FINAL SILVER LAYER INVENTORY
-- =============================================================================

-- Execute after all seven historical Silver tables
-- have been initialized.
--
-- These counts represent the current contents of Silver.
-- Counts will change after incremental processing.


WITH SILVER_INVENTORY AS
(
    SELECT
        'CUSTOMERS' AS TABLE_NAME,
        COUNT(*) AS RECORD_COUNT
    FROM SILVER.CUSTOMERS

    UNION ALL

    SELECT
        'PLANS',
        COUNT(*)
    FROM SILVER.PLANS

    UNION ALL

    SELECT
        'SUBSCRIPTIONS',
        COUNT(*)
    FROM SILVER.SUBSCRIPTIONS

    UNION ALL

    SELECT
        'INVOICES',
        COUNT(*)
    FROM SILVER.INVOICES

    UNION ALL

    SELECT
        'PAYMENTS',
        COUNT(*)
    FROM SILVER.PAYMENTS

    UNION ALL

    SELECT
        'PRODUCT_USAGE',
        COUNT(*)
    FROM SILVER.PRODUCT_USAGE

    UNION ALL

    SELECT
        'SUPPORT_TICKETS',
        COUNT(*)
    FROM SILVER.SUPPORT_TICKETS
)

SELECT
    TABLE_NAME,
    RECORD_COUNT
FROM SILVER_INVENTORY

UNION ALL

SELECT
    'TOTAL',
    SUM(RECORD_COUNT)
FROM SILVER_INVENTORY

ORDER BY
    CASE WHEN TABLE_NAME = 'TOTAL' THEN 1 ELSE 0 END,
    TABLE_NAME;


-- =============================================================================
-- END OF SCRIPT
-- =============================================================================