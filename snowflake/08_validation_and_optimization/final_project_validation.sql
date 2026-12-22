-- ============================================================
-- PROJECT: SaaS Revenue & Customer Intelligence Platform
-- MODULE: Final End-to-End Project Validation
--
-- PURPOSE:
--   1. Verify deployed data platform objects.
--   2. Validate Silver business key uniqueness.
--   3. Verify referential integrity.
--   4. Validate SCD Type 2 subscription history.
--   5. Verify CDC and orchestration infrastructure.
--   6. Reconcile current recurring revenue.
--   7. Reconcile payment performance metrics.
--   8. Reconcile historical monthly revenue.
--
-- PREREQUISITES:
--   - Incremental Task Graph processing has completed.
--   - Dynamic Tables have refreshed.
--   - Required dbt production models have completed.
--   - Source data remains stable during reconciliation.
--
-- IMPORTANT:
--   This script performs read-only validation.
--
--   Passing consistency checks does not independently
--   establish complete historical source coverage.
-- ============================================================


USE ROLE ACCOUNTADMIN;
USE DATABASE SAAS_ANALYTICS_DB;
USE WAREHOUSE TRANSFORM_WH;


-- ============================================================
-- SECTION 1: DATA PLATFORM INVENTORY
-- ============================================================

-- Inspect deployed tables and views across architectural
-- layers and dbt environments.
--
-- Metadata row counts may not be populated for views.

SELECT
    TABLE_SCHEMA,
    TABLE_NAME,
    TABLE_TYPE,
    ROW_COUNT

FROM SAAS_ANALYTICS_DB.INFORMATION_SCHEMA.TABLES

WHERE TABLE_SCHEMA IN
(
    'BRONZE',
    'SILVER',
    'GOLD',
    'UTILS',
    'AUDIT',
    'DBT_DEV',
    'DBT_PROD'
)

ORDER BY
    TABLE_SCHEMA,
    TABLE_NAME;


-- ============================================================
-- SECTION 2: VALIDATE SILVER BUSINESS KEY UNIQUENESS
-- ============================================================

-- Expected:
--   DUPLICATE_COUNT = 0
--   NULL_KEY_COUNT = 0
--
-- Validate all seven Silver business entities.

SELECT
    'CUSTOMERS' AS ENTITY,

    COUNT(*) AS TOTAL_RECORDS,

    COUNT(DISTINCT CUSTOMER_ID) AS UNIQUE_KEYS,

    COUNT(CUSTOMER_ID) - COUNT(DISTINCT CUSTOMER_ID)
        AS DUPLICATE_COUNT,

    COUNT(*) - COUNT(CUSTOMER_ID)
        AS NULL_KEY_COUNT

FROM SILVER.CUSTOMERS

UNION ALL

SELECT
    'PLANS',
    COUNT(*),
    COUNT(DISTINCT PLAN_ID),
    COUNT(PLAN_ID) - COUNT(DISTINCT PLAN_ID),
    COUNT(*) - COUNT(PLAN_ID)

FROM SILVER.PLANS

UNION ALL

SELECT
    'SUBSCRIPTIONS',
    COUNT(*),
    COUNT(DISTINCT SUBSCRIPTION_ID),
    COUNT(SUBSCRIPTION_ID) - COUNT(DISTINCT SUBSCRIPTION_ID),
    COUNT(*) - COUNT(SUBSCRIPTION_ID)

FROM SILVER.SUBSCRIPTIONS

UNION ALL

SELECT
    'INVOICES',
    COUNT(*),
    COUNT(DISTINCT INVOICE_ID),
    COUNT(INVOICE_ID) - COUNT(DISTINCT INVOICE_ID),
    COUNT(*) - COUNT(INVOICE_ID)

FROM SILVER.INVOICES

UNION ALL

SELECT
    'PAYMENTS',
    COUNT(*),
    COUNT(DISTINCT PAYMENT_ID),
    COUNT(PAYMENT_ID) - COUNT(DISTINCT PAYMENT_ID),
    COUNT(*) - COUNT(PAYMENT_ID)

FROM SILVER.PAYMENTS

UNION ALL

SELECT
    'PRODUCT_USAGE',
    COUNT(*),
    COUNT(DISTINCT EVENT_ID),
    COUNT(EVENT_ID) - COUNT(DISTINCT EVENT_ID),
    COUNT(*) - COUNT(EVENT_ID)

FROM SILVER.PRODUCT_USAGE

UNION ALL

SELECT
    'SUPPORT_TICKETS',
    COUNT(*),
    COUNT(DISTINCT TICKET_ID),
    COUNT(TICKET_ID) - COUNT(DISTINCT TICKET_ID),
    COUNT(*) - COUNT(TICKET_ID)

FROM SILVER.SUPPORT_TICKETS;


-- ============================================================
-- SECTION 3: VALIDATE SILVER REFERENTIAL INTEGRITY
-- ============================================================

-- Expected result: Zero orphan records for every
-- required parent-child relationship.

SELECT
    'Subscription -> Customer' AS RELATIONSHIP,

    COUNT(*) AS ORPHAN_COUNT

FROM SILVER.SUBSCRIPTIONS S

LEFT JOIN SILVER.CUSTOMERS C
    ON S.CUSTOMER_ID = C.CUSTOMER_ID

WHERE C.CUSTOMER_ID IS NULL

UNION ALL

SELECT
    'Subscription -> Plan',

    COUNT(*)

FROM SILVER.SUBSCRIPTIONS S

LEFT JOIN SILVER.PLANS P
    ON S.PLAN_ID = P.PLAN_ID

WHERE P.PLAN_ID IS NULL

UNION ALL

SELECT
    'Invoice -> Subscription',

    COUNT(*)

FROM SILVER.INVOICES I

LEFT JOIN SILVER.SUBSCRIPTIONS S
    ON I.SUBSCRIPTION_ID = S.SUBSCRIPTION_ID

WHERE S.SUBSCRIPTION_ID IS NULL

UNION ALL

SELECT
    'Invoice -> Customer',

    COUNT(*)

FROM SILVER.INVOICES I

LEFT JOIN SILVER.CUSTOMERS C
    ON I.CUSTOMER_ID = C.CUSTOMER_ID

WHERE C.CUSTOMER_ID IS NULL

UNION ALL

SELECT
    'Invoice -> Plan',

    COUNT(*)

FROM SILVER.INVOICES I

LEFT JOIN SILVER.PLANS P
    ON I.PLAN_ID = P.PLAN_ID

WHERE P.PLAN_ID IS NULL

UNION ALL

SELECT
    'Payment -> Invoice',

    COUNT(*)

FROM SILVER.PAYMENTS P

LEFT JOIN SILVER.INVOICES I
    ON P.INVOICE_ID = I.INVOICE_ID

WHERE I.INVOICE_ID IS NULL

UNION ALL

SELECT
    'Payment -> Customer',

    COUNT(*)

FROM SILVER.PAYMENTS P

LEFT JOIN SILVER.CUSTOMERS C
    ON P.CUSTOMER_ID = C.CUSTOMER_ID

WHERE C.CUSTOMER_ID IS NULL

UNION ALL

SELECT
    'Product Usage -> Customer',

    COUNT(*)

FROM SILVER.PRODUCT_USAGE U

LEFT JOIN SILVER.CUSTOMERS C
    ON U.CUSTOMER_ID = C.CUSTOMER_ID

WHERE C.CUSTOMER_ID IS NULL

UNION ALL

SELECT
    'Product Usage -> Subscription',

    COUNT(*)

FROM SILVER.PRODUCT_USAGE U

LEFT JOIN SILVER.SUBSCRIPTIONS S
    ON U.SUBSCRIPTION_ID = S.SUBSCRIPTION_ID

WHERE S.SUBSCRIPTION_ID IS NULL

UNION ALL

SELECT
    'Support Ticket -> Customer',

    COUNT(*)

FROM SILVER.SUPPORT_TICKETS T

LEFT JOIN SILVER.CUSTOMERS C
    ON T.CUSTOMER_ID = C.CUSTOMER_ID

WHERE C.CUSTOMER_ID IS NULL;


-- ============================================================
-- SECTION 4: VALIDATE CROSS-ENTITY BUSINESS CONSISTENCY
-- ============================================================

-- Confirm that related records reference the correct
-- business entities rather than merely existing keys.
--
-- Expected result: Zero issues.

SELECT
    'Invoice customer differs from subscription owner'
        AS CHECK_NAME,

    COUNT(*) AS ISSUE_COUNT

FROM SILVER.INVOICES I

INNER JOIN SILVER.SUBSCRIPTIONS S
    ON I.SUBSCRIPTION_ID = S.SUBSCRIPTION_ID

WHERE I.CUSTOMER_ID IS DISTINCT FROM S.CUSTOMER_ID

UNION ALL

SELECT
    'Payment customer differs from invoice owner',

    COUNT(*)

FROM SILVER.PAYMENTS P

INNER JOIN SILVER.INVOICES I
    ON P.INVOICE_ID = I.INVOICE_ID

WHERE P.CUSTOMER_ID IS DISTINCT FROM I.CUSTOMER_ID

UNION ALL

SELECT
    'Payment currency differs from invoice currency',

    COUNT(*)

FROM SILVER.PAYMENTS P

INNER JOIN SILVER.INVOICES I
    ON P.INVOICE_ID = I.INVOICE_ID

WHERE P.CURRENCY IS DISTINCT FROM I.CURRENCY

UNION ALL

SELECT
    'Usage customer differs from subscription owner',

    COUNT(*)

FROM SILVER.PRODUCT_USAGE U

INNER JOIN SILVER.SUBSCRIPTIONS S
    ON U.SUBSCRIPTION_ID = S.SUBSCRIPTION_ID

WHERE U.CUSTOMER_ID IS DISTINCT FROM S.CUSTOMER_ID;


-- ============================================================
-- SECTION 5: VALIDATE SCD TYPE 2 SUBSCRIPTION HISTORY
-- ============================================================

-- Expected result: Zero violations for every check.


-- CHECK 1: Exactly one current version per subscription.

SELECT
    'Invalid current version count' AS CHECK_NAME,

    COUNT(*) AS VIOLATION_COUNT

FROM
(
    SELECT SUBSCRIPTION_ID

    FROM GOLD.DIM_SUBSCRIPTION_HISTORY

    GROUP BY SUBSCRIPTION_ID

    HAVING SUM(IFF(IS_CURRENT, 1, 0)) <> 1
)

UNION ALL


-- CHECK 2: Duplicate or NULL surrogate keys.

SELECT
    'Duplicate or NULL historical keys',

    COUNT(*) - COUNT(DISTINCT SUBSCRIPTION_SK)

FROM GOLD.DIM_SUBSCRIPTION_HISTORY

UNION ALL


-- CHECK 3: Invalid validity intervals.

SELECT
    'Invalid historical validity periods',

    COUNT(*)

FROM GOLD.DIM_SUBSCRIPTION_HISTORY

WHERE VALID_FROM IS NULL
   OR VALID_TO <= VALID_FROM

UNION ALL


-- CHECK 4: Incorrect current-version flags.

SELECT
    'Incorrect current flags',

    COUNT(*)

FROM GOLD.DIM_SUBSCRIPTION_HISTORY

WHERE IS_CURRENT IS NULL

   OR (
        IS_CURRENT = TRUE
        AND VALID_TO IS NOT NULL
   )

   OR (
        IS_CURRENT = FALSE
        AND VALID_TO IS NULL
   )

UNION ALL


-- CHECK 5: Missing subscription history.

SELECT
    'Missing subscription history',

    COUNT(*)

FROM SILVER.SUBSCRIPTIONS S

WHERE NOT EXISTS
(
    SELECT 1

    FROM GOLD.DIM_SUBSCRIPTION_HISTORY H

    WHERE H.SUBSCRIPTION_ID = S.SUBSCRIPTION_ID
)

UNION ALL


-- CHECK 6: Duplicate or NULL captured version keys.

SELECT
    'Invalid subscription version keys',

    COUNT(*)

FROM
(
    SELECT
        SUBSCRIPTION_ID,
        UPDATED_AT

    FROM SILVER.SUBSCRIPTION_VERSIONS

    GROUP BY
        SUBSCRIPTION_ID,
        UPDATED_AT

    HAVING COUNT(*) > 1
        OR SUBSCRIPTION_ID IS NULL
        OR UPDATED_AT IS NULL
);


-- ============================================================
-- SECTION 6: RECONCILE CURRENT SUBSCRIPTION HISTORY
-- ============================================================

-- Compare the latest captured historical subscription
-- state against the current Silver record.
--
-- Expected result: Zero rows.

WITH CURRENT_HISTORY AS
(
    SELECT *

    FROM GOLD.DIM_SUBSCRIPTION_HISTORY

    WHERE IS_CURRENT = TRUE
)

SELECT
    COALESCE(S.SUBSCRIPTION_ID, H.SUBSCRIPTION_ID)
        AS SUBSCRIPTION_ID,

    S.UPDATED_AT AS SILVER_UPDATED_AT,

    H.VALID_FROM AS HISTORY_VALID_FROM,

    S.SUBSCRIPTION_STATUS AS SILVER_STATUS,

    H.SUBSCRIPTION_STATUS AS HISTORY_STATUS,

    S.MONTHLY_AMOUNT AS SILVER_AMOUNT,

    H.MONTHLY_AMOUNT AS HISTORY_AMOUNT

FROM SILVER.SUBSCRIPTIONS S

FULL OUTER JOIN CURRENT_HISTORY H

    ON S.SUBSCRIPTION_ID = H.SUBSCRIPTION_ID

WHERE S.SUBSCRIPTION_ID IS NULL
   OR H.SUBSCRIPTION_ID IS NULL
   OR S.CUSTOMER_ID IS DISTINCT FROM H.CUSTOMER_ID
   OR S.PLAN_ID IS DISTINCT FROM H.PLAN_ID
   OR S.START_DATE IS DISTINCT FROM H.START_DATE
   OR S.CANCELLATION_DATE IS DISTINCT FROM H.CANCELLATION_DATE
   OR S.MONTHLY_AMOUNT IS DISTINCT FROM H.MONTHLY_AMOUNT
   OR S.CURRENCY IS DISTINCT FROM H.CURRENCY
   OR S.SUBSCRIPTION_STATUS IS DISTINCT FROM H.SUBSCRIPTION_STATUS
   OR S.UPDATED_AT IS DISTINCT FROM H.VALID_FROM;


-- ============================================================
-- SECTION 7: VERIFY CHANGE DATA CAPTURE STREAMS
-- ============================================================

-- Inspect Stream readiness and potential pending changes.
--
-- Run after successful incremental processing and while
-- no additional Bronze ingestion is occurring.

SELECT
    'CUSTOMERS' AS ENTITY,

    SYSTEM$STREAM_HAS_DATA(
        'SAAS_ANALYTICS_DB.BRONZE.STREAM_CUSTOMERS'
    ) AS HAS_PENDING_DATA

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


-- Inspect Stream existence and staleness information.

SHOW STREAMS IN SCHEMA SAAS_ANALYTICS_DB.BRONZE;


-- ============================================================
-- SECTION 8: VERIFY STREAM AND STAGING CLEANUP
-- ============================================================

-- Expected result:
--   STREAM_COUNT = 0
--   STAGING_COUNT = 0
--
-- Applies when processing is complete and no new source
-- records have arrived.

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
    (SELECT COUNT(*) FROM UTILS.STG_SUPPORT_TICKETS);


-- ============================================================
-- SECTION 9: VERIFY TASK GRAPH CONFIGURATION
-- ============================================================

-- Expected configuration for normal manual orchestration:
--
--   Standalone customer task: SUSPENDED
--   Task Graph root: SUSPENDED
--   Seven processing child tasks: STARTED

SHOW TASKS IN SCHEMA SAAS_ANALYTICS_DB.UTILS;


-- Verify dependency relationships.

SELECT *

FROM TABLE(
    INFORMATION_SCHEMA.TASK_DEPENDENTS(
        TASK_NAME =>
            'SAAS_ANALYTICS_DB.UTILS.TASK_SAAS_PIPELINE_ROOT',
        RECURSIVE => TRUE
    )
);


-- Inspect recent task execution results.

SELECT
    NAME,
    STATE,
    SCHEDULED_TIME,
    QUERY_START_TIME,
    COMPLETED_TIME,
    ERROR_MESSAGE

FROM TABLE(
    INFORMATION_SCHEMA.TASK_HISTORY(
        RESULT_LIMIT => 1000
    )
)

WHERE NAME LIKE 'TASK_SAAS_%'

ORDER BY SCHEDULED_TIME DESC;


-- ============================================================
-- SECTION 10: VERIFY REVENUE MODEL STRUCTURE
-- ============================================================

-- Inspect column names and data types for the Gold
-- Dynamic Table and dbt production revenue fact.

SELECT
    TABLE_SCHEMA,
    TABLE_NAME,
    COLUMN_NAME,
    DATA_TYPE

FROM SAAS_ANALYTICS_DB.INFORMATION_SCHEMA.COLUMNS

WHERE
(
    TABLE_SCHEMA = 'GOLD'
    AND TABLE_NAME = 'DT_COMPANY_REVENUE'
)

OR
(
    TABLE_SCHEMA = 'DBT_PROD'
    AND TABLE_NAME = 'FCT_CUSTOMER_REVENUE'
)

ORDER BY
    TABLE_SCHEMA,
    TABLE_NAME,
    ORDINAL_POSITION;


-- ============================================================
-- SECTION 11: VERIFY DYNAMIC TABLE CONFIGURATION
-- ============================================================

SHOW DYNAMIC TABLES IN SCHEMA GOLD;


-- Inspect recent refresh results before reconciliation.

SELECT
    NAME,
    STATE,
    REFRESH_ACTION,
    DATA_TIMESTAMP,
    REFRESH_START_TIME,
    REFRESH_END_TIME,
    STATE_MESSAGE

FROM TABLE(
    INFORMATION_SCHEMA.DYNAMIC_TABLE_REFRESH_HISTORY(
        NAME_PREFIX => 'SAAS_ANALYTICS_DB.GOLD.',
        RESULT_LIMIT => 20
    )
)

ORDER BY REFRESH_START_TIME DESC;


-- ============================================================
-- SECTION 12: RECONCILE CURRENT SILVER AND dbt REVENUE
-- ============================================================

-- Compare current active subscription counts, MRR
-- and ARR independently for each currency.
--
-- Expected result: PASS for all available currencies.

WITH SILVER_REVENUE AS
(
    SELECT
        CURRENCY,

        COUNT(*) AS ACTIVE_SUBSCRIPTIONS,

        SUM(MONTHLY_AMOUNT) AS MRR,

        SUM(MONTHLY_AMOUNT) * 12 AS ARR

    FROM SILVER.SUBSCRIPTIONS

    WHERE SUBSCRIPTION_STATUS = 'ACTIVE'

    GROUP BY CURRENCY
),

DBT_REVENUE AS
(
    SELECT
        CURRENCY,

        SUM(ACTIVE_SUBSCRIPTIONS)
            AS ACTIVE_SUBSCRIPTIONS,

        SUM(MRR) AS MRR,

        SUM(ARR) AS ARR

    FROM DBT_PROD.FCT_CUSTOMER_REVENUE

    GROUP BY CURRENCY
)

SELECT
    COALESCE(S.CURRENCY, D.CURRENCY) AS CURRENCY,

    S.ACTIVE_SUBSCRIPTIONS AS SILVER_ACTIVE_SUBSCRIPTIONS,

    D.ACTIVE_SUBSCRIPTIONS AS DBT_ACTIVE_SUBSCRIPTIONS,

    S.MRR AS SILVER_MRR,

    D.MRR AS DBT_MRR,

    S.ARR AS SILVER_ARR,

    D.ARR AS DBT_ARR,

    CASE

        WHEN S.CURRENCY IS NOT NULL
         AND D.CURRENCY IS NOT NULL

         AND S.ACTIVE_SUBSCRIPTIONS =
             D.ACTIVE_SUBSCRIPTIONS

         AND S.MRR = D.MRR

         AND S.ARR = D.ARR

        THEN 'PASS'

        ELSE 'FAIL'

    END AS RECONCILIATION_STATUS

FROM SILVER_REVENUE S

FULL OUTER JOIN DBT_REVENUE D
    ON S.CURRENCY = D.CURRENCY

ORDER BY CURRENCY;


-- ============================================================
-- SECTION 13: RECONCILE SILVER AND GOLD CURRENT REVENUE
-- ============================================================

-- DT_COMPANY_REVENUE combines subscription amounts.
--
-- Monetary reconciliation is valid only when all active
-- subscriptions represent a single known currency.
--
-- Compare after the Dynamic Table has refreshed and
-- the Silver source remains stable.

WITH SILVER_REVENUE AS
(
    SELECT
        COUNT(*) AS ACTIVE_SUBSCRIPTIONS,

        COUNT(CURRENCY) AS KNOWN_CURRENCY_COUNT,

        COUNT(DISTINCT CURRENCY)
            AS DISTINCT_CURRENCIES,

        MIN(CURRENCY) AS CURRENCY,

        SUM(MONTHLY_AMOUNT) AS MRR,

        SUM(MONTHLY_AMOUNT) * 12 AS ARR

    FROM SILVER.SUBSCRIPTIONS

    WHERE SUBSCRIPTION_STATUS = 'ACTIVE'
),

GOLD_REVENUE AS
(
    SELECT
        SUM(TOTAL_ACTIVE_SUBSCRIPTIONS)
            AS ACTIVE_SUBSCRIPTIONS,

        SUM(TOTAL_MRR) AS MRR,

        SUM(TOTAL_ARR) AS ARR

    FROM GOLD.DT_COMPANY_REVENUE
)

SELECT
    CASE
        WHEN S.DISTINCT_CURRENCIES = 1

         AND S.KNOWN_CURRENCY_COUNT =
             S.ACTIVE_SUBSCRIPTIONS

        THEN S.CURRENCY
        ELSE NULL

    END AS CURRENCY,

    S.DISTINCT_CURRENCIES,

    S.ACTIVE_SUBSCRIPTIONS AS SILVER_ACTIVE_SUBSCRIPTIONS,

    G.ACTIVE_SUBSCRIPTIONS AS GOLD_ACTIVE_SUBSCRIPTIONS,

    CASE
        WHEN S.DISTINCT_CURRENCIES = 1

         AND S.KNOWN_CURRENCY_COUNT =
             S.ACTIVE_SUBSCRIPTIONS

        THEN S.MRR
        ELSE NULL

    END AS SILVER_MRR,

    CASE
        WHEN S.DISTINCT_CURRENCIES = 1

         AND S.KNOWN_CURRENCY_COUNT =
             S.ACTIVE_SUBSCRIPTIONS

        THEN G.MRR
        ELSE NULL

    END AS GOLD_MRR,

    CASE

        WHEN S.ACTIVE_SUBSCRIPTIONS = 0

            THEN 'NO ACTIVE SUBSCRIPTIONS'

        WHEN S.DISTINCT_CURRENCIES <> 1

          OR S.KNOWN_CURRENCY_COUNT <>
             S.ACTIVE_SUBSCRIPTIONS

            THEN 'CURRENCY REVIEW REQUIRED'

        WHEN S.ACTIVE_SUBSCRIPTIONS =
             G.ACTIVE_SUBSCRIPTIONS

         AND S.MRR = G.MRR

         AND S.ARR = G.ARR

            THEN 'PASS'

        ELSE 'CHECK REFRESH OR DATA DIFFERENCE'

    END AS RECONCILIATION_STATUS

FROM SILVER_REVENUE S

CROSS JOIN GOLD_REVENUE G;


-- ============================================================
-- SECTION 14: RECONCILE PAYMENT PERFORMANCE
-- ============================================================

-- Compare payment counts across:
--
--   1. Silver cleaned payment records.
--   2. dbt production payment fact.
--   3. dbt production payment performance aggregate.
--
-- Compare separately by currency.
--
-- Expected result: PASS for every available currency.

WITH PAYMENT_COMPARISON AS
(
    SELECT
        'SILVER' AS DATA_LAYER,

        CURRENCY,

        COUNT(*) AS TOTAL_PAYMENTS,

        COUNT(
            CASE
                WHEN PAYMENT_STATUS = 'SUCCESS' THEN 1
            END
        ) AS SUCCESSFUL_PAYMENTS,

        COUNT(
            CASE
                WHEN PAYMENT_STATUS = 'FAILED' THEN 1
            END
        ) AS FAILED_PAYMENTS

    FROM SILVER.PAYMENTS

    GROUP BY CURRENCY

    UNION ALL

    SELECT
        'DBT_PROD_FACT',

        CURRENCY,

        COUNT(*),

        COUNT(
            CASE
                WHEN PAYMENT_STATUS = 'SUCCESS' THEN 1
            END
        ),

        COUNT(
            CASE
                WHEN PAYMENT_STATUS = 'FAILED' THEN 1
            END
        )

    FROM DBT_PROD.FCT_PAYMENTS

    GROUP BY CURRENCY

    UNION ALL

    SELECT
        'DBT_PROD_AGGREGATE',

        CURRENCY,

        SUM(TOTAL_PAYMENTS),

        SUM(SUCCESSFUL_PAYMENTS),

        SUM(FAILED_PAYMENTS)

    FROM DBT_PROD.FCT_PAYMENT_PERFORMANCE

    GROUP BY CURRENCY
)

SELECT
    DATA_LAYER,
    CURRENCY,
    TOTAL_PAYMENTS,
    SUCCESSFUL_PAYMENTS,
    FAILED_PAYMENTS,

    CASE

        WHEN CURRENCY IS NOT NULL

        AND COUNT(*) OVER (
            PARTITION BY CURRENCY
        ) = 3

        AND COUNT(TOTAL_PAYMENTS) OVER (
            PARTITION BY CURRENCY
        ) = 3

        AND COUNT(SUCCESSFUL_PAYMENTS) OVER (
            PARTITION BY CURRENCY
        ) = 3

        AND COUNT(FAILED_PAYMENTS) OVER (
            PARTITION BY CURRENCY
        ) = 3

        AND MIN(TOTAL_PAYMENTS) OVER (
            PARTITION BY CURRENCY
        ) = MAX(TOTAL_PAYMENTS) OVER (
            PARTITION BY CURRENCY
        )

        AND MIN(SUCCESSFUL_PAYMENTS) OVER (
            PARTITION BY CURRENCY
        ) = MAX(SUCCESSFUL_PAYMENTS) OVER (
            PARTITION BY CURRENCY
        )

        AND MIN(FAILED_PAYMENTS) OVER (
            PARTITION BY CURRENCY
        ) = MAX(FAILED_PAYMENTS) OVER (
            PARTITION BY CURRENCY
        )

        AND TOTAL_PAYMENTS =
            SUCCESSFUL_PAYMENTS + FAILED_PAYMENTS

        THEN 'PASS'

        ELSE 'FAIL'

    END AS RECONCILIATION_STATUS

FROM PAYMENT_COMPARISON

ORDER BY CURRENCY, DATA_LAYER;


-- ============================================================
-- SECTION 15: VERIFY PRODUCTION MONTHLY REPORTING GRAIN
-- ============================================================

-- Verify that monthly revenue and retention models
-- contain one row per reporting month and currency.
--
-- Expected result: Zero rows.

WITH MODEL_KEYS AS
(
    SELECT
        'FCT_MONTHLY_REVENUE' AS MODEL_NAME,

        MONTH_END_DATE,
        CURRENCY

    FROM DBT_PROD.FCT_MONTHLY_REVENUE

    UNION ALL

    SELECT
        'FCT_MONTHLY_REVENUE_RETENTION',

        MONTH_END_DATE,
        CURRENCY

    FROM DBT_PROD.FCT_MONTHLY_REVENUE_RETENTION
)

SELECT
    MODEL_NAME,
    MONTH_END_DATE,
    CURRENCY,

    COUNT(*) AS RECORD_COUNT

FROM MODEL_KEYS

GROUP BY
    MODEL_NAME,
    MONTH_END_DATE,
    CURRENCY

HAVING COUNT(*) > 1
    OR MONTH_END_DATE IS NULL
    OR CURRENCY IS NULL;


-- ============================================================
-- SECTION 16: RECONCILE HISTORICAL MONTHLY REVENUE
-- ============================================================

-- Compare monthly recurring revenue across:
--
--   FCT_MONTHLY_SUBSCRIPTION
--   FCT_MONTHLY_REVENUE
--   FCT_MONTHLY_REVENUE_RETENTION
--
-- Compare by reporting month and currency.
--
-- Expected result: Zero mismatched or missing periods.

WITH SUBSCRIPTION_REVENUE AS
(
    SELECT
        MONTH_END_DATE,
        CURRENCY,

        SUM(MRR) AS MRR

    FROM DBT_PROD.FCT_MONTHLY_SUBSCRIPTION

    GROUP BY
        MONTH_END_DATE,
        CURRENCY
),

MONTHLY_REVENUE AS
(
    SELECT
        MONTH_END_DATE,
        CURRENCY,
        MRR

    FROM DBT_PROD.FCT_MONTHLY_REVENUE
),

RETENTION_REVENUE AS
(
    SELECT
        MONTH_END_DATE,
        CURRENCY,

        CLOSING_MRR AS MRR

    FROM DBT_PROD.FCT_MONTHLY_REVENUE_RETENTION
)

SELECT
    COALESCE(
        S.MONTH_END_DATE,
        M.MONTH_END_DATE,
        R.MONTH_END_DATE
    ) AS MONTH_END_DATE,

    COALESCE(
        S.CURRENCY,
        M.CURRENCY,
        R.CURRENCY
    ) AS CURRENCY,

    S.MRR AS SUBSCRIPTION_MRR,

    M.MRR AS MONTHLY_MRR,

    R.MRR AS RETENTION_MRR

FROM SUBSCRIPTION_REVENUE S

FULL OUTER JOIN MONTHLY_REVENUE M

    ON S.MONTH_END_DATE = M.MONTH_END_DATE

    AND S.CURRENCY = M.CURRENCY

FULL OUTER JOIN RETENTION_REVENUE R

    ON COALESCE(
        S.MONTH_END_DATE,
        M.MONTH_END_DATE
    ) = R.MONTH_END_DATE

    AND COALESCE(
        S.CURRENCY,
        M.CURRENCY
    ) = R.CURRENCY

WHERE S.MRR IS DISTINCT FROM M.MRR
   OR M.MRR IS DISTINCT FROM R.MRR
   OR S.MONTH_END_DATE IS NULL
   OR M.MONTH_END_DATE IS NULL
   OR R.MONTH_END_DATE IS NULL

ORDER BY MONTH_END_DATE DESC, CURRENCY;


-- ============================================================
-- SECTION 17: VALIDATE HISTORICAL COVERAGE
-- ============================================================

-- Identify currently cancelled subscriptions for which
-- no earlier active subscription version was captured.
--
-- This is a data coverage diagnostic, not a completeness
-- assertion or a requirement that the count be zero.

WITH SUBSCRIPTION_COVERAGE AS
(
    SELECT
        SUBSCRIPTION_ID,

        COUNT_IF(
            SUBSCRIPTION_STATUS = 'ACTIVE'
        ) AS CAPTURED_ACTIVE_VERSIONS,

        COUNT_IF(
            IS_CURRENT = TRUE
            AND SUBSCRIPTION_STATUS = 'CANCELLED'
        ) AS CURRENT_CANCELLED_VERSION

    FROM GOLD.DIM_SUBSCRIPTION_HISTORY

    GROUP BY SUBSCRIPTION_ID
)

SELECT
    COUNT(*) AS TOTAL_SUBSCRIPTIONS,

    COUNT_IF(
        CURRENT_CANCELLED_VERSION = 1
    ) AS CANCELLED_SUBSCRIPTIONS,

    COUNT_IF(
        CURRENT_CANCELLED_VERSION = 1
        AND CAPTURED_ACTIVE_VERSIONS = 0
    ) AS CANCELLED_WITHOUT_CAPTURED_ACTIVE_HISTORY

FROM SUBSCRIPTION_COVERAGE;


-- ============================================================
-- SECTION 18: FINAL VALIDATION ASSUMPTIONS
-- ============================================================

-- 1. DATA QUALITY
--
--    Silver validation checks business key uniqueness,
--    required relationships and selected business rules.


-- 2. TRANSACTIONAL PROCESSING
--
--    Individual processing procedures provide
--    transactional consistency.
--
--    The complete Task Graph is not a single transaction.


-- 3. REFRESH AND PROCESSING TIMING
--
--    Reconciliation requires completed Task Graph
--    processing, Dynamic Table refreshes and dbt builds.
--
--    Temporary differences may arise when these
--    operations execute at different times.


-- 4. CURRENCY
--
--    Revenue reconciliation is performed by currency.
--
--    Gold company-wide monetary totals require a common
--    currency because the Dynamic Table does not perform
--    foreign exchange conversion.


-- 5. HISTORICAL COVERAGE
--
--    Historical MRR and retention depend on captured
--    subscription versions.
--
--    Missing earlier active versions may cause incomplete
--    historical churn and retention calculations.


-- 6. VALIDATION SCOPE
--
--    Passing these checks demonstrates consistency across
--    the tested datasets, relationships and metrics.
--
--    It does not prove complete source history,
--    exhaustive record-level equality or production
--    readiness in every deployment environment.


-- ============================================================
-- END OF FINAL PROJECT VALIDATION
-- ============================================================