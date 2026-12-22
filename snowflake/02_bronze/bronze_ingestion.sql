-- =============================================================================
-- PROJECT     : SaaS Revenue & Customer Intelligence Platform
-- MODULE      : 02 - Bronze Layer
-- FILE        : bronze_ingestion.sql
--
-- PURPOSE     :
--   1. Create raw ingestion tables for seven source entities.
--   2. Load historical CSV, JSON and Parquet files from Azure.
--   3. Capture source-file metadata for traceability.
--   4. Validate historical ingestion results.
--
-- PREREQUISITES:
--   - Execute 01_environment/environment_setup.sql.
--   - Generate and upload historical source files to Azure.
--   - Ensure the Azure external stage credentials are valid.
--
-- DESIGN PRINCIPLES:
--   - Store CSV business attributes as VARCHAR.
--   - Preserve JSON and Parquet records as VARIANT.
--   - Capture ingestion metadata for every source record.
--   - Perform business validation and type conversion in Silver.
--   - Restrict ingestion to historical source files.
--
-- EXECUTION NOTES:
--   - Run historical ingestion before initializing CDC streams.
--   - Incremental ingestion is handled in a separate module.
--   - COPY INTO uses Snowflake file-load metadata to prevent
--     reloading previously loaded files within its applicable
--     load-history retention window.
--   - File-level load tracking is not business-key deduplication.
--   - Do not use FORCE = TRUE for routine ingestion.
--   - ON_ERROR = ABORT_STATEMENT stops a failed COPY statement.
--   - The seven COPY statements are independent operations,
--     not a single atomic transaction.
-- =============================================================================


-- =============================================================================
-- SECTION 1: SESSION CONFIGURATION
-- =============================================================================

USE ROLE ACCOUNTADMIN;
USE WAREHOUSE INGESTION_WH;
USE DATABASE SAAS_ANALYTICS_DB;
USE SCHEMA BRONZE;


-- =============================================================================
-- SECTION 2: SOURCE CONNECTIVITY
-- =============================================================================

-- Verify access to the Azure landing container.

LIST @UTILS.AZURE_LANDING_STAGE;


-- =============================================================================
-- SECTION 3: BRONZE TABLE DEFINITIONS
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 3.1 CUSTOMERS
-- Source format: CSV
-- Business key : CUSTOMER_ID
-- -----------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS BRONZE.RAW_CUSTOMERS
(
    CUSTOMER_ID VARCHAR,
    CUSTOMER_NAME VARCHAR,
    COUNTRY VARCHAR,
    SIGNUP_DATE VARCHAR,

    SOURCE_FILE VARCHAR,
    FILE_ROW_NUMBER NUMBER,
    FILE_CHECKSUM VARCHAR,
    FILE_MODIFIED_AT TIMESTAMP_NTZ,
    SCAN_TIME TIMESTAMP_LTZ
);


-- -----------------------------------------------------------------------------
-- 3.2 PLANS
-- Source format: CSV
-- Business key : PLAN_ID
-- -----------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS BRONZE.RAW_PLANS
(
    PLAN_ID VARCHAR,
    PLAN_NAME VARCHAR,
    MONTHLY_PRICE VARCHAR,
    CURRENCY VARCHAR,
    MAX_USERS VARCHAR,

    SOURCE_FILE VARCHAR,
    FILE_ROW_NUMBER NUMBER,
    FILE_CHECKSUM VARCHAR,
    FILE_MODIFIED_AT TIMESTAMP_NTZ,
    SCAN_TIME TIMESTAMP_LTZ
);


-- -----------------------------------------------------------------------------
-- 3.3 SUBSCRIPTIONS
-- Source format: CSV
-- Business key : SUBSCRIPTION_ID
-- UPDATED_AT identifies source subscription versions.
-- -----------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS BRONZE.RAW_SUBSCRIPTIONS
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
    FILE_CHECKSUM VARCHAR,
    FILE_MODIFIED_AT TIMESTAMP_NTZ,
    SCAN_TIME TIMESTAMP_LTZ
);


-- -----------------------------------------------------------------------------
-- 3.4 INVOICES
-- Source format: CSV
-- Business key : INVOICE_ID
-- -----------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS BRONZE.RAW_INVOICES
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
    FILE_CHECKSUM VARCHAR,
    FILE_MODIFIED_AT TIMESTAMP_NTZ,
    SCAN_TIME TIMESTAMP_LTZ
);


-- -----------------------------------------------------------------------------
-- 3.5 PAYMENTS
-- Source format: Newline-delimited JSON
-- Business key : payment_id within RAW_DATA
-- -----------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS BRONZE.RAW_PAYMENTS
(
    RAW_DATA VARIANT,

    SOURCE_FILE VARCHAR,
    FILE_ROW_NUMBER NUMBER,
    FILE_CHECKSUM VARCHAR,
    FILE_MODIFIED_AT TIMESTAMP_NTZ,
    SCAN_TIME TIMESTAMP_LTZ
);


-- -----------------------------------------------------------------------------
-- 3.6 SUPPORT TICKETS
-- Source format: Newline-delimited JSON
-- Business key : ticket_id within RAW_DATA
-- -----------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS BRONZE.RAW_SUPPORT_TICKETS
(
    RAW_DATA VARIANT,

    SOURCE_FILE VARCHAR,
    FILE_ROW_NUMBER NUMBER,
    FILE_CHECKSUM VARCHAR,
    FILE_MODIFIED_AT TIMESTAMP_NTZ,
    SCAN_TIME TIMESTAMP_LTZ
);


-- -----------------------------------------------------------------------------
-- 3.7 PRODUCT USAGE
-- Source format: Parquet
-- Business key : event_id within RAW_DATA
-- -----------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS BRONZE.RAW_PRODUCT_USAGE
(
    RAW_DATA VARIANT,

    SOURCE_FILE VARCHAR,
    FILE_ROW_NUMBER NUMBER,
    FILE_CHECKSUM VARCHAR,
    FILE_MODIFIED_AT TIMESTAMP_NTZ,
    SCAN_TIME TIMESTAMP_LTZ
);


-- =============================================================================
-- SECTION 4: HISTORICAL CSV INGESTION
-- =============================================================================

-- Metadata captured during ingestion:
--
-- SOURCE_FILE      : Source filename and path.
-- FILE_ROW_NUMBER  : Record position within the source file.
-- FILE_CHECKSUM    : Snowflake file content key.
-- FILE_MODIFIED_AT : Source file modification timestamp.
-- SCAN_TIME        : Start timestamp of the file scan operation.
--
-- SCAN_TIME is ingestion metadata, not the source business-event timestamp.


-- -----------------------------------------------------------------------------
-- 4.1 LOAD CUSTOMERS
-- -----------------------------------------------------------------------------

COPY INTO BRONZE.RAW_CUSTOMERS
(
    CUSTOMER_ID,
    CUSTOMER_NAME,
    COUNTRY,
    SIGNUP_DATE,
    SOURCE_FILE,
    FILE_ROW_NUMBER,
    FILE_CHECKSUM,
    FILE_MODIFIED_AT,
    SCAN_TIME
)
FROM
(
    SELECT
        $1,
        $2,
        $3,
        $4,
        METADATA$FILENAME,
        METADATA$FILE_ROW_NUMBER,
        METADATA$FILE_CONTENT_KEY,
        METADATA$FILE_LAST_MODIFIED,
        METADATA$START_SCAN_TIME
    FROM @UTILS.AZURE_LANDING_STAGE/customers/
)
PATTERN = '.*customers_historical_.*[.]csv'
FILE_FORMAT = (
    FORMAT_NAME = 'SAAS_ANALYTICS_DB.UTILS.FF_CSV'
)
ON_ERROR = 'ABORT_STATEMENT';


-- -----------------------------------------------------------------------------
-- 4.2 LOAD PLANS
-- -----------------------------------------------------------------------------

COPY INTO BRONZE.RAW_PLANS
(
    PLAN_ID,
    PLAN_NAME,
    MONTHLY_PRICE,
    CURRENCY,
    MAX_USERS,
    SOURCE_FILE,
    FILE_ROW_NUMBER,
    FILE_CHECKSUM,
    FILE_MODIFIED_AT,
    SCAN_TIME
)
FROM
(
    SELECT
        $1,
        $2,
        $3,
        $4,
        $5,
        METADATA$FILENAME,
        METADATA$FILE_ROW_NUMBER,
        METADATA$FILE_CONTENT_KEY,
        METADATA$FILE_LAST_MODIFIED,
        METADATA$START_SCAN_TIME
    FROM @UTILS.AZURE_LANDING_STAGE/plans/
)
PATTERN = '.*plans_historical_.*[.]csv'
FILE_FORMAT = (
    FORMAT_NAME = 'SAAS_ANALYTICS_DB.UTILS.FF_CSV'
)
ON_ERROR = 'ABORT_STATEMENT';


-- -----------------------------------------------------------------------------
-- 4.3 LOAD SUBSCRIPTIONS
-- -----------------------------------------------------------------------------

COPY INTO BRONZE.RAW_SUBSCRIPTIONS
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
    FILE_CHECKSUM,
    FILE_MODIFIED_AT,
    SCAN_TIME
)
FROM
(
    SELECT
        $1,
        $2,
        $3,
        $4,
        $5,
        $6,
        $7,
        $8,
        $9,
        METADATA$FILENAME,
        METADATA$FILE_ROW_NUMBER,
        METADATA$FILE_CONTENT_KEY,
        METADATA$FILE_LAST_MODIFIED,
        METADATA$START_SCAN_TIME
    FROM @UTILS.AZURE_LANDING_STAGE/subscriptions/
)
PATTERN = '.*subscriptions_historical_.*[.]csv'
FILE_FORMAT = (
    FORMAT_NAME = 'SAAS_ANALYTICS_DB.UTILS.FF_CSV'
)
ON_ERROR = 'ABORT_STATEMENT';


-- -----------------------------------------------------------------------------
-- 4.4 LOAD INVOICES
-- -----------------------------------------------------------------------------

COPY INTO BRONZE.RAW_INVOICES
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
    FILE_CHECKSUM,
    FILE_MODIFIED_AT,
    SCAN_TIME
)
FROM
(
    SELECT
        $1,
        $2,
        $3,
        $4,
        $5,
        $6,
        $7,
        $8,
        METADATA$FILENAME,
        METADATA$FILE_ROW_NUMBER,
        METADATA$FILE_CONTENT_KEY,
        METADATA$FILE_LAST_MODIFIED,
        METADATA$START_SCAN_TIME
    FROM @UTILS.AZURE_LANDING_STAGE/invoices/
)
PATTERN = '.*invoices_historical_.*[.]csv'
FILE_FORMAT = (
    FORMAT_NAME = 'SAAS_ANALYTICS_DB.UTILS.FF_CSV'
)
ON_ERROR = 'ABORT_STATEMENT';


-- =============================================================================
-- SECTION 5: HISTORICAL JSON INGESTION
-- =============================================================================

-- Preserve complete JSON objects as VARIANT.
-- Attribute extraction, normalization and type conversion
-- are performed in the Silver layer.


-- -----------------------------------------------------------------------------
-- 5.1 LOAD PAYMENTS
-- -----------------------------------------------------------------------------

COPY INTO BRONZE.RAW_PAYMENTS
(
    RAW_DATA,
    SOURCE_FILE,
    FILE_ROW_NUMBER,
    FILE_CHECKSUM,
    FILE_MODIFIED_AT,
    SCAN_TIME
)
FROM
(
    SELECT
        $1,
        METADATA$FILENAME,
        METADATA$FILE_ROW_NUMBER,
        METADATA$FILE_CONTENT_KEY,
        METADATA$FILE_LAST_MODIFIED,
        METADATA$START_SCAN_TIME
    FROM @UTILS.AZURE_LANDING_STAGE/payments/
)
PATTERN = '.*payments_historical_.*[.]json'
FILE_FORMAT = (
    FORMAT_NAME = 'SAAS_ANALYTICS_DB.UTILS.FF_JSON'
)
ON_ERROR = 'ABORT_STATEMENT';


-- -----------------------------------------------------------------------------
-- 5.2 LOAD SUPPORT TICKETS
-- -----------------------------------------------------------------------------

COPY INTO BRONZE.RAW_SUPPORT_TICKETS
(
    RAW_DATA,
    SOURCE_FILE,
    FILE_ROW_NUMBER,
    FILE_CHECKSUM,
    FILE_MODIFIED_AT,
    SCAN_TIME
)
FROM
(
    SELECT
        $1,
        METADATA$FILENAME,
        METADATA$FILE_ROW_NUMBER,
        METADATA$FILE_CONTENT_KEY,
        METADATA$FILE_LAST_MODIFIED,
        METADATA$START_SCAN_TIME
    FROM @UTILS.AZURE_LANDING_STAGE/support_tickets/
)
PATTERN = '.*support_tickets_historical_.*[.]json'
FILE_FORMAT = (
    FORMAT_NAME = 'SAAS_ANALYTICS_DB.UTILS.FF_JSON'
)
ON_ERROR = 'ABORT_STATEMENT';


-- =============================================================================
-- SECTION 6: HISTORICAL PARQUET INGESTION
-- =============================================================================

-- Preserve Parquet records as VARIANT using the reusable
-- Parquet file format configured during environment setup.


-- -----------------------------------------------------------------------------
-- 6.1 LOAD PRODUCT USAGE
-- -----------------------------------------------------------------------------

COPY INTO BRONZE.RAW_PRODUCT_USAGE
(
    RAW_DATA,
    SOURCE_FILE,
    FILE_ROW_NUMBER,
    FILE_CHECKSUM,
    FILE_MODIFIED_AT,
    SCAN_TIME
)
FROM
(
    SELECT
        $1,
        METADATA$FILENAME,
        METADATA$FILE_ROW_NUMBER,
        METADATA$FILE_CONTENT_KEY,
        METADATA$FILE_LAST_MODIFIED,
        METADATA$START_SCAN_TIME
    FROM @UTILS.AZURE_LANDING_STAGE/product_usage/
)
PATTERN = '.*product_usage_historical_.*[.]parquet'
FILE_FORMAT = (
    FORMAT_NAME = 'SAAS_ANALYTICS_DB.UTILS.FF_PARQUET'
)
ON_ERROR = 'ABORT_STATEMENT';


-- =============================================================================
-- SECTION 7: HISTORICAL INGESTION VALIDATION
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 7.1 RECORD COUNTS BY SOURCE ENTITY
-- -----------------------------------------------------------------------------
--
-- Reference counts from the original historical generation:
--
-- CUSTOMERS          :     50,000
-- PLANS              :          3
-- SUBSCRIPTIONS      :     60,000
-- INVOICES           :    316,133
-- PAYMENTS           :    307,264
-- SUPPORT_TICKETS    :     25,000
-- PRODUCT_USAGE      :  1,000,000
-- TOTAL              :  1,758,400
--
-- Actual counts depend on the generated source files.
-- Counts will increase after incremental ingestion.

WITH ENTITY_COUNTS AS
(
    SELECT
        'CUSTOMERS' AS DATASET,
        COUNT(*) AS RECORD_COUNT
    FROM BRONZE.RAW_CUSTOMERS

    UNION ALL

    SELECT 'PLANS', COUNT(*)
    FROM BRONZE.RAW_PLANS

    UNION ALL

    SELECT 'SUBSCRIPTIONS', COUNT(*)
    FROM BRONZE.RAW_SUBSCRIPTIONS

    UNION ALL

    SELECT 'INVOICES', COUNT(*)
    FROM BRONZE.RAW_INVOICES

    UNION ALL

    SELECT 'PAYMENTS', COUNT(*)
    FROM BRONZE.RAW_PAYMENTS

    UNION ALL

    SELECT 'SUPPORT_TICKETS', COUNT(*)
    FROM BRONZE.RAW_SUPPORT_TICKETS

    UNION ALL

    SELECT 'PRODUCT_USAGE', COUNT(*)
    FROM BRONZE.RAW_PRODUCT_USAGE
)

SELECT
    DATASET,
    RECORD_COUNT
FROM ENTITY_COUNTS

UNION ALL

SELECT
    'TOTAL',
    SUM(RECORD_COUNT)
FROM ENTITY_COUNTS;


-- -----------------------------------------------------------------------------
-- 7.2 INGESTION METADATA COMPLETENESS
-- -----------------------------------------------------------------------------
--
-- Expected result: zero missing metadata records for each entity.
-- This check validates metadata presence, not business-data quality.

SELECT
    'CUSTOMERS' AS DATASET,
    COUNT(*) AS MISSING_METADATA_RECORDS
FROM BRONZE.RAW_CUSTOMERS
WHERE SOURCE_FILE IS NULL
   OR FILE_ROW_NUMBER IS NULL
   OR FILE_CHECKSUM IS NULL
   OR FILE_MODIFIED_AT IS NULL
   OR SCAN_TIME IS NULL

UNION ALL

SELECT 'PLANS', COUNT(*)
FROM BRONZE.RAW_PLANS
WHERE SOURCE_FILE IS NULL
   OR FILE_ROW_NUMBER IS NULL
   OR FILE_CHECKSUM IS NULL
   OR FILE_MODIFIED_AT IS NULL
   OR SCAN_TIME IS NULL

UNION ALL

SELECT 'SUBSCRIPTIONS', COUNT(*)
FROM BRONZE.RAW_SUBSCRIPTIONS
WHERE SOURCE_FILE IS NULL
   OR FILE_ROW_NUMBER IS NULL
   OR FILE_CHECKSUM IS NULL
   OR FILE_MODIFIED_AT IS NULL
   OR SCAN_TIME IS NULL

UNION ALL

SELECT 'INVOICES', COUNT(*)
FROM BRONZE.RAW_INVOICES
WHERE SOURCE_FILE IS NULL
   OR FILE_ROW_NUMBER IS NULL
   OR FILE_CHECKSUM IS NULL
   OR FILE_MODIFIED_AT IS NULL
   OR SCAN_TIME IS NULL

UNION ALL

SELECT 'PAYMENTS', COUNT(*)
FROM BRONZE.RAW_PAYMENTS
WHERE SOURCE_FILE IS NULL
   OR FILE_ROW_NUMBER IS NULL
   OR FILE_CHECKSUM IS NULL
   OR FILE_MODIFIED_AT IS NULL
   OR SCAN_TIME IS NULL

UNION ALL

SELECT 'SUPPORT_TICKETS', COUNT(*)
FROM BRONZE.RAW_SUPPORT_TICKETS
WHERE SOURCE_FILE IS NULL
   OR FILE_ROW_NUMBER IS NULL
   OR FILE_CHECKSUM IS NULL
   OR FILE_MODIFIED_AT IS NULL
   OR SCAN_TIME IS NULL

UNION ALL

SELECT 'PRODUCT_USAGE', COUNT(*)
FROM BRONZE.RAW_PRODUCT_USAGE
WHERE SOURCE_FILE IS NULL
   OR FILE_ROW_NUMBER IS NULL
   OR FILE_CHECKSUM IS NULL
   OR FILE_MODIFIED_AT IS NULL
   OR SCAN_TIME IS NULL;


-- -----------------------------------------------------------------------------
-- 7.3 CUSTOMER BUSINESS-KEY PROFILING
-- -----------------------------------------------------------------------------
--
-- Bronze retains raw records.
-- Business-key validation and deduplication occur in Silver.

SELECT
    COUNT(*) AS TOTAL_RECORDS,
    COUNT(DISTINCT CUSTOMER_ID) AS UNIQUE_CUSTOMERS,
    COUNT(*) - COUNT(CUSTOMER_ID) AS NULL_CUSTOMER_IDS
FROM BRONZE.RAW_CUSTOMERS;


-- =============================================================================
-- SECTION 8: OPTIONAL RAW DATA INSPECTION
-- =============================================================================

-- Inspect representative CSV records.

SELECT *
FROM BRONZE.RAW_CUSTOMERS
LIMIT 10;


-- Inspect raw JSON records.

SELECT
    RAW_DATA,
    SOURCE_FILE,
    FILE_ROW_NUMBER,
    SCAN_TIME
FROM BRONZE.RAW_PAYMENTS
LIMIT 10;


-- Inspect raw Parquet records.

SELECT
    RAW_DATA,
    SOURCE_FILE,
    FILE_ROW_NUMBER,
    SCAN_TIME
FROM BRONZE.RAW_PRODUCT_USAGE
LIMIT 10;


-- =============================================================================
-- END OF SCRIPT
-- =============================================================================