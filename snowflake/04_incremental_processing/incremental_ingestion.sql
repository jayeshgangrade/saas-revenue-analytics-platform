-- =============================================================================
-- PROJECT     : SaaS Revenue & Customer Intelligence Platform
-- MODULE      : 04 - Incremental Processing
-- FILE        : incremental_ingestion.sql
--
-- PURPOSE:
--   1. Verify Azure external stage connectivity.
--   2. Identify available incremental source files.
--   3. Capture pre-ingestion processing metrics.
--   4. Verify incremental validation configuration.
--   5. Load incremental source records into Bronze.
--   6. Inspect pending stream records.
--   7. Initiate the Task Graph through controlled execution.
--   8. Verify downstream processing and data consistency.
--
-- PREREQUISITES:
--   - environment_setup.sql
--   - bronze_ingestion.sql
--   - bronze_streams.sql
--   - All seven historical Silver initialization scripts.
--   - incremental_setup.sql
--   - incremental_validation.sql
--   - incremental_customers.sql
--   - incremental_processing.sql
--   - task_graph.sql
--
-- DESIGN PRINCIPLES:
--   - Preserve original source records in Bronze.
--   - Capture file-level and row-level ingestion metadata.
--   - Reuse centralized file formats.
--   - Avoid unnecessary reloading of previously loaded files.
--   - Separate ingestion from downstream processing.
--   - Verify processing completion before validating results.
--
-- EXECUTION NOTES:
--   - Execute this script section by section.
--   - Ensure Azure stage credentials are valid.
--   - Ensure the Task Graph is not currently running.
--   - COPY statements are separate ingestion operations.
--   - Successful earlier loads are not automatically rolled
--     back if a subsequent COPY statement fails.
--   - Review every COPY result before starting processing.
--   - Do not use FORCE = TRUE during normal ingestion.
--   - Manual Task execution is commented out for safety.
--   - Post-processing checks must be executed only after
--     successful completion of the intended Task Graph run.
-- =============================================================================


-- =============================================================================
-- SECTION 1: SESSION CONFIGURATION
-- =============================================================================

USE ROLE ACCOUNTADMIN;
USE DATABASE SAAS_ANALYTICS_DB;
USE SCHEMA UTILS;
USE WAREHOUSE INGESTION_WH;


-- =============================================================================
-- SECTION 2: VERIFY AZURE CONNECTIVITY
-- =============================================================================

-- Verify access to the external Azure landing stage.
--
-- If this operation fails, investigate stage credentials,
-- storage permissions and network connectivity before
-- continuing with ingestion.
--
-- LIST does not load records into Bronze.


LIST @UTILS.AZURE_LANDING_STAGE;


-- =============================================================================
-- SECTION 3: IDENTIFY AVAILABLE INCREMENTAL FILES
-- =============================================================================

-- List incremental CSV, JSON and Parquet source files.
--
-- Historical files are excluded by the filename pattern.
--
-- This query identifies available files but does not
-- determine whether they have already been loaded.


LIST @UTILS.AZURE_LANDING_STAGE
PATTERN = '.*_incremental_.*[.](csv|json|parquet)';


-- =============================================================================
-- SECTION 4: CAPTURE PRE-INGESTION BASELINE
-- =============================================================================

-- Capture Bronze, Silver and pending stream counts
-- before loading additional incremental records.
--
-- Bronze counts include all retained source records.
--
-- Silver counts represent current validated records.
--
-- Stream counts represent unconsumed changes.
--
-- SELECT operations do not consume stream records.
--
-- Existing pending records may belong to earlier batches.
-- Therefore, stream counts do not necessarily represent
-- only the files loaded during the current execution.
--
-- Save the results when comparing processing outcomes.


SELECT
    'CUSTOMERS' AS DATASET,
    (SELECT COUNT(*) FROM BRONZE.RAW_CUSTOMERS)
        AS BRONZE_COUNT,
    (SELECT COUNT(*) FROM SILVER.CUSTOMERS)
        AS SILVER_COUNT,
    (SELECT COUNT(*) FROM BRONZE.STREAM_CUSTOMERS)
        AS STREAM_COUNT

UNION ALL

SELECT
    'PLANS',
    (SELECT COUNT(*) FROM BRONZE.RAW_PLANS),
    (SELECT COUNT(*) FROM SILVER.PLANS),
    (SELECT COUNT(*) FROM BRONZE.STREAM_PLANS)

UNION ALL

SELECT
    'SUBSCRIPTIONS',
    (SELECT COUNT(*) FROM BRONZE.RAW_SUBSCRIPTIONS),
    (SELECT COUNT(*) FROM SILVER.SUBSCRIPTIONS),
    (SELECT COUNT(*) FROM BRONZE.STREAM_SUBSCRIPTIONS)

UNION ALL

SELECT
    'INVOICES',
    (SELECT COUNT(*) FROM BRONZE.RAW_INVOICES),
    (SELECT COUNT(*) FROM SILVER.INVOICES),
    (SELECT COUNT(*) FROM BRONZE.STREAM_INVOICES)

UNION ALL

SELECT
    'PAYMENTS',
    (SELECT COUNT(*) FROM BRONZE.RAW_PAYMENTS),
    (SELECT COUNT(*) FROM SILVER.PAYMENTS),
    (SELECT COUNT(*) FROM BRONZE.STREAM_PAYMENTS)

UNION ALL

SELECT
    'PRODUCT_USAGE',
    (SELECT COUNT(*) FROM BRONZE.RAW_PRODUCT_USAGE),
    (SELECT COUNT(*) FROM SILVER.PRODUCT_USAGE),
    (SELECT COUNT(*) FROM BRONZE.STREAM_PRODUCT_USAGE)

UNION ALL

SELECT
    'SUPPORT_TICKETS',
    (SELECT COUNT(*) FROM BRONZE.RAW_SUPPORT_TICKETS),
    (SELECT COUNT(*) FROM SILVER.SUPPORT_TICKETS),
    (SELECT COUNT(*) FROM BRONZE.STREAM_SUPPORT_TICKETS);


-- =============================================================================
-- SECTION 5: VERIFY INCREMENTAL VALIDATION CONFIGURATION
-- =============================================================================

-- All seven validation views must reference their
-- corresponding transient staging tables.
--
-- Timestamp normalization may be implemented through
-- inline conversion expressions or a reusable UDF.
--
-- The presence of FN_PARSE_UTC_TIMESTAMP alone is
-- therefore not a sufficient readiness check.
--
-- Expected result: READY for all seven datasets.
--
-- This diagnostic checks the project's known source
-- identifiers. It is not a general SQL dependency parser.
--
-- It does not automatically block subsequent execution.
-- Investigate any unexpected result before ingestion.


WITH VIEW_DEFINITIONS AS
(
    SELECT
        'CUSTOMERS' AS DATASET,
        GET_DDL(
            'VIEW',
            'UTILS.VW_CUSTOMERS_VALIDATED'
        ) AS VIEW_DDL

    UNION ALL

    SELECT
        'PLANS',
        GET_DDL(
            'VIEW',
            'UTILS.VW_PLANS_VALIDATED'
        )

    UNION ALL

    SELECT
        'SUBSCRIPTIONS',
        GET_DDL(
            'VIEW',
            'UTILS.VW_SUBSCRIPTIONS_VALIDATED'
        )

    UNION ALL

    SELECT
        'INVOICES',
        GET_DDL(
            'VIEW',
            'UTILS.VW_INVOICES_VALIDATED'
        )

    UNION ALL

    SELECT
        'PAYMENTS',
        GET_DDL(
            'VIEW',
            'UTILS.VW_PAYMENTS_VALIDATED'
        )

    UNION ALL

    SELECT
        'PRODUCT_USAGE',
        GET_DDL(
            'VIEW',
            'UTILS.VW_PRODUCT_USAGE_VALIDATED'
        )

    UNION ALL

    SELECT
        'SUPPORT_TICKETS',
        GET_DDL(
            'VIEW',
            'UTILS.VW_SUPPORT_TICKETS_VALIDATED'
        )
),

SOURCE_VERIFICATION AS
(
    SELECT
        DATASET,

        'UTILS.STG_' || DATASET
            AS EXPECTED_SOURCE,

        CONTAINS(
            UPPER(VIEW_DDL),
            'UTILS.STG_' || DATASET
        ) AS REFERENCES_STAGING,

        CONTAINS(
            UPPER(VIEW_DDL),
            'BRONZE.RAW_' || DATASET
        ) AS REFERENCES_BRONZE,

        CONTAINS(
            UPPER(VIEW_DDL),
            'FN_PARSE_UTC_TIMESTAMP'
        ) AS USES_TIMESTAMP_UDF

    FROM VIEW_DEFINITIONS
)

SELECT
    DATASET,
    EXPECTED_SOURCE,
    REFERENCES_STAGING,
    REFERENCES_BRONZE,
    USES_TIMESTAMP_UDF,

    CASE
        WHEN REFERENCES_STAGING
            AND NOT REFERENCES_BRONZE
            THEN 'READY'

        ELSE 'REVIEW_REQUIRED'

    END AS CONFIGURATION_STATUS

FROM SOURCE_VERIFICATION

ORDER BY DATASET;


-- =============================================================================
-- SECTION 6: INCREMENTAL BRONZE INGESTION
-- =============================================================================

-- Load available incremental files from Azure into Bronze.
--
-- The current incremental generator produces six datasets:
--
--   1. Customers
--   2. Subscriptions
--   3. Invoices
--   4. Payments
--   5. Product Usage
--   6. Support Tickets
--
-- Plans are currently static reference data.
--
-- A plan stream, staging table and processing procedure
-- remain available to support future plan changes.
--
-- INGESTION METADATA:
--
-- SOURCE_FILE:
--   Original staged source filename.
--
-- FILE_ROW_NUMBER:
--   Record position within the source file.
--
-- FILE_CHECKSUM:
--   Snowflake-provided staged file content key.
--
-- FILE_MODIFIED_AT:
--   Source file modification timestamp.
--
-- SCAN_TIME:
--   Snowflake ingestion scan start timestamp.
--
-- ERROR HANDLING:
--
-- ON_ERROR = 'ABORT_STATEMENT' aborts the affected COPY
-- statement when an applicable loading error occurs.
--
-- It does not roll back previously successful COPY
-- statements for other datasets.
--
-- FORCE = FALSE preserves normal file-load tracking.
--
-- Previously loaded files are normally skipped based on
-- Snowflake's retained load metadata.
--
-- File-load tracking is not permanent business-key
-- deduplication. Business records are deduplicated
-- separately during Silver processing.


-- -----------------------------------------------------------------------------
-- 6.1 CUSTOMERS - CSV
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
PATTERN = '.*customers_incremental_.*[.]csv'
FILE_FORMAT = (
    FORMAT_NAME = 'SAAS_ANALYTICS_DB.UTILS.FF_CSV'
)
ON_ERROR = 'ABORT_STATEMENT'
FORCE = FALSE;


-- -----------------------------------------------------------------------------
-- 6.2 SUBSCRIPTIONS - CSV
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
PATTERN = '.*subscriptions_incremental_.*[.]csv'
FILE_FORMAT = (
    FORMAT_NAME = 'SAAS_ANALYTICS_DB.UTILS.FF_CSV'
)
ON_ERROR = 'ABORT_STATEMENT'
FORCE = FALSE;


-- -----------------------------------------------------------------------------
-- 6.3 INVOICES - CSV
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
PATTERN = '.*invoices_incremental_.*[.]csv'
FILE_FORMAT = (
    FORMAT_NAME = 'SAAS_ANALYTICS_DB.UTILS.FF_CSV'
)
ON_ERROR = 'ABORT_STATEMENT'
FORCE = FALSE;


-- -----------------------------------------------------------------------------
-- 6.4 PAYMENTS - JSON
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
PATTERN = '.*payments_incremental_.*[.]json'
FILE_FORMAT = (
    FORMAT_NAME = 'SAAS_ANALYTICS_DB.UTILS.FF_JSON'
)
ON_ERROR = 'ABORT_STATEMENT'
FORCE = FALSE;


-- -----------------------------------------------------------------------------
-- 6.5 PRODUCT USAGE - PARQUET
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
PATTERN = '.*product_usage_incremental_.*[.]parquet'
FILE_FORMAT = (
    FORMAT_NAME = 'SAAS_ANALYTICS_DB.UTILS.FF_PARQUET'
)
ON_ERROR = 'ABORT_STATEMENT'
FORCE = FALSE;


-- -----------------------------------------------------------------------------
-- 6.6 SUPPORT TICKETS - JSON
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
PATTERN = '.*support_tickets_incremental_.*[.]json'
FILE_FORMAT = (
    FORMAT_NAME = 'SAAS_ANALYTICS_DB.UTILS.FF_JSON'
)
ON_ERROR = 'ABORT_STATEMENT'
FORCE = FALSE;


-- =============================================================================
-- SECTION 7: INSPECT RECENT FILE INGESTION HISTORY
-- =============================================================================

-- Review recent COPY activity across the Bronze tables.
--
-- The following diagnostic inspects recent file-load
-- history for each incremental dataset.
--
-- The one-hour window may include earlier executions.
-- It is not a unique identifier for the current batch.
--
-- Always inspect the direct COPY results as well.
--
-- Failed statements may not be represented in COPY_HISTORY
-- in the same way as completed file-load operations.


WITH RECENT_LOADS AS
(
    SELECT
        'CUSTOMERS' AS DATASET,
        FILE_NAME,
        LAST_LOAD_TIME,
        ROW_COUNT,
        ROW_PARSED,
        ERROR_COUNT,
        STATUS

    FROM TABLE(
        INFORMATION_SCHEMA.COPY_HISTORY(
            TABLE_NAME => 'BRONZE.RAW_CUSTOMERS',
            START_TIME => DATEADD(
                'HOUR', -1, CURRENT_TIMESTAMP()
            )
        )
    )

    UNION ALL

    SELECT
        'SUBSCRIPTIONS',
        FILE_NAME,
        LAST_LOAD_TIME,
        ROW_COUNT,
        ROW_PARSED,
        ERROR_COUNT,
        STATUS

    FROM TABLE(
        INFORMATION_SCHEMA.COPY_HISTORY(
            TABLE_NAME => 'BRONZE.RAW_SUBSCRIPTIONS',
            START_TIME => DATEADD(
                'HOUR', -1, CURRENT_TIMESTAMP()
            )
        )
    )

    UNION ALL

    SELECT
        'INVOICES',
        FILE_NAME,
        LAST_LOAD_TIME,
        ROW_COUNT,
        ROW_PARSED,
        ERROR_COUNT,
        STATUS

    FROM TABLE(
        INFORMATION_SCHEMA.COPY_HISTORY(
            TABLE_NAME => 'BRONZE.RAW_INVOICES',
            START_TIME => DATEADD(
                'HOUR', -1, CURRENT_TIMESTAMP()
            )
        )
    )

    UNION ALL

    SELECT
        'PAYMENTS',
        FILE_NAME,
        LAST_LOAD_TIME,
        ROW_COUNT,
        ROW_PARSED,
        ERROR_COUNT,
        STATUS

    FROM TABLE(
        INFORMATION_SCHEMA.COPY_HISTORY(
            TABLE_NAME => 'BRONZE.RAW_PAYMENTS',
            START_TIME => DATEADD(
                'HOUR', -1, CURRENT_TIMESTAMP()
            )
        )
    )

    UNION ALL

    SELECT
        'PRODUCT_USAGE',
        FILE_NAME,
        LAST_LOAD_TIME,
        ROW_COUNT,
        ROW_PARSED,
        ERROR_COUNT,
        STATUS

    FROM TABLE(
        INFORMATION_SCHEMA.COPY_HISTORY(
            TABLE_NAME => 'BRONZE.RAW_PRODUCT_USAGE',
            START_TIME => DATEADD(
                'HOUR', -1, CURRENT_TIMESTAMP()
            )
        )
    )

    UNION ALL

    SELECT
        'SUPPORT_TICKETS',
        FILE_NAME,
        LAST_LOAD_TIME,
        ROW_COUNT,
        ROW_PARSED,
        ERROR_COUNT,
        STATUS

    FROM TABLE(
        INFORMATION_SCHEMA.COPY_HISTORY(
            TABLE_NAME => 'BRONZE.RAW_SUPPORT_TICKETS',
            START_TIME => DATEADD(
                'HOUR', -1, CURRENT_TIMESTAMP()
            )
        )
    )
)

SELECT
    DATASET,
    FILE_NAME,
    LAST_LOAD_TIME,
    ROW_COUNT,
    ROW_PARSED,
    ERROR_COUNT,
    STATUS

FROM RECENT_LOADS

WHERE CONTAINS(
    LOWER(FILE_NAME),
    '_incremental_'
)

ORDER BY
    LAST_LOAD_TIME DESC,
    DATASET;


-- =============================================================================
-- SECTION 8: VERIFY PENDING INCREMENTAL STREAM RECORDS
-- =============================================================================

-- Newly inserted Bronze records become available
-- through their corresponding append-only streams.
--
-- SELECT does not consume these records.
--
-- Pending counts can include previously unprocessed
-- records from earlier ingestion executions.
--
-- The plan stream may remain empty because plans are
-- static in the current incremental generator.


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
-- SECTION 9: OPTIONAL TASK GRAPH EXECUTION
-- =============================================================================

-- Before initiating the Task Graph, confirm:
--
--   1. All intended COPY statements completed successfully.
--   2. No expected incremental files are missing.
--   3. Pending stream counts have been inspected.
--   4. Validation views reference staging tables.
--   5. Staging tables are ready for normal processing.
--   6. All required processing procedures exist.
--   7. Required child Tasks are resumed.
--   8. No previous Task Graph execution is active.
--
-- The root Task initiates the dependency-aware
-- incremental processing workflow.
--
-- EXECUTE TASK is asynchronous.
--
-- Do not immediately assume that downstream processing
-- has completed after submitting the root Task.
--
-- The Task Graph uses its configured warehouse settings.
-- The session warehouse does not override those settings.


USE WAREHOUSE TRANSFORM_WH;


-- Inspect existing Task configuration.

SHOW TASKS IN SCHEMA UTILS;


-- Record the intended execution start time before
-- manually submitting the Task Graph.
--
-- Run these statements together in the same session
-- when starting a new incremental processing run.


-- SET PIPELINE_REQUESTED_AT = CURRENT_TIMESTAMP();

-- EXECUTE TASK UTILS.TASK_SAAS_PIPELINE_ROOT;


-- =============================================================================
-- SECTION 10: VERIFY TASK GRAPH COMPLETION
-- =============================================================================

-- Inspect active and recently completed Task Graph runs.
--
-- Execute these queries after submitting the root Task.
--
-- Match the results to the intended execution rather
-- than assuming the most recent historical success
-- belongs to the current batch.
--
-- Continue to post-processing validation only when
-- the intended graph run has completed successfully.
--
-- If the graph fails, investigate the failed Task and
-- its error details before attempting recovery.
--
-- Individual processing procedures use their own
-- transactions. Successful earlier Tasks are not
-- automatically rolled back when a later Task fails.


-- -----------------------------------------------------------------------------
-- 10.1 INSPECT CURRENT TASK GRAPH EXECUTIONS
-- -----------------------------------------------------------------------------

SELECT *

FROM TABLE(
    INFORMATION_SCHEMA.CURRENT_TASK_GRAPHS(
        ROOT_TASK_NAME => 'TASK_SAAS_PIPELINE_ROOT'
    )
)

WHERE DATABASE_NAME = 'SAAS_ANALYTICS_DB'
  AND SCHEMA_NAME = 'UTILS';


-- -----------------------------------------------------------------------------
-- 10.2 INSPECT RECENTLY COMPLETED TASK GRAPHS
-- -----------------------------------------------------------------------------

SELECT *

FROM TABLE(
    INFORMATION_SCHEMA.COMPLETE_TASK_GRAPHS(
        ROOT_TASK_NAME => 'TASK_SAAS_PIPELINE_ROOT',
        RESULT_LIMIT => 20
    )
)

WHERE DATABASE_NAME = 'SAAS_ANALYTICS_DB'
  AND SCHEMA_NAME = 'UTILS'

ORDER BY SCHEDULED_TIME DESC;


-- -----------------------------------------------------------------------------
-- 10.3 INSPECT INDIVIDUAL TASK EXECUTION DETAILS
-- -----------------------------------------------------------------------------

SELECT
    NAME AS TASK_NAME,
    STATE,
    QUERY_ID,
    SCHEDULED_TIME,
    QUERY_START_TIME,
    COMPLETED_TIME,
    ERROR_CODE,
    ERROR_MESSAGE

FROM TABLE(
    INFORMATION_SCHEMA.TASK_HISTORY(
        SCHEDULED_TIME_RANGE_START =>
            DATEADD('HOUR', -1, CURRENT_TIMESTAMP()),
        RESULT_LIMIT => 1000
    )
)

WHERE DATABASE_NAME = 'SAAS_ANALYTICS_DB'
  AND SCHEMA_NAME = 'UTILS'

ORDER BY SCHEDULED_TIME DESC;


-- =============================================================================
-- SECTION 11: VERIFY POST-PROCESSING SILVER COUNTS
-- =============================================================================

-- Execute only after confirming successful completion
-- of the intended Task Graph run.
--
-- Compare these results with the pre-ingestion baseline.
--
-- Silver row growth may be smaller than Bronze row
-- growth because incremental records can update
-- existing business keys instead of inserting new rows.
--
-- SUBSCRIPTION_VERSIONS retains received historical
-- subscription versions in addition to current state.
--
-- These counts do not independently prove that every
-- source record was processed correctly.


SELECT
    'CUSTOMERS' AS DATASET,
    COUNT(*) AS TOTAL_RECORDS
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
    'SUBSCRIPTION_VERSIONS',
    COUNT(*)
FROM SILVER.SUBSCRIPTION_VERSIONS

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
FROM SILVER.SUPPORT_TICKETS;


-- =============================================================================
-- SECTION 12: INSPECT AUDIT REJECTION COUNTS
-- =============================================================================

-- Audit tables retain historical rejection records.
--
-- A non-zero count does not necessarily indicate an
-- unresolved processing problem.
--
-- Previously rejected records may have been recovered
-- successfully while their original Audit entries remain.
--
-- These are cumulative rejection counts, not counts
-- restricted to the current incremental batch.


SELECT
    'CUSTOMERS' AS DATASET,
    COUNT(*) AS TOTAL_REJECTED_RECORDS
FROM AUDIT.REJECTED_CUSTOMERS

UNION ALL

SELECT
    'PLANS',
    COUNT(*)
FROM AUDIT.REJECTED_PLANS

UNION ALL

SELECT
    'SUBSCRIPTIONS',
    COUNT(*)
FROM AUDIT.REJECTED_SUBSCRIPTIONS

UNION ALL

SELECT
    'INVOICES',
    COUNT(*)
FROM AUDIT.REJECTED_INVOICES

UNION ALL

SELECT
    'PAYMENTS',
    COUNT(*)
FROM AUDIT.REJECTED_PAYMENTS

UNION ALL

SELECT
    'PRODUCT_USAGE',
    COUNT(*)
FROM AUDIT.REJECTED_PRODUCT_USAGE

UNION ALL

SELECT
    'SUPPORT_TICKETS',
    COUNT(*)
FROM AUDIT.REJECTED_SUPPORT_TICKETS;


-- =============================================================================
-- SECTION 13: VERIFY STREAM AND STAGING CLEANUP
-- =============================================================================

-- Expected result after successful processing:
--
--   STREAM_COUNT  = 0
--   STAGING_COUNT = 0
--
-- This expectation assumes that no additional Bronze
-- records arrived during or after processing and no
-- recovery records were manually staged.
--
-- Non-zero stream counts may indicate new pending
-- records rather than a processing failure.
--
-- Non-empty staging tables require investigation
-- when no processing or recovery operation is active.


WITH PROCESSING_COUNTS AS
(
    SELECT
        'CUSTOMERS' AS DATASET,
        (SELECT COUNT(*) FROM BRONZE.STREAM_CUSTOMERS)
            AS STREAM_COUNT,
        (SELECT COUNT(*) FROM UTILS.STG_CUSTOMERS)
            AS STAGING_COUNT

    UNION ALL

    SELECT
        'PLANS',
        (SELECT COUNT(*) FROM BRONZE.STREAM_PLANS),
        (SELECT COUNT(*) FROM UTILS.STG_PLANS)

    UNION ALL

    SELECT
        'SUBSCRIPTIONS',
        (SELECT COUNT(*) FROM BRONZE.STREAM_SUBSCRIPTIONS),
        (SELECT COUNT(*) FROM UTILS.STG_SUBSCRIPTIONS)

    UNION ALL

    SELECT
        'INVOICES',
        (SELECT COUNT(*) FROM BRONZE.STREAM_INVOICES),
        (SELECT COUNT(*) FROM UTILS.STG_INVOICES)

    UNION ALL

    SELECT
        'PAYMENTS',
        (SELECT COUNT(*) FROM BRONZE.STREAM_PAYMENTS),
        (SELECT COUNT(*) FROM UTILS.STG_PAYMENTS)

    UNION ALL

    SELECT
        'PRODUCT_USAGE',
        (SELECT COUNT(*) FROM BRONZE.STREAM_PRODUCT_USAGE),
        (SELECT COUNT(*) FROM UTILS.STG_PRODUCT_USAGE)

    UNION ALL

    SELECT
        'SUPPORT_TICKETS',
        (SELECT COUNT(*) FROM BRONZE.STREAM_SUPPORT_TICKETS),
        (SELECT COUNT(*) FROM UTILS.STG_SUPPORT_TICKETS)
)

SELECT
    DATASET,
    STREAM_COUNT,
    STAGING_COUNT,

    CASE
        WHEN STAGING_COUNT > 0
            THEN 'STAGING_REVIEW_REQUIRED'

        WHEN STREAM_COUNT > 0
            THEN 'PENDING_STREAM_RECORDS'

        ELSE 'EMPTY'

    END AS CLEANUP_STATUS

FROM PROCESSING_COUNTS

ORDER BY DATASET;


-- =============================================================================
-- SECTION 14: VERIFY SUBSCRIPTION HISTORY CONSISTENCY
-- =============================================================================

-- Compare current Silver subscription records against
-- their latest retained historical versions.
--
-- Latest version precedence:
--   1. Source update timestamp.
--   2. Ingestion scan timestamp.
--
-- FULL OUTER JOIN detects subscriptions missing from
-- either current state or retained history.
--
-- IS DISTINCT FROM provides NULL-safe comparisons,
-- including nullable cancellation dates.
--
-- Expected result: zero rows.
--
-- This check verifies consistency between current
-- subscription state and the latest retained version.
--
-- It does not prove that all earlier historical
-- subscription versions were available or captured.


WITH LATEST_VERSION AS
(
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
        SCAN_TIME

    FROM SILVER.SUBSCRIPTION_VERSIONS

    QUALIFY ROW_NUMBER() OVER
    (
        PARTITION BY SUBSCRIPTION_ID

        ORDER BY
            UPDATED_AT DESC,
            SCAN_TIME DESC
    ) = 1
)

SELECT
    COALESCE(
        T.SUBSCRIPTION_ID,
        S.SUBSCRIPTION_ID
    ) AS SUBSCRIPTION_ID,

    T.CUSTOMER_ID AS CURRENT_CUSTOMER,
    S.CUSTOMER_ID AS HISTORY_CUSTOMER,

    T.PLAN_ID AS CURRENT_PLAN,
    S.PLAN_ID AS HISTORY_PLAN,

    T.START_DATE AS CURRENT_START_DATE,
    S.START_DATE AS HISTORY_START_DATE,

    T.CANCELLATION_DATE AS CURRENT_CANCELLATION_DATE,
    S.CANCELLATION_DATE AS HISTORY_CANCELLATION_DATE,

    T.MONTHLY_AMOUNT AS CURRENT_AMOUNT,
    S.MONTHLY_AMOUNT AS HISTORY_AMOUNT,

    T.CURRENCY AS CURRENT_CURRENCY,
    S.CURRENCY AS HISTORY_CURRENCY,

    T.SUBSCRIPTION_STATUS AS CURRENT_STATUS,
    S.SUBSCRIPTION_STATUS AS HISTORY_STATUS,

    T.UPDATED_AT AS CURRENT_UPDATED_AT,
    S.UPDATED_AT AS HISTORY_UPDATED_AT,

    CASE
        WHEN T.SUBSCRIPTION_ID IS NULL
            THEN 'MISSING_CURRENT_RECORD'

        WHEN S.SUBSCRIPTION_ID IS NULL
            THEN 'MISSING_HISTORY_RECORD'

        ELSE 'BUSINESS_VALUE_MISMATCH'

    END AS VALIDATION_STATUS

FROM SILVER.SUBSCRIPTIONS T

FULL OUTER JOIN LATEST_VERSION S
    ON T.SUBSCRIPTION_ID = S.SUBSCRIPTION_ID

WHERE T.SUBSCRIPTION_ID IS NULL
   OR S.SUBSCRIPTION_ID IS NULL

   OR T.CUSTOMER_ID
       IS DISTINCT FROM S.CUSTOMER_ID

   OR T.PLAN_ID
       IS DISTINCT FROM S.PLAN_ID

   OR T.START_DATE
       IS DISTINCT FROM S.START_DATE

   OR T.CANCELLATION_DATE
       IS DISTINCT FROM S.CANCELLATION_DATE

   OR T.MONTHLY_AMOUNT
       IS DISTINCT FROM S.MONTHLY_AMOUNT

   OR T.CURRENCY
       IS DISTINCT FROM S.CURRENCY

   OR T.SUBSCRIPTION_STATUS
       IS DISTINCT FROM S.SUBSCRIPTION_STATUS

   OR T.UPDATED_AT
       IS DISTINCT FROM S.UPDATED_AT

ORDER BY SUBSCRIPTION_ID;


-- =============================================================================
-- SECTION 15: VERIFY SUBSCRIPTION VERSION UNIQUENESS
-- =============================================================================

-- Each retained subscription version should be unique
-- by subscription ID and source update timestamp.
--
-- This diagnostic complements the current-state
-- consistency check.
--
-- Expected result: zero rows.


SELECT
    SUBSCRIPTION_ID,
    UPDATED_AT,
    COUNT(*) AS VERSION_COUNT

FROM SILVER.SUBSCRIPTION_VERSIONS

GROUP BY
    SUBSCRIPTION_ID,
    UPDATED_AT

HAVING COUNT(*) > 1;


-- =============================================================================
-- SECTION 16: DOWNSTREAM PROCESSING NOTES
-- =============================================================================

-- Successful completion of the Snowflake Task Graph
-- confirms completion of the incremental processing
-- workflow for that graph execution.
--
-- It does not automatically confirm completion of:
--
--   - Gold Dynamic Table refreshes.
--   - dbt incremental model builds.
--   - dbt snapshot execution.
--   - dbt data quality tests.
--   - Dashboard data refresh.
--
-- Gold Dynamic Tables refresh independently according
-- to their configured target lag and dependencies.
--
-- The dbt production workflow is executed separately.
--
-- Verify downstream freshness and data consistency
-- before reporting updated business metrics.


-- =============================================================================
-- END OF SCRIPT
-- =============================================================================