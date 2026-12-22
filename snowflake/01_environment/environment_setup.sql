-- =============================================================================
-- PROJECT     : SaaS Revenue & Customer Intelligence Platform
-- MODULE      : 01 - Environment Setup
-- FILE        : environment_setup.sql
--
-- PURPOSE     :
--   1. Create the Snowflake database and schemas.
--   2. Configure dedicated virtual warehouses.
--   3. Establish warehouse credit monitoring.
--   4. Define reusable file formats.
--   5. Configure the Azure external stage.
--   6. Verify infrastructure and storage connectivity.
--
-- PREREQUISITES:
--   - ACCOUNTADMIN privileges for initial setup.
--   - Azure Storage account with a landing container.
--   - Valid Azure SAS token with Read and List permissions.
--
-- SECURITY:
--   Replace credential placeholders only in a private execution environment.
--   Never save actual credentials in the public repository.
--
-- EXECUTION:
--   Run each section in order during initial environment setup.
--   Optional maintenance commands are provided separately.
-- =============================================================================


-- =============================================================================
-- SECTION 1: DATABASE AND SCHEMA CONFIGURATION
-- =============================================================================

USE ROLE ACCOUNTADMIN;

CREATE DATABASE IF NOT EXISTS SAAS_ANALYTICS_DB;

USE DATABASE SAAS_ANALYTICS_DB;

-- Raw source data and ingestion metadata.
CREATE SCHEMA IF NOT EXISTS BRONZE;

-- Validated, standardized and deduplicated data.
CREATE SCHEMA IF NOT EXISTS SILVER;

-- Business-level aggregations and historical analytics.
CREATE SCHEMA IF NOT EXISTS GOLD;

-- External stages, file formats, procedures and orchestration.
CREATE SCHEMA IF NOT EXISTS UTILS;

-- Rejected records and data quality auditing.
CREATE SCHEMA IF NOT EXISTS AUDIT;


-- =============================================================================
-- SECTION 2: VIRTUAL WAREHOUSE CONFIGURATION
-- =============================================================================

-- Dedicated warehouse for data ingestion.
CREATE WAREHOUSE IF NOT EXISTS INGESTION_WH
    WAREHOUSE_SIZE = 'XSMALL'
    AUTO_SUSPEND = 60
    AUTO_RESUME = TRUE
    INITIALLY_SUSPENDED = TRUE;

-- Dedicated warehouse for transformations and dbt workloads.
CREATE WAREHOUSE IF NOT EXISTS TRANSFORM_WH
    WAREHOUSE_SIZE = 'XSMALL'
    AUTO_SUSPEND = 60
    AUTO_RESUME = TRUE
    INITIALLY_SUSPENDED = TRUE;

-- Dedicated warehouse for analytical queries and dashboards.
CREATE WAREHOUSE IF NOT EXISTS REPORTING_WH
    WAREHOUSE_SIZE = 'XSMALL'
    AUTO_SUSPEND = 60
    AUTO_RESUME = TRUE
    INITIALLY_SUSPENDED = TRUE;


-- =============================================================================
-- SECTION 3: RESOURCE MONITORING
-- =============================================================================

-- Configure a monthly credit quota for the project warehouses.
-- This monitor does not cover all account-level or serverless costs.

CREATE RESOURCE MONITOR IF NOT EXISTS SAAS_DEV_MONITOR
    WITH CREDIT_QUOTA = 30
    FREQUENCY = MONTHLY
    START_TIMESTAMP = IMMEDIATELY
    TRIGGERS
        ON 50 PERCENT DO NOTIFY
        ON 80 PERCENT DO NOTIFY
        ON 100 PERCENT DO SUSPEND
        ON 110 PERCENT DO SUSPEND_IMMEDIATE;

-- Assign the resource monitor to the project warehouses.

ALTER WAREHOUSE INGESTION_WH
    SET RESOURCE_MONITOR = SAAS_DEV_MONITOR;

ALTER WAREHOUSE TRANSFORM_WH
    SET RESOURCE_MONITOR = SAAS_DEV_MONITOR;

ALTER WAREHOUSE REPORTING_WH
    SET RESOURCE_MONITOR = SAAS_DEV_MONITOR;


-- =============================================================================
-- SECTION 4: REUSABLE FILE FORMATS
-- =============================================================================

USE DATABASE SAAS_ANALYTICS_DB;
USE SCHEMA UTILS;

-- CSV format:
-- Used for customers, plans, subscriptions and invoices.

CREATE FILE FORMAT IF NOT EXISTS FF_CSV
    TYPE = CSV
    FIELD_DELIMITER = ','
    SKIP_HEADER = 1
    FIELD_OPTIONALLY_ENCLOSED_BY = '"'
    EMPTY_FIELD_AS_NULL = TRUE
    TRIM_SPACE = TRUE;


-- JSON format:
-- Used for payments and support tickets.
-- Source files contain newline-delimited JSON records.

CREATE FILE FORMAT IF NOT EXISTS FF_JSON
    TYPE = JSON;


-- Parquet format:
-- Used for product usage events.
-- Logical types support interpretation of timestamp values.

CREATE FILE FORMAT IF NOT EXISTS FF_PARQUET
    TYPE = PARQUET
    USE_LOGICAL_TYPE = TRUE;


-- =============================================================================
-- SECTION 5: AZURE EXTERNAL STAGE
-- =============================================================================

-- The project uses SAS-based authentication because storage
-- integration consent was unavailable in the development environment.
--
-- For enterprise deployments, prefer a storage integration
-- where the required administrative permissions are available.
--
-- Replace the placeholders in a private Snowflake worksheet.
-- Do not commit the actual storage credentials.

CREATE STAGE IF NOT EXISTS AZURE_LANDING_STAGE
    URL = 'azure://<YOUR_STORAGE_ACCOUNT>.blob.core.windows.net/landing/'
    CREDENTIALS = (
        AZURE_SAS_TOKEN = '<YOUR_AZURE_SAS_TOKEN>'
    );


-- =============================================================================
-- SECTION 6: INFRASTRUCTURE VERIFICATION
-- =============================================================================

-- Verify database creation.
SHOW DATABASES LIKE 'SAAS_ANALYTICS_DB';

-- Verify project schemas.
SHOW SCHEMAS IN DATABASE SAAS_ANALYTICS_DB;

-- Verify warehouse configuration.
SHOW WAREHOUSES LIKE 'INGESTION_WH';
SHOW WAREHOUSES LIKE 'TRANSFORM_WH';
SHOW WAREHOUSES LIKE 'REPORTING_WH';

-- Verify resource monitor configuration.
SHOW RESOURCE MONITORS LIKE 'SAAS_DEV_MONITOR';

-- Verify reusable file formats.
SHOW FILE FORMATS IN SCHEMA SAAS_ANALYTICS_DB.UTILS;

-- Verify external stage configuration.
SHOW STAGES LIKE 'AZURE_LANDING_STAGE'
    IN SCHEMA SAAS_ANALYTICS_DB.UTILS;


-- =============================================================================
-- SECTION 7: AZURE CONNECTIVITY VALIDATION
-- =============================================================================

USE WAREHOUSE INGESTION_WH;

-- Verify access to the Azure landing container.
LIST @SAAS_ANALYTICS_DB.UTILS.AZURE_LANDING_STAGE;

-- Verify access to the customer data directory.
-- Files must be uploaded before expecting results.
LIST @SAAS_ANALYTICS_DB.UTILS.AZURE_LANDING_STAGE/customers/;


-- =============================================================================
-- SECTION 8: OPTIONAL STAGED DATA PREVIEW
-- =============================================================================

-- Execute only after uploading a compatible customer CSV file.
-- Replace the example filename with an existing file.

-- SELECT
--     $1 AS CUSTOMER_ID,
--     $2 AS CUSTOMER_NAME,
--     $3 AS COUNTRY,
--     $4 AS SIGNUP_DATE
-- FROM @UTILS.AZURE_LANDING_STAGE/customers/test.csv
-- (
--     FILE_FORMAT => 'SAAS_ANALYTICS_DB.UTILS.FF_CSV'
-- )
-- LIMIT 10;


-- =============================================================================
-- SECTION 9: OPTIONAL CREDENTIAL ROTATION
-- =============================================================================

-- Execute separately when the existing Azure SAS token expires.
-- CREATE STAGE IF NOT EXISTS does not update existing credentials.
-- Never commit the replacement token to version control.

-- ALTER STAGE SAAS_ANALYTICS_DB.UTILS.AZURE_LANDING_STAGE
-- SET CREDENTIALS = (
--     AZURE_SAS_TOKEN = '<YOUR_AZURE_SAS_TOKEN>'
-- );


-- =============================================================================
-- END OF SCRIPT
-- =============================================================================