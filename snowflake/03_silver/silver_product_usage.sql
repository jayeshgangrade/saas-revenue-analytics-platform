-- =============================================================================
-- PROJECT     : SaaS Revenue & Customer Intelligence Platform
-- MODULE      : 03 - Silver Layer
-- FILE        : silver_product_usage.sql
--
-- PURPOSE     :
--   1. Create the typed product usage table.
--   2. Extract and standardize Parquet event attributes.
--   3. Normalize event timestamps to UTC.
--   4. Validate customer and subscription relationships.
--   5. Validate event timestamps and session attributes.
--   6. Deduplicate valid usage events.
--   7. Capture rejected records for auditing.
--   8. Reconcile historical source and target counts.
--
-- PREREQUISITES:
--   - Complete environment setup.
--   - Complete historical Bronze ingestion.
--   - Complete Silver customer initialization.
--   - Complete Silver subscription initialization.
--
-- DESIGN PRINCIPLES:
--   - Preserve complete source payloads for rejected records.
--   - Use safe data type conversions.
--   - Store event timestamps using a UTC convention.
--   - Preserve individual product usage events.
--   - Validate customer and subscription ownership.
--   - Retain ingestion metadata for traceability.
--
-- EXECUTION NOTES:
--   - This script initializes historical product usage.
--   - Execute historical INSERT statements only once against
--     empty Silver and corresponding audit tables.
--   - Do not rerun this script after switching to incremental
--     processing.
--   - Incremental setup redirects the validation view to
--     UTILS.STG_PRODUCT_USAGE.
--   - Subsequent event processing uses an insert-only MERGE.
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
-- SECTION 2: SILVER PRODUCT USAGE TABLE
-- =============================================================================

-- Store one record per product usage event.
--
-- Multiple events may reference the same customer
-- and subscription.
--
-- EVENT_TIMESTAMP is stored as TIMESTAMP_NTZ using
-- UTC as the project-wide storage convention.

CREATE TABLE IF NOT EXISTS SILVER.PRODUCT_USAGE
(
    EVENT_ID NUMBER(38,0) NOT NULL,
    CUSTOMER_ID NUMBER(38,0) NOT NULL,
    SUBSCRIPTION_ID NUMBER(38,0) NOT NULL,

    EVENT_TIMESTAMP TIMESTAMP_NTZ NOT NULL,
    EVENT_TYPE VARCHAR NOT NULL,

    SESSION_DURATION_SECONDS NUMBER(38,0) NOT NULL,
    DEVICE_TYPE VARCHAR NOT NULL,

    -- Ingestion and processing metadata.
    SOURCE_FILE VARCHAR,
    SCAN_TIME TIMESTAMP_LTZ,
    PROCESSED_AT TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP(),

    -- Informational business-key constraint.
    PRIMARY KEY (EVENT_ID),

    -- Informational parent-child relationships.
    FOREIGN KEY (CUSTOMER_ID)
        REFERENCES SILVER.CUSTOMERS(CUSTOMER_ID),

    FOREIGN KEY (SUBSCRIPTION_ID)
        REFERENCES SILVER.SUBSCRIPTIONS(SUBSCRIPTION_ID)
);


-- =============================================================================
-- SECTION 3: REJECTED PRODUCT USAGE TABLE
-- =============================================================================

-- Preserve complete source payloads, ingestion metadata
-- and rejection reasons for investigation and recovery.

CREATE TABLE IF NOT EXISTS AUDIT.REJECTED_PRODUCT_USAGE
(
    RAW_DATA VARIANT,

    SOURCE_FILE VARCHAR,
    FILE_ROW_NUMBER NUMBER,
    SCAN_TIME TIMESTAMP_LTZ,

    REJECTION_REASON VARCHAR,
    REJECTED_AT TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP()
);


-- =============================================================================
-- SECTION 4: PRODUCT USAGE VALIDATION VIEW
-- =============================================================================

-- Validation is performed in three logical stages:
--
--   CLEANED_DATA:
--       Extract Parquet attributes, normalize timestamps
--       and perform safe data type conversions.
--
--   ENRICHED_DATA:
--       Retrieve customer and subscription attributes
--       required for cross-table validation.
--
--   FINAL SELECT:
--       Apply business validation rules and assign
--       the first applicable rejection reason.
--
-- Historical processing reads directly from Bronze.
-- Incremental setup later redirects the source to
-- UTILS.STG_PRODUCT_USAGE.


CREATE OR REPLACE VIEW UTILS.VW_PRODUCT_USAGE_VALIDATED AS

WITH CLEANED_DATA AS
(
    SELECT
        -- Preserve the complete original source payload.
        RAW_DATA,

        -- Business-key conversion.
        TRY_TO_NUMBER(RAW_DATA:event_id::VARCHAR)
            AS EVENT_ID,

        TRY_TO_NUMBER(RAW_DATA:customer_id::VARCHAR)
            AS CUSTOMER_ID,

        TRY_TO_NUMBER(RAW_DATA:subscription_id::VARCHAR)
            AS SUBSCRIPTION_ID,

        -- Normalize explicitly offset-bearing timestamps
        -- to UTC before storing them as TIMESTAMP_NTZ.
        --
        -- Timestamps without explicit offsets are assumed
        -- to already represent UTC.

        CASE
            WHEN REGEXP_LIKE(
                TRIM(RAW_DATA:event_timestamp::VARCHAR),
                '.*([Zz]|[+-][0-9]{2}:?[0-9]{2})$'
            )
            THEN CONVERT_TIMEZONE(
                'UTC',
                TRY_TO_TIMESTAMP_TZ(
                    TRIM(RAW_DATA:event_timestamp::VARCHAR)
                )
            )::TIMESTAMP_NTZ

            ELSE TRY_TO_TIMESTAMP_NTZ(
                TRIM(RAW_DATA:event_timestamp::VARCHAR)
            )

        END AS EVENT_TIMESTAMP,

        -- Standardize event attributes.
        UPPER(TRIM(RAW_DATA:event_type::VARCHAR))
            AS EVENT_TYPE,

        TRY_TO_NUMBER(
            RAW_DATA:session_duration_seconds::VARCHAR
        ) AS SESSION_DURATION_SECONDS,

        UPPER(TRIM(RAW_DATA:device_type::VARCHAR))
            AS DEVICE_TYPE,

        -- Source metadata.
        SOURCE_FILE,
        FILE_ROW_NUMBER,
        SCAN_TIME

    FROM BRONZE.RAW_PRODUCT_USAGE
),

ENRICHED_DATA AS
(
    SELECT
        u.*,

        -- Customer relationship and signup date.
        c.CUSTOMER_ID AS MATCHED_CUSTOMER_ID,
        c.SIGNUP_DATE AS CUSTOMER_SIGNUP_DATE,

        -- Subscription relationship and lifecycle.
        s.SUBSCRIPTION_ID AS MATCHED_SUBSCRIPTION_ID,
        s.CUSTOMER_ID AS SUBSCRIPTION_CUSTOMER_ID,
        s.START_DATE AS SUBSCRIPTION_START_DATE,

        s.CANCELLATION_DATE
            AS SUBSCRIPTION_CANCELLATION_DATE

    FROM CLEANED_DATA u

    LEFT JOIN SILVER.CUSTOMERS c
        ON u.CUSTOMER_ID = c.CUSTOMER_ID

    LEFT JOIN SILVER.SUBSCRIPTIONS s
        ON u.SUBSCRIPTION_ID = s.SUBSCRIPTION_ID
)

SELECT
    *,

    CASE

        -- ---------------------------------------------------------------------
        -- 4.1 EVENT ID VALIDATION
        -- ---------------------------------------------------------------------

        WHEN RAW_DATA:event_id IS NULL
            OR IS_NULL_VALUE(RAW_DATA:event_id)
            THEN 'Missing event ID'

        WHEN NOT REGEXP_LIKE(
                 TRIM(RAW_DATA:event_id::VARCHAR),
                 '[0-9]+'
             )
            OR EVENT_ID IS NULL
            OR EVENT_ID <= 0
            THEN 'Invalid event ID'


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
        -- 4.3 SUBSCRIPTION ID AND OWNERSHIP VALIDATION
        -- ---------------------------------------------------------------------

        WHEN RAW_DATA:subscription_id IS NULL
            OR IS_NULL_VALUE(RAW_DATA:subscription_id)
            THEN 'Missing subscription ID'

        WHEN NOT REGEXP_LIKE(
                 TRIM(RAW_DATA:subscription_id::VARCHAR),
                 '[0-9]+'
             )
            OR SUBSCRIPTION_ID IS NULL
            OR SUBSCRIPTION_ID <= 0
            THEN 'Invalid subscription ID'

        WHEN MATCHED_SUBSCRIPTION_ID IS NULL
            THEN 'Subscription does not exist'

        WHEN CUSTOMER_ID <> SUBSCRIPTION_CUSTOMER_ID
            THEN 'Customer does not own subscription'


        -- ---------------------------------------------------------------------
        -- 4.4 EVENT TIMESTAMP VALIDATION
        -- ---------------------------------------------------------------------
        --
        -- Event timestamps are compared against the
        -- current UTC timestamp.
        --
        -- Customer signup and subscription lifecycle
        -- attributes are stored at date-level granularity.
        --
        -- Events on the cancellation date are permitted
        -- because the exact cancellation time is unavailable.

        WHEN EVENT_TIMESTAMP IS NULL
            THEN 'Invalid or missing event timestamp'

        WHEN EVENT_TIMESTAMP >
            CONVERT_TIMEZONE(
                'UTC', CURRENT_TIMESTAMP()
            )::TIMESTAMP_NTZ
            THEN 'Future event timestamp'

        WHEN EVENT_TIMESTAMP::DATE < CUSTOMER_SIGNUP_DATE
            THEN 'Event before customer signup'

        WHEN EVENT_TIMESTAMP::DATE < SUBSCRIPTION_START_DATE
            THEN 'Event before subscription start'

        WHEN SUBSCRIPTION_CANCELLATION_DATE IS NOT NULL
            AND EVENT_TIMESTAMP::DATE >
                SUBSCRIPTION_CANCELLATION_DATE
            THEN 'Event after subscription cancellation'


        -- ---------------------------------------------------------------------
        -- 4.5 EVENT TYPE VALIDATION
        -- ---------------------------------------------------------------------
        --
        -- Require a meaningful event type.
        -- No fixed event-type reference list is enforced.

        WHEN IS_NULL_VALUE(RAW_DATA:event_type)
            OR NULLIF(EVENT_TYPE, '') IS NULL
            OR EVENT_TYPE = 'NULL'
            THEN 'Missing event type'


        -- ---------------------------------------------------------------------
        -- 4.6 SESSION DURATION VALIDATION
        -- ---------------------------------------------------------------------
        --
        -- Session duration must be a non-negative integer.
        -- Zero-duration events are permitted.
        -- No maximum duration threshold is enforced.

        WHEN RAW_DATA:session_duration_seconds IS NULL
            OR IS_NULL_VALUE(RAW_DATA:session_duration_seconds)
            THEN 'Missing session duration'

        WHEN NOT REGEXP_LIKE(
                 TRIM(
                     RAW_DATA:session_duration_seconds::VARCHAR
                 ),
                 '[0-9]+'
             )
            OR SESSION_DURATION_SECONDS IS NULL
            OR SESSION_DURATION_SECONDS < 0
            THEN 'Invalid session duration'


        -- ---------------------------------------------------------------------
        -- 4.7 DEVICE TYPE VALIDATION
        -- ---------------------------------------------------------------------
        --
        -- Require a meaningful device type.
        -- No fixed device-type reference list is enforced.

        WHEN IS_NULL_VALUE(RAW_DATA:device_type)
            OR NULLIF(DEVICE_TYPE, '') IS NULL
            OR DEVICE_TYPE = 'NULL'
            THEN 'Missing device type'


        -- ---------------------------------------------------------------------
        -- 4.8 VALID RECORD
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
FROM UTILS.VW_PRODUCT_USAGE_VALIDATED
GROUP BY VALIDATION_STATUS
ORDER BY RECORD_COUNT DESC;


-- -----------------------------------------------------------------------------
-- 5.2 VALID RECORDS AND DUPLICATE PROFILING
-- -----------------------------------------------------------------------------
--
-- Multiple events belonging to the same customer or
-- subscription are legitimate.
--
-- Duplicate detection is performed using EVENT_ID.

SELECT
    COUNT(*) AS TOTAL_VALID_RECORDS,

    COUNT(DISTINCT EVENT_ID)
        AS UNIQUE_EVENTS,

    COUNT(*) - COUNT(DISTINCT EVENT_ID)
        AS DUPLICATE_COUNT

FROM UTILS.VW_PRODUCT_USAGE_VALIDATED
WHERE VALIDATION_STATUS = 'VALID';


-- -----------------------------------------------------------------------------
-- 5.3 INITIALIZATION SAFETY CHECK
-- -----------------------------------------------------------------------------
--
-- Both target tables should be empty before loading.
-- This diagnostic query does not automatically block execution.

SELECT
    'SILVER_PRODUCT_USAGE' AS TARGET_TABLE,
    COUNT(*) AS EXISTING_RECORDS
FROM SILVER.PRODUCT_USAGE

UNION ALL

SELECT
    'REJECTED_PRODUCT_USAGE',
    COUNT(*)
FROM AUDIT.REJECTED_PRODUCT_USAGE;


-- =============================================================================
-- SECTION 6: HISTORICAL SILVER LOAD
-- =============================================================================

-- Retain one valid record per EVENT_ID.
--
-- Deduplication priority:
--   1. Most recent ingestion scan timestamp.
--   2. Source filename.
--   3. File row number.
--
-- The source does not provide an event update timestamp.
-- Therefore, duplicate selection uses ingestion metadata.
--
-- WARNING:
-- Execute only during historical initialization against
-- an empty Silver product usage table.


INSERT INTO SILVER.PRODUCT_USAGE
(
    EVENT_ID,
    CUSTOMER_ID,
    SUBSCRIPTION_ID,
    EVENT_TIMESTAMP,
    EVENT_TYPE,
    SESSION_DURATION_SECONDS,
    DEVICE_TYPE,
    SOURCE_FILE,
    SCAN_TIME
)

SELECT
    EVENT_ID,
    CUSTOMER_ID,
    SUBSCRIPTION_ID,
    EVENT_TIMESTAMP,
    EVENT_TYPE,
    SESSION_DURATION_SECONDS,
    DEVICE_TYPE,
    SOURCE_FILE,
    SCAN_TIME

FROM UTILS.VW_PRODUCT_USAGE_VALIDATED

WHERE VALIDATION_STATUS = 'VALID'

QUALIFY ROW_NUMBER() OVER (
    PARTITION BY EVENT_ID
    ORDER BY SCAN_TIME DESC,
             SOURCE_FILE DESC,
             FILE_ROW_NUMBER DESC
) = 1;


-- =============================================================================
-- SECTION 7: REJECTED-RECORD HANDLING
-- =============================================================================

-- Preserve complete source payloads for invalid events.
--
-- WARNING:
-- Execute only once during historical initialization.


INSERT INTO AUDIT.REJECTED_PRODUCT_USAGE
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

FROM UTILS.VW_PRODUCT_USAGE_VALIDATED

WHERE VALIDATION_STATUS <> 'VALID';


-- =============================================================================
-- SECTION 8: POST-LOAD DATA QUALITY VALIDATION
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 8.1 EVENT BUSINESS-KEY UNIQUENESS
-- -----------------------------------------------------------------------------
--
-- Expected result: zero rows.

SELECT
    EVENT_ID,
    COUNT(*) AS RECORD_COUNT
FROM SILVER.PRODUCT_USAGE
GROUP BY EVENT_ID
HAVING COUNT(*) > 1;


-- -----------------------------------------------------------------------------
-- 8.2 CUSTOMER REFERENTIAL INTEGRITY
-- -----------------------------------------------------------------------------
--
-- Expected result: zero orphan events.

SELECT
    COUNT(*) AS ORPHAN_CUSTOMER_COUNT
FROM SILVER.PRODUCT_USAGE u

LEFT JOIN SILVER.CUSTOMERS c
    ON u.CUSTOMER_ID = c.CUSTOMER_ID

WHERE c.CUSTOMER_ID IS NULL;


-- -----------------------------------------------------------------------------
-- 8.3 SUBSCRIPTION REFERENTIAL INTEGRITY
-- -----------------------------------------------------------------------------
--
-- Expected result: zero orphan events.

SELECT
    COUNT(*) AS ORPHAN_SUBSCRIPTION_COUNT
FROM SILVER.PRODUCT_USAGE u

LEFT JOIN SILVER.SUBSCRIPTIONS s
    ON u.SUBSCRIPTION_ID = s.SUBSCRIPTION_ID

WHERE s.SUBSCRIPTION_ID IS NULL;


-- -----------------------------------------------------------------------------
-- 8.4 SUBSCRIPTION OWNERSHIP CONSISTENCY
-- -----------------------------------------------------------------------------
--
-- Expected result: zero ownership mismatches.

SELECT
    COUNT(*) AS CUSTOMER_MISMATCH_COUNT
FROM SILVER.PRODUCT_USAGE u

INNER JOIN SILVER.SUBSCRIPTIONS s
    ON u.SUBSCRIPTION_ID = s.SUBSCRIPTION_ID

WHERE u.CUSTOMER_ID IS DISTINCT FROM s.CUSTOMER_ID;


-- -----------------------------------------------------------------------------
-- 8.5 EVENT ATTRIBUTE VALIDATION
-- -----------------------------------------------------------------------------
--
-- Expected result: zero invalid events.

SELECT
    COUNT(*) AS INVALID_EVENT_COUNT
FROM SILVER.PRODUCT_USAGE

WHERE EVENT_ID IS NULL
   OR EVENT_ID <= 0

   OR CUSTOMER_ID IS NULL
   OR CUSTOMER_ID <= 0

   OR SUBSCRIPTION_ID IS NULL
   OR SUBSCRIPTION_ID <= 0

   OR EVENT_TIMESTAMP IS NULL

   OR EVENT_TIMESTAMP >
       CONVERT_TIMEZONE(
           'UTC', CURRENT_TIMESTAMP()
       )::TIMESTAMP_NTZ

   OR NULLIF(TRIM(EVENT_TYPE), '') IS NULL
   OR UPPER(TRIM(EVENT_TYPE)) = 'NULL'

   OR SESSION_DURATION_SECONDS IS NULL
   OR SESSION_DURATION_SECONDS < 0

   OR NULLIF(TRIM(DEVICE_TYPE), '') IS NULL
   OR UPPER(TRIM(DEVICE_TYPE)) = 'NULL';


-- -----------------------------------------------------------------------------
-- 8.6 CUSTOMER SIGNUP DATE CONSISTENCY
-- -----------------------------------------------------------------------------
--
-- Expected result: zero events before customer signup.

SELECT
    COUNT(*) AS INVALID_SIGNUP_DATE_COUNT
FROM SILVER.PRODUCT_USAGE u

INNER JOIN SILVER.CUSTOMERS c
    ON u.CUSTOMER_ID = c.CUSTOMER_ID

WHERE u.EVENT_TIMESTAMP::DATE < c.SIGNUP_DATE;


-- -----------------------------------------------------------------------------
-- 8.7 SUBSCRIPTION LIFECYCLE CONSISTENCY
-- -----------------------------------------------------------------------------
--
-- Expected result: zero invalid events during initialization.
--
-- This check uses the current subscription lifecycle
-- and date-level cancellation information.

SELECT
    COUNT(*) AS INVALID_LIFECYCLE_COUNT
FROM SILVER.PRODUCT_USAGE u

INNER JOIN SILVER.SUBSCRIPTIONS s
    ON u.SUBSCRIPTION_ID = s.SUBSCRIPTION_ID

WHERE u.EVENT_TIMESTAMP::DATE < s.START_DATE

   OR (
       s.CANCELLATION_DATE IS NOT NULL
       AND u.EVENT_TIMESTAMP::DATE > s.CANCELLATION_DATE
   );


-- -----------------------------------------------------------------------------
-- 8.8 REJECTED-RECORD DISTRIBUTION
-- -----------------------------------------------------------------------------

SELECT
    REJECTION_REASON,
    COUNT(*) AS REJECTED_RECORD_COUNT
FROM AUDIT.REJECTED_PRODUCT_USAGE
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
    FROM BRONZE.RAW_PRODUCT_USAGE
),

SILVER_COUNTS AS
(
    SELECT COUNT(*) AS SILVER_COUNT
    FROM SILVER.PRODUCT_USAGE
),

REJECTED_COUNTS AS
(
    SELECT COUNT(*) AS REJECTED_COUNT
    FROM AUDIT.REJECTED_PRODUCT_USAGE
),

DUPLICATE_COUNTS AS
(
    SELECT
        COUNT(*) - COUNT(DISTINCT EVENT_ID)
            AS DUPLICATE_COUNT
    FROM UTILS.VW_PRODUCT_USAGE_VALIDATED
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
--     'BRONZE.RAW_PRODUCT_USAGE',
--     'SILVER.PRODUCT_USAGE',
--     'AUDIT.REJECTED_PRODUCT_USAGE',
--     'UTILS.VW_PRODUCT_USAGE_VALIDATED',
--     'EVENT_ID'
-- );


-- =============================================================================
-- SECTION 11: PRODUCT USAGE PROFILING
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 11.1 OVERALL PRODUCT USAGE SUMMARY
-- -----------------------------------------------------------------------------
--
-- Active customers and subscriptions in this diagnostic
-- represent entities with observed usage events.
--
-- They do not necessarily represent currently active
-- paying customers or subscriptions.


SELECT
    COUNT(*) AS TOTAL_EVENTS,

    COUNT(DISTINCT CUSTOMER_ID)
        AS CUSTOMERS_WITH_EVENTS,

    COUNT(DISTINCT SUBSCRIPTION_ID)
        AS SUBSCRIPTIONS_WITH_EVENTS,

    ROUND(AVG(SESSION_DURATION_SECONDS), 2)
        AS AVG_EVENT_SESSION_DURATION_SECONDS,

    MIN(EVENT_TIMESTAMP)
        AS FIRST_EVENT_TIMESTAMP,

    MAX(EVENT_TIMESTAMP)
        AS LAST_EVENT_TIMESTAMP

FROM SILVER.PRODUCT_USAGE;


-- -----------------------------------------------------------------------------
-- 11.2 EVENT TYPE DISTRIBUTION
-- -----------------------------------------------------------------------------

SELECT
    EVENT_TYPE,

    COUNT(*) AS TOTAL_EVENTS,

    COUNT(DISTINCT CUSTOMER_ID)
        AS UNIQUE_CUSTOMERS,

    ROUND(AVG(SESSION_DURATION_SECONDS), 2)
        AS AVG_DURATION_SECONDS

FROM SILVER.PRODUCT_USAGE

GROUP BY EVENT_TYPE

ORDER BY TOTAL_EVENTS DESC;


-- -----------------------------------------------------------------------------
-- 11.3 DEVICE TYPE DISTRIBUTION
-- -----------------------------------------------------------------------------

SELECT
    DEVICE_TYPE,

    COUNT(*) AS TOTAL_EVENTS,

    COUNT(DISTINCT CUSTOMER_ID)
        AS UNIQUE_CUSTOMERS,

    ROUND(AVG(SESSION_DURATION_SECONDS), 2)
        AS AVG_DURATION_SECONDS

FROM SILVER.PRODUCT_USAGE

GROUP BY DEVICE_TYPE

ORDER BY TOTAL_EVENTS DESC;


-- -----------------------------------------------------------------------------
-- 11.4 MONTHLY PRODUCT USAGE
-- -----------------------------------------------------------------------------
--
-- Monthly usage metrics based on UTC event timestamps.
-- Includes all available months, including partial months.


SELECT
    DATE_TRUNC('MONTH', EVENT_TIMESTAMP)::DATE
        AS USAGE_MONTH,

    COUNT(*) AS TOTAL_EVENTS,

    COUNT(DISTINCT CUSTOMER_ID)
        AS CUSTOMERS_WITH_EVENTS,

    COUNT(DISTINCT SUBSCRIPTION_ID)
        AS SUBSCRIPTIONS_WITH_EVENTS,

    ROUND(AVG(SESSION_DURATION_SECONDS), 2)
        AS AVG_DURATION_SECONDS

FROM SILVER.PRODUCT_USAGE

GROUP BY USAGE_MONTH

ORDER BY USAGE_MONTH;


-- -----------------------------------------------------------------------------
-- 11.5 HOURLY EVENT DISTRIBUTION
-- -----------------------------------------------------------------------------
--
-- Hours are expressed in UTC rather than the customer's
-- local timezone.


SELECT
    DATE_PART('HOUR', EVENT_TIMESTAMP)
        AS EVENT_HOUR_UTC,

    COUNT(*) AS TOTAL_EVENTS

FROM SILVER.PRODUCT_USAGE

GROUP BY EVENT_HOUR_UTC

ORDER BY EVENT_HOUR_UTC;


-- =============================================================================
-- END OF SCRIPT
-- =============================================================================