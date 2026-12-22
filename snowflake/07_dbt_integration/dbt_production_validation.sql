-- ============================================================
-- PROJECT: SaaS Revenue & Customer Intelligence Platform
-- MODULE: dbt Production Deployment Validation
--
-- PURPOSE:
--   1. Verify production model deployment.
--   2. Reconcile Silver, development and production revenue.
--   3. Validate payment record consistency.
--   4. Compare historical revenue and retention metrics.
--   5. Identify discrepancies across environments.
--
-- PREREQUISITES:
--   - Development and production dbt builds have completed.
--   - Both environments represent the same source state.
--
-- IMPORTANT:
--   These queries complement native dbt data tests.
--   Matching development and production results does not
--   independently establish business metric correctness.
-- ============================================================


USE ROLE ACCOUNTADMIN;
USE WAREHOUSE TRANSFORM_WH;
USE DATABASE SAAS_ANALYTICS_DB;
USE SCHEMA DBT_PROD;


-- ============================================================
-- SECTION 1: VERIFY PRODUCTION MODEL DEPLOYMENT
-- ============================================================

-- Inspect production tables, including materialized
-- models, seeds and snapshots.

SHOW TABLES IN SCHEMA SAAS_ANALYTICS_DB.DBT_PROD;


-- Inspect production views.

SHOW VIEWS IN SCHEMA SAAS_ANALYTICS_DB.DBT_PROD;


-- Inspect production test failure tables.

SHOW TABLES IN SCHEMA
    SAAS_ANALYTICS_DB.DBT_PROD_DBT_TEST__AUDIT;


-- ============================================================
-- SECTION 2: RECONCILE CURRENT REVENUE ACROSS ENVIRONMENTS
-- ============================================================

-- Compare active subscription counts, MRR and ARR across
-- Silver, development and production.
--
-- Group by currency to avoid combining unconverted amounts.

WITH REVENUE_COMPARISON AS
(
    SELECT
        'SILVER' AS ENVIRONMENT,
        CURRENCY,

        COUNT(*) AS ACTIVE_SUBSCRIPTIONS,

        SUM(MONTHLY_AMOUNT) AS MRR,

        SUM(MONTHLY_AMOUNT) * 12 AS ARR

    FROM SAAS_ANALYTICS_DB.SILVER.SUBSCRIPTIONS

    WHERE SUBSCRIPTION_STATUS = 'ACTIVE'

    GROUP BY CURRENCY

    UNION ALL

    SELECT
        'DEVELOPMENT',
        CURRENCY,

        SUM(ACTIVE_SUBSCRIPTIONS),
        SUM(MRR),
        SUM(ARR)

    FROM SAAS_ANALYTICS_DB.DBT_DEV.FCT_CUSTOMER_REVENUE

    GROUP BY CURRENCY

    UNION ALL

    SELECT
        'PRODUCTION',
        CURRENCY,

        SUM(ACTIVE_SUBSCRIPTIONS),
        SUM(MRR),
        SUM(ARR)

    FROM SAAS_ANALYTICS_DB.DBT_PROD.FCT_CUSTOMER_REVENUE

    GROUP BY CURRENCY
)

SELECT
    ENVIRONMENT,
    CURRENCY,
    ACTIVE_SUBSCRIPTIONS,
    MRR,
    ARR,

    CASE

        WHEN COUNT(*) OVER (
            PARTITION BY CURRENCY
        ) = 3

        AND COUNT(ACTIVE_SUBSCRIPTIONS) OVER (
            PARTITION BY CURRENCY
        ) = 3

        AND COUNT(MRR) OVER (
            PARTITION BY CURRENCY
        ) = 3

        AND COUNT(ARR) OVER (
            PARTITION BY CURRENCY
        ) = 3

        AND MIN(ACTIVE_SUBSCRIPTIONS) OVER (
            PARTITION BY CURRENCY
        ) = MAX(ACTIVE_SUBSCRIPTIONS) OVER (
            PARTITION BY CURRENCY
        )

        AND MIN(MRR) OVER (
            PARTITION BY CURRENCY
        ) = MAX(MRR) OVER (
            PARTITION BY CURRENCY
        )

        AND MIN(ARR) OVER (
            PARTITION BY CURRENCY
        ) = MAX(ARR) OVER (
            PARTITION BY CURRENCY
        )

        THEN 'PASS'

        ELSE 'FAIL'

    END AS RECONCILIATION_STATUS

FROM REVENUE_COMPARISON

ORDER BY CURRENCY, ENVIRONMENT;


-- ============================================================
-- SECTION 3: RECONCILE PAYMENT COUNTS
-- ============================================================

-- Compare payment counts, unique business keys
-- and processing timestamps.
--
-- Execute after both dbt environments have completed
-- their builds.

SELECT
    'SILVER' AS ENVIRONMENT,

    COUNT(*) AS TOTAL_PAYMENTS,

    COUNT(DISTINCT PAYMENT_ID) AS UNIQUE_PAYMENTS,

    MAX(PROCESSED_AT) AS LATEST_PROCESSED_AT

FROM SAAS_ANALYTICS_DB.SILVER.PAYMENTS

UNION ALL

SELECT
    'DEVELOPMENT',

    COUNT(*),
    COUNT(DISTINCT PAYMENT_ID),
    MAX(PROCESSED_AT)

FROM SAAS_ANALYTICS_DB.DBT_DEV.FCT_PAYMENTS

UNION ALL

SELECT
    'PRODUCTION',

    COUNT(*),
    COUNT(DISTINCT PAYMENT_ID),
    MAX(PROCESSED_AT)

FROM SAAS_ANALYTICS_DB.DBT_PROD.FCT_PAYMENTS;


-- ============================================================
-- SECTION 4: VERIFY PAYMENT KEY UNIQUENESS
-- ============================================================

-- Expected:
--   DUPLICATE_COUNT = 0
--   NULL_KEY_COUNT = 0

SELECT
    'DEVELOPMENT' AS ENVIRONMENT,

    COUNT(*) AS TOTAL_RECORDS,

    COUNT(DISTINCT PAYMENT_ID) AS UNIQUE_PAYMENTS,

    COUNT(PAYMENT_ID) - COUNT(DISTINCT PAYMENT_ID)
        AS DUPLICATE_COUNT,

    COUNT(*) - COUNT(PAYMENT_ID)
        AS NULL_KEY_COUNT

FROM SAAS_ANALYTICS_DB.DBT_DEV.FCT_PAYMENTS

UNION ALL

SELECT
    'PRODUCTION',

    COUNT(*),

    COUNT(DISTINCT PAYMENT_ID),

    COUNT(PAYMENT_ID) - COUNT(DISTINCT PAYMENT_ID),

    COUNT(*) - COUNT(PAYMENT_ID)

FROM SAAS_ANALYTICS_DB.DBT_PROD.FCT_PAYMENTS;


-- ============================================================
-- SECTION 5: PAYMENT-LEVEL RECONCILIATION
-- ============================================================

-- Verify every payment ID appears exactly once in each
-- environment and that processing timestamps are consistent.
--
-- Expected result: Zero rows.
--
-- Unlike aggregate count reconciliation, this query
-- detects individual missing or duplicate payment keys.

WITH PAYMENT_RECORDS AS
(
    SELECT
        'SILVER' AS ENVIRONMENT,
        PAYMENT_ID,
        PROCESSED_AT

    FROM SAAS_ANALYTICS_DB.SILVER.PAYMENTS

    UNION ALL

    SELECT
        'DEVELOPMENT',
        PAYMENT_ID,
        PROCESSED_AT

    FROM SAAS_ANALYTICS_DB.DBT_DEV.FCT_PAYMENTS

    UNION ALL

    SELECT
        'PRODUCTION',
        PAYMENT_ID,
        PROCESSED_AT

    FROM SAAS_ANALYTICS_DB.DBT_PROD.FCT_PAYMENTS
)

SELECT
    PAYMENT_ID,

    SUM(IFF(ENVIRONMENT = 'SILVER', 1, 0))
        AS SILVER_RECORDS,

    SUM(IFF(ENVIRONMENT = 'DEVELOPMENT', 1, 0))
        AS DEVELOPMENT_RECORDS,

    SUM(IFF(ENVIRONMENT = 'PRODUCTION', 1, 0))
        AS PRODUCTION_RECORDS,

    MIN(PROCESSED_AT) AS EARLIEST_PROCESSED_AT,

    MAX(PROCESSED_AT) AS LATEST_PROCESSED_AT

FROM PAYMENT_RECORDS

GROUP BY PAYMENT_ID

HAVING SUM(IFF(ENVIRONMENT = 'SILVER', 1, 0)) <> 1

    OR SUM(IFF(ENVIRONMENT = 'DEVELOPMENT', 1, 0)) <> 1

    OR SUM(IFF(ENVIRONMENT = 'PRODUCTION', 1, 0)) <> 1

    OR COUNT(PROCESSED_AT) <> 3

    OR MIN(PROCESSED_AT) <> MAX(PROCESSED_AT)

    OR PAYMENT_ID IS NULL;


-- ============================================================
-- SECTION 6: INSPECT HISTORICAL REVENUE AND RETENTION
-- ============================================================

-- Compare historical revenue metrics across development
-- and production for all available reporting months.
--
-- Currency is included as part of the reporting grain.

SELECT
    'DEVELOPMENT' AS ENVIRONMENT,

    MONTH_END_DATE,
    CURRENCY,
    CLOSING_MRR,
    NRR_PCT,
    GRR_PCT,
    CUSTOMER_CHURN_PCT

FROM SAAS_ANALYTICS_DB.DBT_DEV.FCT_MONTHLY_REVENUE_RETENTION

UNION ALL

SELECT
    'PRODUCTION',

    MONTH_END_DATE,
    CURRENCY,
    CLOSING_MRR,
    NRR_PCT,
    GRR_PCT,
    CUSTOMER_CHURN_PCT

FROM SAAS_ANALYTICS_DB.DBT_PROD.FCT_MONTHLY_REVENUE_RETENTION

ORDER BY
    MONTH_END_DATE DESC,
    CURRENCY,
    ENVIRONMENT;


-- ============================================================
-- SECTION 7: VERIFY HISTORICAL MODEL GRAIN
-- ============================================================

-- Expected grain:
-- One record per reporting month and currency.
--
-- Expected result: Zero rows.

WITH HISTORICAL_RECORDS AS
(
    SELECT
        'DEVELOPMENT' AS ENVIRONMENT,
        MONTH_END_DATE,
        CURRENCY

    FROM SAAS_ANALYTICS_DB.DBT_DEV.FCT_MONTHLY_REVENUE_RETENTION

    UNION ALL

    SELECT
        'PRODUCTION',
        MONTH_END_DATE,
        CURRENCY

    FROM SAAS_ANALYTICS_DB.DBT_PROD.FCT_MONTHLY_REVENUE_RETENTION
)

SELECT
    ENVIRONMENT,
    MONTH_END_DATE,
    CURRENCY,

    COUNT(*) AS RECORD_COUNT

FROM HISTORICAL_RECORDS

GROUP BY
    ENVIRONMENT,
    MONTH_END_DATE,
    CURRENCY

HAVING COUNT(*) > 1
    OR MONTH_END_DATE IS NULL
    OR CURRENCY IS NULL;


-- ============================================================
-- SECTION 8: HISTORICAL REVENUE RECONCILIATION
-- ============================================================

-- Compare development and production metrics by reporting
-- month and currency.
--
-- FULL OUTER JOIN also identifies missing reporting
-- periods in either environment.
--
-- Expected result: Zero rows.

SELECT
    COALESCE(D.MONTH_END_DATE, P.MONTH_END_DATE)
        AS MONTH_END_DATE,

    COALESCE(D.CURRENCY, P.CURRENCY)
        AS CURRENCY,

    D.CLOSING_MRR AS DEVELOPMENT_MRR,
    P.CLOSING_MRR AS PRODUCTION_MRR,

    D.NRR_PCT AS DEVELOPMENT_NRR,
    P.NRR_PCT AS PRODUCTION_NRR,

    D.GRR_PCT AS DEVELOPMENT_GRR,
    P.GRR_PCT AS PRODUCTION_GRR,

    D.CUSTOMER_CHURN_PCT AS DEVELOPMENT_CHURN,
    P.CUSTOMER_CHURN_PCT AS PRODUCTION_CHURN

FROM SAAS_ANALYTICS_DB.DBT_DEV.FCT_MONTHLY_REVENUE_RETENTION D

FULL OUTER JOIN
    SAAS_ANALYTICS_DB.DBT_PROD.FCT_MONTHLY_REVENUE_RETENTION P

    ON D.MONTH_END_DATE = P.MONTH_END_DATE
    AND D.CURRENCY = P.CURRENCY

WHERE D.MONTH_END_DATE IS NULL
   OR P.MONTH_END_DATE IS NULL
   OR D.CLOSING_MRR IS DISTINCT FROM P.CLOSING_MRR
   OR D.NRR_PCT IS DISTINCT FROM P.NRR_PCT
   OR D.GRR_PCT IS DISTINCT FROM P.GRR_PCT
   OR D.CUSTOMER_CHURN_PCT
        IS DISTINCT FROM P.CUSTOMER_CHURN_PCT

ORDER BY MONTH_END_DATE DESC, CURRENCY;


-- ============================================================
-- SECTION 9: VERIFY PRODUCTION SNAPSHOT
-- ============================================================

-- Inspect production snapshot coverage.

SELECT
    COUNT(*) AS TOTAL_VERSIONS,

    COUNT(DISTINCT SUBSCRIPTION_ID)
        AS UNIQUE_SUBSCRIPTIONS,

    COALESCE(
        COUNT_IF(DBT_VALID_TO IS NULL), 0
    ) AS CURRENT_VERSIONS,

    COALESCE(
        COUNT_IF(DBT_VALID_TO IS NOT NULL), 0
    ) AS HISTORICAL_VERSIONS

FROM SAAS_ANALYTICS_DB.DBT_PROD.SNAPSHOT_SUBSCRIPTIONS;


-- Verify one open snapshot version per subscription.
--
-- Expected result: Zero rows.

SELECT
    SUBSCRIPTION_ID,

    SUM(
        IFF(DBT_VALID_TO IS NULL, 1, 0)
    ) AS CURRENT_VERSION_COUNT

FROM SAAS_ANALYTICS_DB.DBT_PROD.SNAPSHOT_SUBSCRIPTIONS

GROUP BY SUBSCRIPTION_ID

HAVING SUM(
    IFF(DBT_VALID_TO IS NULL, 1, 0)
) <> 1

OR SUBSCRIPTION_ID IS NULL;


-- ============================================================
-- SECTION 10: VALIDATION ASSUMPTIONS AND LIMITATIONS
-- ============================================================

-- 1. SOURCE STATE CONSISTENCY
--
--    Development and production should be compared after
--    successful builds against the same Silver source state.
--
--    Differences in execution timing can produce
--    temporary reconciliation discrepancies.


-- 2. CURRENCY CONSISTENCY
--
--    Revenue metrics are compared separately by currency.
--
--    No foreign exchange conversion is performed.


-- 3. HISTORICAL COVERAGE
--
--    Retention metrics depend on captured subscription
--    history.
--
--    Missing historical subscription versions can affect
--    historical MRR, churn, GRR and NRR.


-- 4. SNAPSHOT INDEPENDENCE
--
--    Development and production snapshots may have
--    different execution histories.
--
--    Their historical version counts are not necessarily
--    identical, even when current source states match.


-- 5. RECONCILIATION SCOPE
--
--    Matching record counts, payment keys, timestamps
--    and selected revenue metrics provides evidence of
--    consistency across environments.
--
--    These checks do not prove complete equality across
--    every column or establish independent correctness
--    of the underlying business calculations.


-- ============================================================
-- END OF dbt PRODUCTION DEPLOYMENT VALIDATION
-- ============================================================