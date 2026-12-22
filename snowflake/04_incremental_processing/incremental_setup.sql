-- =============================================================================
-- PROJECT     : SaaS Revenue & Customer Intelligence Platform
-- MODULE      : 04 - Incremental Processing
-- FILE        : incremental_setup.sql
--
-- PURPOSE:
--   1. Verify existing Bronze change-tracking streams.
--   2. Create transient staging tables for incremental processing.
--   3. Verify Bronze-to-staging schema consistency.
--   4. Inspect pending stream records.
--   5. Verify staging table readiness.
--
-- PREREQUISITES:
--   - environment_setup.sql
--   - bronze_ingestion.sql
--   - bronze_streams.sql
--   - All seven historical Silver initialization scripts.
--
-- DESIGN PRINCIPLES:
--   - Preserve existing stream offsets.
--   - Reuse Bronze table structures for staging.
--   - Avoid unnecessary duplication of infrastructure definitions.
--   - Keep incremental batches isolated from historical data.
--   - Support transactional processing and automated Tasks.
--
-- EXECUTION NOTES:
--   - Stream creation is centralized in bronze_streams.sql.
--   - CREATE TABLE IF NOT EXISTS preserves existing staging tables.
--   - Existing staging tables are not automatically synchronized
--     when Bronze table schemas change.
--   - Schema consistency checks are diagnostic, not enforcement.
--   - Do not run concurrent processing transactions for the
--     same dataset against its shared staging table.
--   - Do not manually clear staging tables during processing.
--   - Execute incremental_validation.sql after this script.
-- =============================================================================


-- =============================================================================
-- SECTION 1: SESSION CONFIGURATION
-- =============================================================================

USE ROLE ACCOUNTADMIN;
USE WAREHOUSE TRANSFORM_WH;
USE DATABASE SAAS_ANALYTICS_DB;
USE SCHEMA UTILS;


-- =============================================================================
-- SECTION 2: VERIFY BRONZE STREAM INFRASTRUCTURE
-- =============================================================================

-- All seven append-only streams are created in:
--
-- snowflake/02_bronze/bronze_streams.sql
--
-- Streams track unconsumed changes in their source tables.
--
-- Existing streams must not be replaced because replacing
-- a stream can reset its change-tracking position.
--
-- Expected streams:
--   STREAM_CUSTOMERS
--   STREAM_PLANS
--   STREAM_SUBSCRIPTIONS
--   STREAM_INVOICES
--   STREAM_PAYMENTS
--   STREAM_PRODUCT_USAGE
--   STREAM_SUPPORT_TICKETS


SHOW STREAMS IN SCHEMA BRONZE;


-- Verify that all expected streams exist and inspect
-- their source tables, modes and stale status.

WITH EXPECTED_STREAMS AS
(
    SELECT
        COLUMN1 AS STREAM_NAME,
        COLUMN2 AS EXPECTED_SOURCE_TABLE
    FROM VALUES
        ('STREAM_CUSTOMERS', 'RAW_CUSTOMERS'),
        ('STREAM_PLANS', 'RAW_PLANS'),
        ('STREAM_SUBSCRIPTIONS', 'RAW_SUBSCRIPTIONS'),
        ('STREAM_INVOICES', 'RAW_INVOICES'),
        ('STREAM_PAYMENTS', 'RAW_PAYMENTS'),
        ('STREAM_PRODUCT_USAGE', 'RAW_PRODUCT_USAGE'),
        ('STREAM_SUPPORT_TICKETS', 'RAW_SUPPORT_TICKETS')
)

SELECT
    e.STREAM_NAME,
    e.EXPECTED_SOURCE_TABLE,

    s."table_name" AS ACTUAL_SOURCE_TABLE,
    s."mode" AS STREAM_MODE,
    s."stale" AS IS_STALE,

    CASE
        WHEN s."name" IS NULL
            THEN 'MISSING'

        WHEN UPPER(s."table_name") NOT IN (
            e.EXPECTED_SOURCE_TABLE,
            'BRONZE.' || e.EXPECTED_SOURCE_TABLE,
            'SAAS_ANALYTICS_DB.BRONZE.'
                || e.EXPECTED_SOURCE_TABLE
        )
            THEN 'SOURCE_MISMATCH'

        WHEN UPPER(s."mode") <> 'APPEND_ONLY'
            THEN 'INVALID_STREAM_MODE'

        WHEN UPPER(s."stale"::VARCHAR) = 'TRUE'
            THEN 'STALE'

        ELSE 'READY'

    END AS STREAM_STATUS

FROM EXPECTED_STREAMS e

LEFT JOIN TABLE(RESULT_SCAN(LAST_QUERY_ID())) s
    ON UPPER(s."name") = e.STREAM_NAME

ORDER BY e.STREAM_NAME;


-- =============================================================================
-- SECTION 3: CREATE TRANSIENT STAGING TABLES
-- =============================================================================

-- Staging tables temporarily hold incremental records
-- being processed during a transaction.
--
-- LIKE copies the source table structure without its data.
--
-- Transient tables are used because:
--   1. Original source records are retained in Bronze.
--   2. Staging data does not require Fail-safe protection.
--   3. Tables must remain accessible across sessions.
--   4. Automated Tasks require persistent staging objects.
--
-- These are shared staging tables, not session-specific
-- temporary tables.
--
-- Processing procedures are responsible for clearing their
-- staging records before successful transaction completion.
--
-- IF NOT EXISTS prevents replacement of existing tables
-- but does not automatically repair schema differences.


-- -----------------------------------------------------------------------------
-- 3.1 CUSTOMER STAGING
-- -----------------------------------------------------------------------------

CREATE TRANSIENT TABLE IF NOT EXISTS UTILS.STG_CUSTOMERS
LIKE BRONZE.RAW_CUSTOMERS;


-- -----------------------------------------------------------------------------
-- 3.2 PLAN STAGING
-- -----------------------------------------------------------------------------

CREATE TRANSIENT TABLE IF NOT EXISTS UTILS.STG_PLANS
LIKE BRONZE.RAW_PLANS;


-- -----------------------------------------------------------------------------
-- 3.3 SUBSCRIPTION STAGING
-- -----------------------------------------------------------------------------

CREATE TRANSIENT TABLE IF NOT EXISTS UTILS.STG_SUBSCRIPTIONS
LIKE BRONZE.RAW_SUBSCRIPTIONS;


-- -----------------------------------------------------------------------------
-- 3.4 INVOICE STAGING
-- -----------------------------------------------------------------------------

CREATE TRANSIENT TABLE IF NOT EXISTS UTILS.STG_INVOICES
LIKE BRONZE.RAW_INVOICES;


-- -----------------------------------------------------------------------------
-- 3.5 PAYMENT STAGING
-- -----------------------------------------------------------------------------

CREATE TRANSIENT TABLE IF NOT EXISTS UTILS.STG_PAYMENTS
LIKE BRONZE.RAW_PAYMENTS;


-- -----------------------------------------------------------------------------
-- 3.6 PRODUCT USAGE STAGING
-- -----------------------------------------------------------------------------

CREATE TRANSIENT TABLE IF NOT EXISTS UTILS.STG_PRODUCT_USAGE
LIKE BRONZE.RAW_PRODUCT_USAGE;


-- -----------------------------------------------------------------------------
-- 3.7 SUPPORT TICKET STAGING
-- -----------------------------------------------------------------------------

CREATE TRANSIENT TABLE IF NOT EXISTS UTILS.STG_SUPPORT_TICKETS
LIKE BRONZE.RAW_SUPPORT_TICKETS;


-- =============================================================================
-- SECTION 4: STAGING INFRASTRUCTURE VERIFICATION
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 4.1 INSPECT STAGING TABLES
-- -----------------------------------------------------------------------------

SHOW TABLES LIKE 'STG_%' IN SCHEMA UTILS;


-- -----------------------------------------------------------------------------
-- 4.2 VERIFY EXPECTED STAGING TABLES
-- -----------------------------------------------------------------------------
--
-- Expected result:
-- Seven staging tables with READY status.


WITH EXPECTED_TABLES AS
(
    SELECT COLUMN1 AS TABLE_NAME
    FROM VALUES
        ('STG_CUSTOMERS'),
        ('STG_PLANS'),
        ('STG_SUBSCRIPTIONS'),
        ('STG_INVOICES'),
        ('STG_PAYMENTS'),
        ('STG_PRODUCT_USAGE'),
        ('STG_SUPPORT_TICKETS')
)

SELECT
    e.TABLE_NAME,

    t.TABLE_TYPE,
    t.IS_TRANSIENT,

    CASE
        WHEN t.TABLE_NAME IS NULL
            THEN 'MISSING'

        WHEN t.TABLE_TYPE <> 'BASE TABLE'
            THEN 'INVALID_TABLE_TYPE'

        WHEN t.IS_TRANSIENT <> 'YES'
            THEN 'NOT_TRANSIENT'

        ELSE 'READY'

    END AS TABLE_STATUS

FROM EXPECTED_TABLES e

LEFT JOIN INFORMATION_SCHEMA.TABLES t
    ON t.TABLE_CATALOG = 'SAAS_ANALYTICS_DB'
    AND t.TABLE_SCHEMA = 'UTILS'
    AND t.TABLE_NAME = e.TABLE_NAME

ORDER BY e.TABLE_NAME;


-- =============================================================================
-- SECTION 5: BRONZE-TO-STAGING SCHEMA CONSISTENCY
-- =============================================================================

-- Staging tables must match their corresponding Bronze
-- table structures.
--
-- Compare:
--   1. Column names.
--   2. Column positions.
--   3. Data types.
--   4. Character lengths.
--   5. Numeric precision and scale.
--   6. Timestamp precision.
--   7. Nullability.
--
-- Expected result: zero rows.
--
-- This is a structural diagnostic, not a complete
-- comparison of all table properties or constraints.
--
-- Investigate differences before incremental processing.
-- Do not automatically replace staging tables because
-- they may contain records requiring investigation.


WITH DATASETS AS
(
    SELECT COLUMN1 AS DATASET
    FROM VALUES
        ('CUSTOMERS'),
        ('PLANS'),
        ('SUBSCRIPTIONS'),
        ('INVOICES'),
        ('PAYMENTS'),
        ('PRODUCT_USAGE'),
        ('SUPPORT_TICKETS')
),

BRONZE_COLUMNS AS
(
    SELECT
        d.DATASET,

        c.COLUMN_NAME,
        c.ORDINAL_POSITION,
        c.DATA_TYPE,
        c.CHARACTER_MAXIMUM_LENGTH,
        c.NUMERIC_PRECISION,
        c.NUMERIC_SCALE,
        c.DATETIME_PRECISION,
        c.IS_NULLABLE

    FROM DATASETS d

    INNER JOIN INFORMATION_SCHEMA.COLUMNS c
        ON c.TABLE_CATALOG = 'SAAS_ANALYTICS_DB'
        AND c.TABLE_SCHEMA = 'BRONZE'
        AND c.TABLE_NAME = 'RAW_' || d.DATASET
),

STAGING_COLUMNS AS
(
    SELECT
        d.DATASET,

        c.COLUMN_NAME,
        c.ORDINAL_POSITION,
        c.DATA_TYPE,
        c.CHARACTER_MAXIMUM_LENGTH,
        c.NUMERIC_PRECISION,
        c.NUMERIC_SCALE,
        c.DATETIME_PRECISION,
        c.IS_NULLABLE

    FROM DATASETS d

    INNER JOIN INFORMATION_SCHEMA.COLUMNS c
        ON c.TABLE_CATALOG = 'SAAS_ANALYTICS_DB'
        AND c.TABLE_SCHEMA = 'UTILS'
        AND c.TABLE_NAME = 'STG_' || d.DATASET
)

SELECT
    COALESCE(b.DATASET, s.DATASET)
        AS DATASET,

    COALESCE(b.COLUMN_NAME, s.COLUMN_NAME)
        AS COLUMN_NAME,

    b.DATA_TYPE AS BRONZE_DATA_TYPE,
    s.DATA_TYPE AS STAGING_DATA_TYPE,

    b.ORDINAL_POSITION AS BRONZE_POSITION,
    s.ORDINAL_POSITION AS STAGING_POSITION,

    b.CHARACTER_MAXIMUM_LENGTH AS BRONZE_LENGTH,
    s.CHARACTER_MAXIMUM_LENGTH AS STAGING_LENGTH,

    b.NUMERIC_PRECISION AS BRONZE_PRECISION,
    s.NUMERIC_PRECISION AS STAGING_PRECISION,

    b.NUMERIC_SCALE AS BRONZE_SCALE,
    s.NUMERIC_SCALE AS STAGING_SCALE,

    b.DATETIME_PRECISION AS BRONZE_DATETIME_PRECISION,
    s.DATETIME_PRECISION AS STAGING_DATETIME_PRECISION,

    b.IS_NULLABLE AS BRONZE_NULLABLE,
    s.IS_NULLABLE AS STAGING_NULLABLE,

    CASE
        WHEN b.COLUMN_NAME IS NULL
            THEN 'EXTRA_STAGING_COLUMN'

        WHEN s.COLUMN_NAME IS NULL
            THEN 'MISSING_STAGING_COLUMN'

        ELSE 'COLUMN_DEFINITION_MISMATCH'

    END AS VALIDATION_STATUS

FROM BRONZE_COLUMNS b

FULL OUTER JOIN STAGING_COLUMNS s
    ON b.DATASET = s.DATASET
    AND b.COLUMN_NAME = s.COLUMN_NAME

WHERE b.COLUMN_NAME IS NULL
   OR s.COLUMN_NAME IS NULL

   OR b.ORDINAL_POSITION
       IS DISTINCT FROM s.ORDINAL_POSITION

   OR b.DATA_TYPE
       IS DISTINCT FROM s.DATA_TYPE

   OR b.CHARACTER_MAXIMUM_LENGTH
       IS DISTINCT FROM s.CHARACTER_MAXIMUM_LENGTH

   OR b.NUMERIC_PRECISION
       IS DISTINCT FROM s.NUMERIC_PRECISION

   OR b.NUMERIC_SCALE
       IS DISTINCT FROM s.NUMERIC_SCALE

   OR b.DATETIME_PRECISION
       IS DISTINCT FROM s.DATETIME_PRECISION

   OR b.IS_NULLABLE
       IS DISTINCT FROM s.IS_NULLABLE

ORDER BY
    DATASET,
    COLUMN_NAME;


-- =============================================================================
-- SECTION 6: STREAM RECORD COUNT VERIFICATION
-- =============================================================================

-- Inspect pending incremental records for each dataset.
--
-- SELECT operations do not consume stream records.
--
-- Zero records are expected immediately after stream
-- initialization if no new Bronze records have arrived.
--
-- Non-zero counts are normal when incremental records
-- are waiting to be processed.


WITH STREAM_COUNTS AS
(
    SELECT
        'CUSTOMERS' AS DATASET,
        COUNT(*) AS RECORD_COUNT
    FROM BRONZE.STREAM_CUSTOMERS

    UNION ALL

    SELECT
        'PLANS',
        COUNT(*)
    FROM BRONZE.STREAM_PLANS

    UNION ALL

    SELECT
        'SUBSCRIPTIONS',
        COUNT(*)
    FROM BRONZE.STREAM_SUBSCRIPTIONS

    UNION ALL

    SELECT
        'INVOICES',
        COUNT(*)
    FROM BRONZE.STREAM_INVOICES

    UNION ALL

    SELECT
        'PAYMENTS',
        COUNT(*)
    FROM BRONZE.STREAM_PAYMENTS

    UNION ALL

    SELECT
        'PRODUCT_USAGE',
        COUNT(*)
    FROM BRONZE.STREAM_PRODUCT_USAGE

    UNION ALL

    SELECT
        'SUPPORT_TICKETS',
        COUNT(*)
    FROM BRONZE.STREAM_SUPPORT_TICKETS
)

SELECT
    DATASET,

    RECORD_COUNT AS PENDING_RECORD_COUNT,

    CASE
        WHEN RECORD_COUNT = 0
            THEN 'NO_PENDING_RECORDS'

        ELSE 'PENDING_PROCESSING'

    END AS STREAM_STATUS

FROM STREAM_COUNTS

ORDER BY DATASET;


-- =============================================================================
-- SECTION 7: STAGING TABLE VERIFICATION
-- =============================================================================

-- All staging tables should be empty when the pipeline
-- is idle and no recovery operation is in progress.
--
-- Unexpected committed staging records may indicate
-- incomplete processing or manually staged recovery data.
--
-- Investigate non-empty staging tables before starting
-- another processing transaction.
--
-- This diagnostic does not automatically delete records
-- or block subsequent execution.


WITH STAGING_COUNTS AS
(
    SELECT
        'CUSTOMERS' AS DATASET,
        COUNT(*) AS RECORD_COUNT
    FROM UTILS.STG_CUSTOMERS

    UNION ALL

    SELECT
        'PLANS',
        COUNT(*)
    FROM UTILS.STG_PLANS

    UNION ALL

    SELECT
        'SUBSCRIPTIONS',
        COUNT(*)
    FROM UTILS.STG_SUBSCRIPTIONS

    UNION ALL

    SELECT
        'INVOICES',
        COUNT(*)
    FROM UTILS.STG_INVOICES

    UNION ALL

    SELECT
        'PAYMENTS',
        COUNT(*)
    FROM UTILS.STG_PAYMENTS

    UNION ALL

    SELECT
        'PRODUCT_USAGE',
        COUNT(*)
    FROM UTILS.STG_PRODUCT_USAGE

    UNION ALL

    SELECT
        'SUPPORT_TICKETS',
        COUNT(*)
    FROM UTILS.STG_SUPPORT_TICKETS
)

SELECT
    DATASET,

    RECORD_COUNT AS STAGING_RECORD_COUNT,

    CASE
        WHEN RECORD_COUNT = 0
            THEN 'READY'

        ELSE 'REVIEW_REQUIRED'

    END AS STAGING_STATUS

FROM STAGING_COUNTS

ORDER BY DATASET;


-- =============================================================================
-- SECTION 8: NEXT IMPLEMENTATION STEP
-- =============================================================================

-- After verifying the incremental infrastructure,
-- execute:
--
-- snowflake/04_incremental_processing/incremental_validation.sql
--
-- That script redirects the seven existing validation views
-- from their historical Bronze sources to their corresponding
-- transient staging tables.
--
-- This setup script does not:
--   - Consume stream records.
--   - Modify validation views.
--   - Execute incremental processing procedures.
--   - Insert or update Silver records.
--   - Delete existing staging records.
--   - Create or execute automated Tasks.


-- =============================================================================
-- END OF SCRIPT
-- =============================================================================