-- ============================================================
-- PROJECT: SaaS Revenue & Customer Intelligence Platform
-- MODULE: Dynamic Tables
--
-- PURPOSE:
--   1. Maintain current revenue metrics automatically.
--   2. Demonstrate incremental Dynamic Table refresh.
--   3. Establish a dependent Dynamic Table pipeline.
--   4. Reconcile Gold metrics against Silver source data.
--   5. Monitor refresh execution and performance.
--
-- ARCHITECTURE:
--   SILVER.SUBSCRIPTIONS
--       -> GOLD.DT_PLAN_REVENUE
--       -> GOLD.DT_COMPANY_REVENUE
--
-- PREREQUISITE:
--   Revenue amounts must represent a common currency
--   for company-level monetary aggregation.
-- ============================================================


USE ROLE ACCOUNTADMIN;
USE DATABASE SAAS_ANALYTICS_DB;
USE SCHEMA GOLD;
USE WAREHOUSE TRANSFORM_WH;


-- ============================================================
-- SECTION 1: VERIFY SOURCE CURRENCY
-- ============================================================

-- Inspect currencies before aggregating monetary values.
-- The company-level Dynamic Table does not perform
-- foreign exchange conversion.

SELECT
    CURRENCY,
    COUNT(*) AS ACTIVE_SUBSCRIPTIONS,
    SUM(MONTHLY_AMOUNT) AS MRR

FROM SILVER.SUBSCRIPTIONS

WHERE SUBSCRIPTION_STATUS = 'ACTIVE'

GROUP BY CURRENCY;


-- Expected: One currency when active subscriptions exist.
-- Review this result before interpreting combined revenue.

SELECT
    COUNT(DISTINCT CURRENCY) AS DISTINCT_CURRENCIES,

    CASE
        WHEN COUNT(*) = 0
            THEN 'NO ACTIVE SUBSCRIPTIONS'

        WHEN COUNT(DISTINCT CURRENCY) = 1
            THEN 'PASS'

        ELSE 'MULTI-CURRENCY REVIEW REQUIRED'
    END AS CURRENCY_VALIDATION_STATUS

FROM SILVER.SUBSCRIPTIONS

WHERE SUBSCRIPTION_STATUS = 'ACTIVE';


-- ============================================================
-- SECTION 2: REVENUE BY SUBSCRIPTION PLAN
-- ============================================================

-- TARGET_LAG = DOWNSTREAM allows the dependent Dynamic
-- Table to drive the upstream refresh requirements.
--
-- REFRESH_MODE = INCREMENTAL requests incremental refresh
-- rather than full recomputation.
--
-- INITIALIZE = ON_CREATE initializes the Dynamic Table
-- when it is first created.
--
-- IF NOT EXISTS preserves existing deployed objects.

CREATE DYNAMIC TABLE IF NOT EXISTS GOLD.DT_PLAN_REVENUE

    TARGET_LAG = DOWNSTREAM
    WAREHOUSE = TRANSFORM_WH
    REFRESH_MODE = INCREMENTAL
    INITIALIZE = ON_CREATE

AS

SELECT
    PLAN_ID,
    COUNT(*) AS ACTIVE_SUBSCRIPTIONS,
    SUM(MONTHLY_AMOUNT) AS MRR

FROM SILVER.SUBSCRIPTIONS

WHERE SUBSCRIPTION_STATUS = 'ACTIVE'

GROUP BY PLAN_ID;


-- ============================================================
-- SECTION 3: VERIFY PLAN-LEVEL REVENUE
-- ============================================================

SELECT *
FROM GOLD.DT_PLAN_REVENUE
ORDER BY PLAN_ID;


SHOW DYNAMIC TABLES LIKE 'DT_PLAN_REVENUE'
IN SCHEMA GOLD;


-- ============================================================
-- SECTION 4: COMPANY-LEVEL REVENUE METRICS
-- ============================================================

-- This Dynamic Table depends on DT_PLAN_REVENUE.
--
-- The five-minute target lag represents a desired
-- freshness objective rather than a fixed refresh schedule.
--
-- MRR:
--   Monthly recurring revenue from active subscriptions.
--
-- ARR:
--   Annualized recurring revenue calculated as MRR * 12.
--   This is a run-rate metric, not recognized annual revenue.
--
-- Average revenue per subscription:
--   Total MRR divided by active subscription count.

CREATE DYNAMIC TABLE IF NOT EXISTS GOLD.DT_COMPANY_REVENUE

    TARGET_LAG = '5 minutes'
    WAREHOUSE = TRANSFORM_WH
    REFRESH_MODE = INCREMENTAL
    INITIALIZE = ON_CREATE

AS

SELECT
    SUM(ACTIVE_SUBSCRIPTIONS) AS TOTAL_ACTIVE_SUBSCRIPTIONS,

    SUM(MRR) AS TOTAL_MRR,

    SUM(MRR) * 12 AS TOTAL_ARR,

    ROUND(
        SUM(MRR) / NULLIF(SUM(ACTIVE_SUBSCRIPTIONS), 0),
        2
    ) AS AVG_REVENUE_PER_SUBSCRIPTION

FROM GOLD.DT_PLAN_REVENUE;


-- ============================================================
-- SECTION 5: VERIFY COMPANY-LEVEL METRICS
-- ============================================================

SELECT *
FROM GOLD.DT_COMPANY_REVENUE;


-- Inspect both Dynamic Table configurations.

SHOW DYNAMIC TABLES IN SCHEMA GOLD;


-- ============================================================
-- SECTION 6: CAPTURE REVENUE BASELINE
-- ============================================================

-- Execute before incremental Silver processing to capture
-- the current reporting state.
--
-- Execute again after Silver processing and Dynamic Table
-- refresh to observe updated revenue metrics.

SELECT
    CURRENT_TIMESTAMP() AS CHECK_TIME,
    *
FROM GOLD.DT_COMPANY_REVENUE;


SELECT *
FROM GOLD.DT_PLAN_REVENUE
ORDER BY PLAN_ID;


-- ============================================================
-- SECTION 7: PLAN-LEVEL RECONCILIATION
-- ============================================================

-- Compare Dynamic Table results with direct aggregation
-- from the Silver subscription table.
--
-- Expected result: Zero rows after refresh, provided that
-- the Silver source has not changed since that refresh.
--
-- Temporary differences may occur while Dynamic Tables
-- are waiting for their next refresh.

WITH SILVER_REVENUE AS
(
    SELECT
        PLAN_ID,
        COUNT(*) AS ACTIVE_SUBSCRIPTIONS,
        SUM(MONTHLY_AMOUNT) AS MRR

    FROM SILVER.SUBSCRIPTIONS

    WHERE SUBSCRIPTION_STATUS = 'ACTIVE'

    GROUP BY PLAN_ID
)

SELECT
    COALESCE(S.PLAN_ID, G.PLAN_ID) AS PLAN_ID,

    S.ACTIVE_SUBSCRIPTIONS AS SILVER_ACTIVE_SUBSCRIPTIONS,
    G.ACTIVE_SUBSCRIPTIONS AS GOLD_ACTIVE_SUBSCRIPTIONS,

    S.MRR AS SILVER_MRR,
    G.MRR AS GOLD_MRR

FROM SILVER_REVENUE S

FULL OUTER JOIN GOLD.DT_PLAN_REVENUE G
    ON S.PLAN_ID = G.PLAN_ID

WHERE S.PLAN_ID IS NULL
   OR G.PLAN_ID IS NULL
   OR S.ACTIVE_SUBSCRIPTIONS
        IS DISTINCT FROM G.ACTIVE_SUBSCRIPTIONS
   OR S.MRR IS DISTINCT FROM G.MRR;


-- ============================================================
-- SECTION 8: COMPANY-LEVEL RECONCILIATION
-- ============================================================

-- Independently calculate company revenue metrics from
-- Silver and compare them against the Gold Dynamic Table.
--
-- Expected result: PASS after refresh when both sources
-- represent the same subscription state.

WITH SILVER_REVENUE AS
(
    SELECT
        COUNT(*) AS ACTIVE_SUBSCRIPTIONS,

        SUM(MONTHLY_AMOUNT) AS MRR,

        SUM(MONTHLY_AMOUNT) * 12 AS ARR,

        ROUND(
            SUM(MONTHLY_AMOUNT) / NULLIF(COUNT(*), 0),
            2
        ) AS AVG_REVENUE_PER_SUBSCRIPTION

    FROM SILVER.SUBSCRIPTIONS

    WHERE SUBSCRIPTION_STATUS = 'ACTIVE'
)

SELECT
    S.ACTIVE_SUBSCRIPTIONS AS SILVER_ACTIVE_SUBSCRIPTIONS,
    G.TOTAL_ACTIVE_SUBSCRIPTIONS AS GOLD_ACTIVE_SUBSCRIPTIONS,

    S.MRR AS SILVER_MRR,
    G.TOTAL_MRR AS GOLD_MRR,

    S.ARR AS SILVER_ARR,
    G.TOTAL_ARR AS GOLD_ARR,

    S.AVG_REVENUE_PER_SUBSCRIPTION AS SILVER_AVG_REVENUE,
    G.AVG_REVENUE_PER_SUBSCRIPTION AS GOLD_AVG_REVENUE,

    CASE
        WHEN S.ACTIVE_SUBSCRIPTIONS =
            COALESCE(G.TOTAL_ACTIVE_SUBSCRIPTIONS, 0)

        AND S.MRR IS NOT DISTINCT FROM G.TOTAL_MRR

        AND S.ARR IS NOT DISTINCT FROM G.TOTAL_ARR

        AND S.AVG_REVENUE_PER_SUBSCRIPTION
            IS NOT DISTINCT FROM G.AVG_REVENUE_PER_SUBSCRIPTION

        THEN 'PASS'

        ELSE 'CHECK REFRESH STATUS OR DATA DIFFERENCE'

    END AS RECONCILIATION_STATUS

FROM SILVER_REVENUE S

CROSS JOIN GOLD.DT_COMPANY_REVENUE G;


-- ============================================================
-- SECTION 9: MONITOR DYNAMIC TABLE REFRESH HISTORY
-- ============================================================

-- Inspect refresh status, refresh mode, trigger type,
-- data timestamp and execution duration.

SELECT
    NAME,
    STATE,
    REFRESH_ACTION,
    REFRESH_TRIGGER,
    DATA_TIMESTAMP,
    REFRESH_START_TIME,
    REFRESH_END_TIME,

    DATEDIFF(
        'millisecond',
        REFRESH_START_TIME,
        REFRESH_END_TIME
    ) / 1000.0 AS DURATION_SECONDS,

    STATE_MESSAGE

FROM TABLE(
    INFORMATION_SCHEMA.DYNAMIC_TABLE_REFRESH_HISTORY(
        NAME_PREFIX => 'SAAS_ANALYTICS_DB.GOLD.',
        RESULT_LIMIT => 50
    )
)

ORDER BY REFRESH_START_TIME DESC;


-- ============================================================
-- SECTION 10: MONITOR COMPANY REVENUE REFRESH
-- ============================================================

SELECT
    NAME,
    STATE,
    REFRESH_ACTION,
    REFRESH_TRIGGER,
    DATA_TIMESTAMP,
    REFRESH_START_TIME,
    REFRESH_END_TIME

FROM TABLE(
    INFORMATION_SCHEMA.DYNAMIC_TABLE_REFRESH_HISTORY(
        NAME => 'SAAS_ANALYTICS_DB.GOLD.DT_COMPANY_REVENUE'
    )
)

ORDER BY REFRESH_START_TIME DESC;


-- ============================================================
-- SECTION 11: MONITOR REFRESH FAILURES
-- ============================================================

SELECT
    NAME,
    STATE,
    REFRESH_ACTION,
    REFRESH_START_TIME,
    REFRESH_END_TIME,
    STATE_MESSAGE

FROM TABLE(
    INFORMATION_SCHEMA.DYNAMIC_TABLE_REFRESH_HISTORY(
        NAME_PREFIX => 'SAAS_ANALYTICS_DB.GOLD.',
        RESULT_LIMIT => 50
    )
)

WHERE STATE IN ('FAILED', 'UPSTREAM_FAILED')

ORDER BY REFRESH_START_TIME DESC;


-- ============================================================
-- SECTION 12: IMPLEMENTATION ASSUMPTIONS
-- ============================================================

-- 1. REVENUE DEFINITION
--
--    Revenue metrics represent current recurring subscription
--    revenue rather than collected payments or recognized revenue.
--
--    ARR represents annualized MRR rather than a forecast
--    of actual annual cash collections.


-- 2. CURRENCY
--
--    Company-level monetary aggregation requires a common
--    currency.
--
--    Multi-currency reporting would require currency-specific
--    aggregation or an explicit currency conversion model.


-- 3. REFRESH BEHAVIOR
--
--    The five-minute target lag is a freshness objective.
--    Actual refresh latency may vary depending on workload
--    and available computation resources.


-- 4. ANALYTICS RESPONSIBILITIES
--
--    Dynamic Tables maintain current recurring revenue
--    aggregates inside Snowflake.
--
--    The dbt layer provides dimensional models, historical
--    revenue analysis, retention metrics and reporting models.


-- 5. DEPLOYMENT
--
--    IF NOT EXISTS protects existing Dynamic Tables from
--    accidental replacement.
--
--    Changes to deployed definitions should be reviewed
--    and applied through a controlled deployment process.


-- ============================================================
-- END OF DYNAMIC TABLES IMPLEMENTATION
-- ============================================================