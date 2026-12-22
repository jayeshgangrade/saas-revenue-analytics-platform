-- ============================================================
-- PROJECT: SaaS Revenue & Customer Intelligence Platform
-- MODULE: dbt Development Testing and Validation
--
-- PURPOSE:
--   1. Verify dbt model materialization.
--   2. Validate incremental payment processing.
--   3. Reconcile Silver and dbt datasets.
--   4. Inspect dbt test failure records.
--   5. Validate seed-based regional mapping.
--   6. Verify subscription snapshot history.
--   7. Investigate source data quality issues.
--
-- IMPORTANT:
--   These SQL queries complement native dbt tests.
--   They do not replace executing dbt build or dbt test.
--
--   Administrative access is used for cross-layer
--   diagnostics involving Bronze, Silver and Audit.
-- ============================================================


USE ROLE ACCOUNTADMIN;
USE WAREHOUSE TRANSFORM_WH;
USE DATABASE SAAS_ANALYTICS_DB;
USE SCHEMA DBT_DEV;


-- ============================================================
-- SECTION 1: VERIFY dbt MODEL MATERIALIZATION
-- ============================================================

-- Inspect development views.

SHOW VIEWS IN SCHEMA SAAS_ANALYTICS_DB.DBT_DEV;


-- Inspect materialized tables, seeds and snapshots.

SHOW TABLES IN SCHEMA SAAS_ANALYTICS_DB.DBT_DEV;


-- ============================================================
-- SECTION 2: VERIFY INTERMEDIATE MODELS
-- ============================================================

-- Inspect joined customer and subscription records.

SELECT *
FROM SAAS_ANALYTICS_DB.DBT_DEV.INT_CUSTOMER_SUBSCRIPTIONS
LIMIT 10;


-- ============================================================
-- SECTION 3: VERIFY CUSTOMER REVENUE MODEL
-- ============================================================

SELECT *
FROM SAAS_ANALYTICS_DB.DBT_DEV.FCT_CUSTOMER_REVENUE
LIMIT 10;


-- ============================================================
-- SECTION 4: VALIDATE INCREMENTAL PAYMENT MODEL
-- ============================================================

-- Compare source and target record counts and processing
-- watermarks.
--
-- Execute after the dbt incremental model has completed.
--
-- Temporary differences can occur when Silver contains
-- records that have not yet been processed by dbt.

SELECT
    'SILVER' AS LAYER,
    COUNT(*) AS RECORD_COUNT,
    MAX(PROCESSED_AT) AS MAX_PROCESSED_AT

FROM SAAS_ANALYTICS_DB.SILVER.PAYMENTS

UNION ALL

SELECT
    'DBT',
    COUNT(*),
    MAX(PROCESSED_AT)

FROM SAAS_ANALYTICS_DB.DBT_DEV.FCT_PAYMENTS;


-- ============================================================
-- SECTION 5: ESTIMATE INCREMENTAL PROCESSING VOLUME
-- ============================================================

-- The payment fact model uses a configurable lookback
-- window to include recently processed records.
--
-- The project configuration uses a one-day lookback.
--
-- This diagnostic estimates the source records selected
-- during an incremental run.
--
-- Selected rows may include existing payment records
-- that will be matched during MERGE processing.
--
-- This count does not represent new insertions alone.

WITH TARGET_WATERMARK AS
(
    SELECT
        MAX(PROCESSED_AT) AS MAX_PROCESSED_AT
    FROM SAAS_ANALYTICS_DB.DBT_DEV.FCT_PAYMENTS
)

SELECT
    COUNT(*) AS EXPECTED_INCREMENTAL_RECORDS

FROM SAAS_ANALYTICS_DB.SILVER.PAYMENTS S

CROSS JOIN TARGET_WATERMARK T

WHERE S.PROCESSED_AT >=
    DATEADD('day', -1, T.MAX_PROCESSED_AT);


-- ============================================================
-- SECTION 6: VERIFY PAYMENT BUSINESS KEY UNIQUENESS
-- ============================================================

-- Expected:
--   DUPLICATE_COUNT = 0
--   NULL_KEY_COUNT = 0

SELECT
    COUNT(*) AS TOTAL_RECORDS,

    COUNT(DISTINCT PAYMENT_ID)
        AS UNIQUE_PAYMENTS,

    COUNT(PAYMENT_ID) - COUNT(DISTINCT PAYMENT_ID)
        AS DUPLICATE_COUNT,

    COUNT(*) - COUNT(PAYMENT_ID)
        AS NULL_KEY_COUNT

FROM SAAS_ANALYTICS_DB.DBT_DEV.FCT_PAYMENTS;


-- Identify individual duplicate payment IDs.

SELECT
    PAYMENT_ID,
    COUNT(*) AS RECORD_COUNT

FROM SAAS_ANALYTICS_DB.DBT_DEV.FCT_PAYMENTS

GROUP BY PAYMENT_ID

HAVING COUNT(*) > 1
    OR PAYMENT_ID IS NULL;


-- ============================================================
-- SECTION 7: RECONCILE SILVER AND dbt PAYMENT RECORDS
-- ============================================================

-- Compare individual payment keys and processing timestamps.
--
-- Expected result: Zero rows after a successful dbt build,
-- provided no additional changes have arrived in Silver.

SELECT
    COALESCE(S.PAYMENT_ID, D.PAYMENT_ID)
        AS PAYMENT_ID,

    S.PROCESSED_AT AS SILVER_PROCESSED_AT,

    D.PROCESSED_AT AS DBT_PROCESSED_AT,

    CASE
        WHEN S.PAYMENT_ID IS NULL
            THEN 'MISSING FROM SILVER'

        WHEN D.PAYMENT_ID IS NULL
            THEN 'MISSING FROM DBT'

        ELSE 'PROCESSING TIMESTAMP MISMATCH'
    END AS VALIDATION_STATUS

FROM SAAS_ANALYTICS_DB.SILVER.PAYMENTS S

FULL OUTER JOIN SAAS_ANALYTICS_DB.DBT_DEV.FCT_PAYMENTS D
    ON S.PAYMENT_ID = D.PAYMENT_ID

WHERE S.PAYMENT_ID IS NULL
   OR D.PAYMENT_ID IS NULL
   OR S.PROCESSED_AT IS DISTINCT FROM D.PROCESSED_AT;


-- ============================================================
-- SECTION 8: INSPECT PAYMENT PROCESSING PROCEDURE
-- ============================================================

-- Optional diagnostic for investigating upstream changes
-- affecting the incremental payment fact model.

-- SELECT GET_DDL(
--     'PROCEDURE',
--     'SAAS_ANALYTICS_DB.UTILS.SP_PROCESS_PAYMENTS()'
-- );


-- ============================================================
-- SECTION 9: INVESTIGATE PAYMENT DATE REJECTIONS
-- ============================================================

-- Inspect records rejected by the upstream data quality
-- rules because their payment date was classified as future.
--
-- This diagnostic is useful when investigating differences
-- between source timestamps and the Snowflake session date.
--
-- No specific source filename is required.

SELECT
    RAW_DATA:payment_id::VARCHAR AS PAYMENT_ID,

    RAW_DATA:payment_date::VARCHAR AS RAW_PAYMENT_DATE,

    SOURCE_FILE,
    REJECTION_REASON,
    REJECTED_AT,

    CURRENT_DATE() AS SESSION_DATE,

    TO_DATE(
        CONVERT_TIMEZONE('UTC', CURRENT_TIMESTAMP())
    ) AS UTC_DATE

FROM SAAS_ANALYTICS_DB.AUDIT.REJECTED_PAYMENTS

WHERE REJECTION_REASON = 'Future payment date'

ORDER BY REJECTED_AT DESC

LIMIT 20;


-- ============================================================
-- SECTION 10: VERIFY PAYMENT PERFORMANCE MODEL
-- ============================================================

SELECT *

FROM SAAS_ANALYTICS_DB.DBT_DEV.FCT_PAYMENT_PERFORMANCE

ORDER BY PAYMENT_MONTH DESC;


-- ============================================================
-- SECTION 11: VERIFY PLAN REVENUE MODEL
-- ============================================================

-- Inspect revenue columns generated by the dbt model.

SELECT *
FROM SAAS_ANALYTICS_DB.DBT_DEV.FCT_REVENUE_BY_PLAN;


-- ============================================================
-- SECTION 12: VERIFY dbt TEST FAILURE AUDIT SCHEMA
-- ============================================================

-- Tests configured to store failing records may create
-- diagnostic tables within this schema.
--
-- The presence of a failure table alone does not prove
-- that a test currently has failing records.
--
-- Review table contents and dbt test execution results.

SHOW TABLES IN SCHEMA
    SAAS_ANALYTICS_DB.DBT_DEV_DBT_TEST__AUDIT;


-- ============================================================
-- SECTION 13: VERIFY COUNTRY-REGION SEED
-- ============================================================

-- The dbt seed provides a reusable geographical
-- reference mapping.

SELECT *

FROM SAAS_ANALYTICS_DB.DBT_DEV.COUNTRY_REGION

ORDER BY COUNTRY;


-- Verify that each country has only one mapping.

SELECT
    COUNTRY,
    COUNT(*) AS MAPPING_COUNT

FROM SAAS_ANALYTICS_DB.DBT_DEV.COUNTRY_REGION

GROUP BY COUNTRY

HAVING COUNT(*) > 1
    OR COUNTRY IS NULL;


-- ============================================================
-- SECTION 14: IDENTIFY UNMAPPED CUSTOMER COUNTRIES
-- ============================================================

-- Countries missing from the reference seed require
-- investigation or mapping updates.

SELECT
    C.COUNTRY,

    COUNT(*) AS CUSTOMER_COUNT

FROM SAAS_ANALYTICS_DB.DBT_DEV.STG_CUSTOMERS C

LEFT JOIN SAAS_ANALYTICS_DB.DBT_DEV.COUNTRY_REGION R
    ON C.COUNTRY = R.COUNTRY

WHERE R.COUNTRY IS NULL

GROUP BY C.COUNTRY

ORDER BY CUSTOMER_COUNT DESC;


-- ============================================================
-- SECTION 15: VERIFY REGIONAL REVENUE MODEL
-- ============================================================

SELECT *

FROM SAAS_ANALYTICS_DB.DBT_DEV.FCT_REGIONAL_REVENUE

ORDER BY MRR DESC;


-- Inspect country distribution before regional aggregation.

SELECT
    COUNTRY,

    COUNT(*) AS SUBSCRIPTION_COUNT

FROM SAAS_ANALYTICS_DB.DBT_DEV.INT_CUSTOMER_SUBSCRIPTIONS

GROUP BY COUNTRY

ORDER BY SUBSCRIPTION_COUNT DESC;


-- ============================================================
-- SECTION 16: INSPECT SUBSCRIPTION SNAPSHOT
-- ============================================================

-- The dbt snapshot captures subscription versions observed
-- during snapshot execution.
--
-- It is separate from the historical version table
-- maintained by the Snowflake incremental pipeline.

SELECT *

FROM SAAS_ANALYTICS_DB.DBT_DEV.SNAPSHOT_SUBSCRIPTIONS

LIMIT 10;


-- ============================================================
-- SECTION 17: VERIFY SNAPSHOT VERSION COUNTS
-- ============================================================

SELECT
    COUNT(*) AS TOTAL_RECORDS,

    COUNT(DISTINCT SUBSCRIPTION_ID)
        AS UNIQUE_SUBSCRIPTIONS,

    COALESCE(
        COUNT_IF(DBT_VALID_TO IS NULL), 0
    ) AS CURRENT_VERSIONS,

    COALESCE(
        COUNT_IF(DBT_VALID_TO IS NOT NULL), 0
    ) AS HISTORICAL_VERSIONS

FROM SAAS_ANALYTICS_DB.DBT_DEV.SNAPSHOT_SUBSCRIPTIONS;


-- ============================================================
-- SECTION 18: VALIDATE SNAPSHOT BUSINESS KEYS
-- ============================================================

-- Each subscription should have only one open snapshot
-- version under the project's snapshot configuration.
--
-- Expected result: Zero rows.

SELECT
    SUBSCRIPTION_ID,

    SUM(
        IFF(DBT_VALID_TO IS NULL, 1, 0)
    ) AS CURRENT_VERSION_COUNT

FROM SAAS_ANALYTICS_DB.DBT_DEV.SNAPSHOT_SUBSCRIPTIONS

GROUP BY SUBSCRIPTION_ID

HAVING SUM(
    IFF(DBT_VALID_TO IS NULL, 1, 0)
) <> 1

OR SUBSCRIPTION_ID IS NULL;


-- ============================================================
-- SECTION 19: VERIFY SNAPSHOT VALIDITY INTERVALS
-- ============================================================

-- Expected result: Zero rows.

SELECT
    SUBSCRIPTION_ID,
    DBT_VALID_FROM,
    DBT_VALID_TO

FROM SAAS_ANALYTICS_DB.DBT_DEV.SNAPSHOT_SUBSCRIPTIONS

WHERE DBT_VALID_FROM IS NULL
   OR DBT_VALID_TO <= DBT_VALID_FROM;


-- ============================================================
-- SECTION 20: VERIFY SESSION AND UTC TIMESTAMPS
-- ============================================================

-- Used during investigation of timestamp-related
-- validation failures.

SELECT
    CURRENT_TIMESTAMP() AS SESSION_TIMESTAMP,

    CURRENT_DATE() AS SESSION_DATE,

    CONVERT_TIMEZONE(
        'UTC', CURRENT_TIMESTAMP()
    ) AS UTC_TIMESTAMP,

    TO_DATE(
        CONVERT_TIMEZONE('UTC', CURRENT_TIMESTAMP())
    ) AS UTC_DATE;


-- ============================================================
-- SECTION 21: VERIFY CURRENT SILVER SUBSCRIPTION STATE
-- ============================================================

SELECT
    COUNT(*) AS TOTAL_SUBSCRIPTIONS,

    COUNT(DISTINCT SUBSCRIPTION_ID)
        AS UNIQUE_SUBSCRIPTIONS,

    MAX(UPDATED_AT) AS LATEST_UPDATE

FROM SAAS_ANALYTICS_DB.SILVER.SUBSCRIPTIONS;


-- ============================================================
-- SECTION 22: INSPECT LATEST INCREMENTAL SUBSCRIPTION FILE
-- ============================================================

-- Identify duplicate business keys within the latest
-- ingested incremental subscription file.
--
-- Repeated subscription IDs may represent legitimate
-- updates rather than duplicate source versions.

SELECT
    SOURCE_FILE,

    COUNT(*) AS TOTAL_RECORDS,

    COUNT(DISTINCT SUBSCRIPTION_ID)
        AS UNIQUE_IDS,

    MAX(SCAN_TIME) AS LATEST_SCAN_TIME

FROM SAAS_ANALYTICS_DB.BRONZE.RAW_SUBSCRIPTIONS

WHERE SOURCE_FILE LIKE '%subscriptions_incremental%'

GROUP BY SOURCE_FILE

ORDER BY MAX(SCAN_TIME) DESC

LIMIT 1;


-- ============================================================
-- SECTION 23: INVESTIGATE SUBSCRIPTION REJECTIONS
-- ============================================================

-- Summarize recurring subscription rejection reasons.
--
-- Audit records represent cumulative rejection history.
-- A rejected record may subsequently have been recovered.

SELECT
    REJECTION_REASON,

    COUNT(*) AS REJECTED_RECORDS,

    MIN(REJECTED_AT) AS FIRST_REJECTION,

    MAX(REJECTED_AT) AS LATEST_REJECTION

FROM SAAS_ANALYTICS_DB.AUDIT.REJECTED_SUBSCRIPTIONS

GROUP BY REJECTION_REASON

ORDER BY REJECTED_RECORDS DESC;


-- ============================================================
-- SECTION 24: INVESTIGATE MISSING CUSTOMER DEPENDENCIES
-- ============================================================

-- Identify subscriptions rejected because their customer
-- was unavailable during validation.
--
-- Compare historical rejection records against the
-- current Silver customer and subscription tables.
--
-- The presence of a current Silver record does not by
-- itself prove that every rejected source version
-- was successfully recovered.

SELECT
    TRY_TO_NUMBER(R.SUBSCRIPTION_ID)
        AS SUBSCRIPTION_ID,

    TRY_TO_NUMBER(R.CUSTOMER_ID)
        AS CUSTOMER_ID,

    R.REJECTION_REASON,
    R.SOURCE_FILE,
    R.REJECTED_AT,

    CASE
        WHEN C.CUSTOMER_ID IS NULL
            THEN 'CUSTOMER CURRENTLY MISSING'

        ELSE 'CUSTOMER CURRENTLY AVAILABLE'
    END AS CUSTOMER_STATE,

    CASE
        WHEN S.SUBSCRIPTION_ID IS NULL
            THEN 'SUBSCRIPTION CURRENTLY MISSING'

        ELSE 'SUBSCRIPTION CURRENTLY AVAILABLE'
    END AS SUBSCRIPTION_STATE

FROM SAAS_ANALYTICS_DB.AUDIT.REJECTED_SUBSCRIPTIONS R

LEFT JOIN SAAS_ANALYTICS_DB.SILVER.CUSTOMERS C
    ON TRY_TO_NUMBER(R.CUSTOMER_ID) = C.CUSTOMER_ID

LEFT JOIN SAAS_ANALYTICS_DB.SILVER.SUBSCRIPTIONS S
    ON TRY_TO_NUMBER(R.SUBSCRIPTION_ID) = S.SUBSCRIPTION_ID

WHERE R.REJECTION_REASON = 'Customer does not exist'

ORDER BY R.REJECTED_AT DESC

LIMIT 100;


-- ============================================================
-- SECTION 25: OPTIONAL RECORD-LEVEL INVESTIGATION
-- ============================================================

-- Replace the identifier placeholders with appropriate
-- synthetic record IDs when investigating a specific issue.

-- Inspect the current subscription.

/*

SELECT *
FROM SAAS_ANALYTICS_DB.SILVER.SUBSCRIPTIONS
WHERE SUBSCRIPTION_ID = <SUBSCRIPTION_ID>;

*/


-- Inspect the customer's rejection history.

/*

SELECT *
FROM SAAS_ANALYTICS_DB.AUDIT.REJECTED_CUSTOMERS
WHERE TRY_TO_NUMBER(CUSTOMER_ID) = <CUSTOMER_ID>
ORDER BY REJECTED_AT;

*/


-- Inspect the subscription's complete rejection history.

/*

SELECT *
FROM SAAS_ANALYTICS_DB.AUDIT.REJECTED_SUBSCRIPTIONS
WHERE TRY_TO_NUMBER(SUBSCRIPTION_ID) = <SUBSCRIPTION_ID>
ORDER BY REJECTED_AT;

*/


-- ============================================================
-- SECTION 26: POST-RECOVERY SNAPSHOT RECONCILIATION
-- ============================================================

-- Compare Silver subscription coverage against the
-- current snapshot after completing recovery and a
-- subsequent successful dbt snapshot execution.
--
-- Run both processes before interpreting discrepancies.

WITH CURRENT_SNAPSHOT AS
(
    SELECT
        SUBSCRIPTION_ID

    FROM SAAS_ANALYTICS_DB.DBT_DEV.SNAPSHOT_SUBSCRIPTIONS

    WHERE DBT_VALID_TO IS NULL
)

SELECT
    COALESCE(S.SUBSCRIPTION_ID, D.SUBSCRIPTION_ID)
        AS SUBSCRIPTION_ID,

    CASE
        WHEN S.SUBSCRIPTION_ID IS NULL
            THEN 'MISSING FROM SILVER'

        WHEN D.SUBSCRIPTION_ID IS NULL
            THEN 'MISSING FROM SNAPSHOT'
    END AS VALIDATION_STATUS

FROM SAAS_ANALYTICS_DB.SILVER.SUBSCRIPTIONS S

FULL OUTER JOIN CURRENT_SNAPSHOT D
    ON S.SUBSCRIPTION_ID = D.SUBSCRIPTION_ID

WHERE S.SUBSCRIPTION_ID IS NULL
   OR D.SUBSCRIPTION_ID IS NULL;


-- ============================================================
-- SECTION 27: VALIDATION ASSUMPTIONS AND LIMITATIONS
-- ============================================================

-- 1. dbt EXECUTION
--
--    These queries complement model execution and native
--    dbt data tests.
--
--    Execute the configured dbt commands or Cloud jobs
--    separately.


-- 2. INCREMENTAL PROCESSING
--
--    The payment model uses PROCESSED_AT to identify
--    recently processed source records.
--
--    The lookback diagnostic assumes an initialized,
--    non-empty target and the configured one-day window.
--
--    Incremental source selection does not necessarily
--    equal the number of newly inserted records.


-- 3. SNAPSHOT HISTORY
--
--    dbt snapshots preserve source states observed
--    during snapshot execution.
--
--    They cannot independently reconstruct source
--    versions that were never observed.


-- 4. REJECTED RECORD RECOVERY
--
--    Audit tables retain historical rejection records.
--
--    Recovery does not necessarily remove previous
--    rejection history.


-- 5. ENVIRONMENT CONSISTENCY
--
--    Source-to-target reconciliation should be performed
--    after successful dbt execution and while the source
--    data is stable.


-- ============================================================
-- END OF dbt DEVELOPMENT TESTING AND VALIDATION
-- ============================================================