-- =============================================================================
-- PROJECT     : SaaS Revenue & Customer Intelligence Platform
-- MODULE      : 02 - Bronze Layer
-- FILE        : bronze_streams.sql
--
-- PURPOSE     :
--   1. Configure Change Data Capture (CDC) for all seven source entities.
--   2. Track newly inserted records in Bronze tables.
--   3. Provide stream monitoring and diagnostic queries.
--   4. Prepare incremental data for downstream Silver processing.
--
-- PREREQUISITES:
--   - Complete environment_setup.sql.
--   - Complete historical Bronze ingestion.
--   - Initialize streams before loading incremental source files.
--
-- DESIGN PRINCIPLES:
--   - Bronze tables follow an append-oriented ingestion pattern.
--   - Source updates arrive as newly inserted versions.
--   - Append-only streams capture newly inserted Bronze records.
--   - Business-key deduplication and upserts occur in Silver.
--
-- IMPORTANT:
--   - Streams track changes using offsets; they are not independent
--     copies of the source tables.
--   - SELECT queries do not advance stream offsets.
--   - Committed DML transactions consuming streams advance their offsets.
--   - Rolled-back transactions preserve stream offsets.
--   - Monitor stream staleness and consume changes regularly.
--   - Do not recreate existing streams during routine processing.
--     Recreating a stream can reset its CDC position.
-- =============================================================================


-- =============================================================================
-- SECTION 1: SESSION CONFIGURATION
-- =============================================================================

USE ROLE ACCOUNTADMIN;
USE WAREHOUSE TRANSFORM_WH;
USE DATABASE SAAS_ANALYTICS_DB;
USE SCHEMA BRONZE;


-- =============================================================================
-- SECTION 2: APPEND-ONLY STREAM CONFIGURATION
-- =============================================================================

-- Streams are initialized after historical ingestion.
-- Existing historical records are not included as initial changes
-- because SHOW_INITIAL_ROWS is set to FALSE.
--
-- CREATE STREAM IF NOT EXISTS preserves existing streams
-- and their current offsets.


-- -----------------------------------------------------------------------------
-- 2.1 CUSTOMER STREAM
-- -----------------------------------------------------------------------------

CREATE STREAM IF NOT EXISTS BRONZE.STREAM_CUSTOMERS
    ON TABLE BRONZE.RAW_CUSTOMERS
    APPEND_ONLY = TRUE
    SHOW_INITIAL_ROWS = FALSE;


-- -----------------------------------------------------------------------------
-- 2.2 PLAN STREAM
-- -----------------------------------------------------------------------------

CREATE STREAM IF NOT EXISTS BRONZE.STREAM_PLANS
    ON TABLE BRONZE.RAW_PLANS
    APPEND_ONLY = TRUE
    SHOW_INITIAL_ROWS = FALSE;


-- -----------------------------------------------------------------------------
-- 2.3 SUBSCRIPTION STREAM
-- -----------------------------------------------------------------------------

CREATE STREAM IF NOT EXISTS BRONZE.STREAM_SUBSCRIPTIONS
    ON TABLE BRONZE.RAW_SUBSCRIPTIONS
    APPEND_ONLY = TRUE
    SHOW_INITIAL_ROWS = FALSE;


-- -----------------------------------------------------------------------------
-- 2.4 INVOICE STREAM
-- -----------------------------------------------------------------------------

CREATE STREAM IF NOT EXISTS BRONZE.STREAM_INVOICES
    ON TABLE BRONZE.RAW_INVOICES
    APPEND_ONLY = TRUE
    SHOW_INITIAL_ROWS = FALSE;


-- -----------------------------------------------------------------------------
-- 2.5 PAYMENT STREAM
-- -----------------------------------------------------------------------------

CREATE STREAM IF NOT EXISTS BRONZE.STREAM_PAYMENTS
    ON TABLE BRONZE.RAW_PAYMENTS
    APPEND_ONLY = TRUE
    SHOW_INITIAL_ROWS = FALSE;


-- -----------------------------------------------------------------------------
-- 2.6 PRODUCT USAGE STREAM
-- -----------------------------------------------------------------------------

CREATE STREAM IF NOT EXISTS BRONZE.STREAM_PRODUCT_USAGE
    ON TABLE BRONZE.RAW_PRODUCT_USAGE
    APPEND_ONLY = TRUE
    SHOW_INITIAL_ROWS = FALSE;


-- -----------------------------------------------------------------------------
-- 2.7 SUPPORT TICKET STREAM
-- -----------------------------------------------------------------------------

CREATE STREAM IF NOT EXISTS BRONZE.STREAM_SUPPORT_TICKETS
    ON TABLE BRONZE.RAW_SUPPORT_TICKETS
    APPEND_ONLY = TRUE
    SHOW_INITIAL_ROWS = FALSE;


-- =============================================================================
-- SECTION 3: STREAM INVENTORY AND HEALTH MONITORING
-- =============================================================================

-- Verify that all seven streams exist.
-- Review the source table, stream mode, STALE and STALE_AFTER
-- attributes in the returned inventory.

SHOW STREAMS LIKE 'STREAM_%'
    IN SCHEMA SAAS_ANALYTICS_DB.BRONZE;


-- Inspect the configuration of an individual stream.

DESC STREAM BRONZE.STREAM_CUSTOMERS;


-- =============================================================================
-- SECTION 4: PENDING CHANGE DETECTION
-- =============================================================================

-- SYSTEM$STREAM_HAS_DATA provides a lightweight indication
-- of whether a stream may contain pending changes.
--
-- Expected immediately after fresh stream initialization,
-- before incremental ingestion: FALSE for all seven streams.
--
-- A TRUE result does not guarantee that the stream contains
-- records; false positives are possible.


SELECT
    'CUSTOMERS' AS DATASET,
    SYSTEM$STREAM_HAS_DATA(
        'SAAS_ANALYTICS_DB.BRONZE.STREAM_CUSTOMERS'
    ) AS HAS_PENDING_CHANGES

UNION ALL

SELECT
    'PLANS',
    SYSTEM$STREAM_HAS_DATA(
        'SAAS_ANALYTICS_DB.BRONZE.STREAM_PLANS'
    )

UNION ALL

SELECT
    'SUBSCRIPTIONS',
    SYSTEM$STREAM_HAS_DATA(
        'SAAS_ANALYTICS_DB.BRONZE.STREAM_SUBSCRIPTIONS'
    )

UNION ALL

SELECT
    'INVOICES',
    SYSTEM$STREAM_HAS_DATA(
        'SAAS_ANALYTICS_DB.BRONZE.STREAM_INVOICES'
    )

UNION ALL

SELECT
    'PAYMENTS',
    SYSTEM$STREAM_HAS_DATA(
        'SAAS_ANALYTICS_DB.BRONZE.STREAM_PAYMENTS'
    )

UNION ALL

SELECT
    'PRODUCT_USAGE',
    SYSTEM$STREAM_HAS_DATA(
        'SAAS_ANALYTICS_DB.BRONZE.STREAM_PRODUCT_USAGE'
    )

UNION ALL

SELECT
    'SUPPORT_TICKETS',
    SYSTEM$STREAM_HAS_DATA(
        'SAAS_ANALYTICS_DB.BRONZE.STREAM_SUPPORT_TICKETS'
    );


-- =============================================================================
-- SECTION 5: PENDING RECORD COUNTS
-- =============================================================================

-- Count actual pending records across all seven streams.
-- These read-only queries do not consume stream records.
--
-- Unlike SYSTEM$STREAM_HAS_DATA, COUNT(*) queries inspect
-- the actual change records and require warehouse compute.


WITH STREAM_COUNTS AS
(
    SELECT
        'CUSTOMERS' AS DATASET,
        COUNT(*) AS PENDING_RECORDS
    FROM BRONZE.STREAM_CUSTOMERS

    UNION ALL

    SELECT 'PLANS', COUNT(*)
    FROM BRONZE.STREAM_PLANS

    UNION ALL

    SELECT 'SUBSCRIPTIONS', COUNT(*)
    FROM BRONZE.STREAM_SUBSCRIPTIONS

    UNION ALL

    SELECT 'INVOICES', COUNT(*)
    FROM BRONZE.STREAM_INVOICES

    UNION ALL

    SELECT 'PAYMENTS', COUNT(*)
    FROM BRONZE.STREAM_PAYMENTS

    UNION ALL

    SELECT 'PRODUCT_USAGE', COUNT(*)
    FROM BRONZE.STREAM_PRODUCT_USAGE

    UNION ALL

    SELECT 'SUPPORT_TICKETS', COUNT(*)
    FROM BRONZE.STREAM_SUPPORT_TICKETS
)

SELECT
    DATASET,
    PENDING_RECORDS
FROM STREAM_COUNTS

UNION ALL

SELECT
    'TOTAL',
    SUM(PENDING_RECORDS)
FROM STREAM_COUNTS;


-- =============================================================================
-- SECTION 6: CDC METADATA INSPECTION
-- =============================================================================

-- Inspect representative customer change records.
--
-- METADATA$ACTION   : Change operation.
-- METADATA$ISUPDATE : Whether the change represents an update.
-- METADATA$ROW_ID   : Snowflake-generated row identifier.
--
-- For this append-only ingestion design, captured records
-- are represented as INSERT operations.


SELECT
    CUSTOMER_ID,
    CUSTOMER_NAME,
    COUNTRY,
    SIGNUP_DATE,
    SOURCE_FILE,
    SCAN_TIME,
    METADATA$ACTION,
    METADATA$ISUPDATE,
    METADATA$ROW_ID
FROM BRONZE.STREAM_CUSTOMERS
LIMIT 10;


-- Summarize captured change operations.

SELECT
    METADATA$ACTION,
    METADATA$ISUPDATE,
    COUNT(*) AS RECORD_COUNT
FROM BRONZE.STREAM_CUSTOMERS
GROUP BY
    METADATA$ACTION,
    METADATA$ISUPDATE;


-- =============================================================================
-- SECTION 7: DOWNSTREAM PROCESSING NOTES
-- =============================================================================

-- Incremental processing workflow:
--
-- Azure landing files
--         |
--         v
-- COPY INTO Bronze tables
--         |
--         v
-- Append-only CDC streams
--         |
--         v
-- Transient staging tables
--         |
--         v
-- Validation and deduplication
--         |
--         +----> AUDIT rejected records
--         |
--         v
-- Silver MERGE / INSERT operations
--
-- Stream consumption is handled by transactional stored
-- procedures in the incremental processing module.
--
-- Do not consume streams manually during routine operation,
-- because downstream procedures depend on their pending records.


-- =============================================================================
-- END OF SCRIPT
-- =============================================================================