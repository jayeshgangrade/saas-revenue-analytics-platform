-- ============================================================
-- PROJECT: SaaS Revenue & Customer Intelligence Platform
-- MODULE: Historical Revenue Validation
--
-- PURPOSE:
--   1. Validate dimensional models.
--   2. Verify historical subscription version coverage.
--   3. Validate monthly fact table granularity.
--   4. Reconcile historical recurring revenue.
--   5. Inspect customer revenue movements.
--   6. Investigate churn and retention limitations.
--
-- IMPORTANT:
--   Historical revenue metrics depend on captured
--   subscription history.
--
--   Missing earlier subscription versions can cause
--   incomplete historical MRR and retention calculations.
--
--   This script performs read-only validation.
-- ============================================================


USE ROLE ACCOUNTADMIN;
USE WAREHOUSE TRANSFORM_WH;
USE DATABASE SAAS_ANALYTICS_DB;
USE SCHEMA DBT_DEV;


-- ============================================================
-- SECTION 1: VALIDATE CALENDAR DIMENSION
-- ============================================================

-- Verify date coverage, business key uniqueness
-- and month-end dates.

SELECT
    COUNT(*) AS TOTAL_ROWS,

    COUNT(DISTINCT DATE_KEY) AS UNIQUE_KEYS,

    COUNT(DISTINCT CALENDAR_DATE) AS UNIQUE_DATES,

    COUNT(*) - COUNT(DISTINCT DATE_KEY)
        AS DUPLICATE_OR_NULL_KEYS,

    MIN(CALENDAR_DATE) AS FIRST_DATE,

    MAX(CALENDAR_DATE) AS LAST_DATE,

    COUNT_IF(IS_MONTH_END) AS MONTH_ENDS

FROM DBT_DEV.DIM_DATE;


-- Verify continuous daily calendar coverage.

SELECT
    MIN(CALENDAR_DATE) AS FIRST_DATE,

    MAX(CALENDAR_DATE) AS LAST_DATE,

    DATEDIFF(
        DAY,
        MIN(CALENDAR_DATE),
        MAX(CALENDAR_DATE)
    ) + 1 AS EXPECTED_DATES,

    COUNT(DISTINCT CALENDAR_DATE) AS ACTUAL_DATES,

    CASE

        WHEN COUNT(DISTINCT CALENDAR_DATE) =
            DATEDIFF(
                DAY,
                MIN(CALENDAR_DATE),
                MAX(CALENDAR_DATE)
            ) + 1

        THEN 'PASS'

        ELSE 'FAIL'

    END AS CALENDAR_COVERAGE_STATUS

FROM DBT_DEV.DIM_DATE;


-- ============================================================
-- SECTION 2: VALIDATE CUSTOMER DIMENSION
-- ============================================================

SELECT
    COUNT(*) AS TOTAL_CUSTOMERS,

    COUNT(DISTINCT CUSTOMER_ID) AS UNIQUE_CUSTOMERS,

    COUNT(*) - COUNT(DISTINCT CUSTOMER_ID)
        AS DUPLICATE_OR_NULL_KEYS,

    COUNT_IF(
        UPPER(TRIM(REGION)) = 'UNKNOWN'
    ) AS UNKNOWN_REGION,

    COUNT_IF(REGION IS NULL) AS NULL_REGION

FROM DBT_DEV.DIM_CUSTOMER;


-- ============================================================
-- SECTION 3: VALIDATE PLAN DIMENSION
-- ============================================================

SELECT *

FROM DBT_DEV.DIM_PLAN

ORDER BY PLAN_ID;


-- Expected:
--   DUPLICATE_OR_NULL_KEYS = 0

SELECT
    COUNT(*) AS TOTAL_PLANS,

    COUNT(DISTINCT PLAN_ID) AS UNIQUE_PLANS,

    COUNT(*) - COUNT(DISTINCT PLAN_ID)
        AS DUPLICATE_OR_NULL_KEYS

FROM DBT_DEV.DIM_PLAN;


-- ============================================================
-- SECTION 4: VERIFY SUBSCRIPTION HISTORY ACCESS
-- ============================================================

-- Development and production privileges are configured in:
--
--   dbt_setup.sql
--   dbt_production_setup.sql
--
-- Inspect existing permissions without modifying them.

SHOW GRANTS ON VIEW GOLD.DIM_SUBSCRIPTION_HISTORY;


-- ============================================================
-- SECTION 5: VALIDATE HISTORICAL SUBSCRIPTION STAGING
-- ============================================================

-- Verify captured subscription versions and their
-- deterministic surrogate keys.

SELECT
    COUNT(*) AS TOTAL_VERSIONS,

    COUNT(DISTINCT SUBSCRIPTION_SK) AS UNIQUE_KEYS,

    COUNT(DISTINCT SUBSCRIPTION_ID)
        AS TOTAL_SUBSCRIPTIONS,

    COUNT(*) - COUNT(DISTINCT SUBSCRIPTION_SK)
        AS DUPLICATE_OR_NULL_KEYS,

    COUNT_IF(IS_CURRENT) AS CURRENT_VERSIONS

FROM DBT_DEV.STG_SUBSCRIPTION_HISTORY;


-- Compare source and staging version counts.

SELECT
    'GOLD' AS DATA_LAYER,

    COUNT(*) AS TOTAL_VERSIONS,

    COUNT(DISTINCT SUBSCRIPTION_ID)
        AS UNIQUE_SUBSCRIPTIONS

FROM GOLD.DIM_SUBSCRIPTION_HISTORY

UNION ALL

SELECT
    'DBT_STAGING',

    COUNT(*),

    COUNT(DISTINCT SUBSCRIPTION_ID)

FROM DBT_DEV.STG_SUBSCRIPTION_HISTORY;


-- ============================================================
-- SECTION 6: VALIDATE MONTHLY SUBSCRIPTION FACT GRAIN
-- ============================================================

-- Expected grain:
-- One record per subscription and reporting month.

SELECT
    COUNT(*) AS TOTAL_ROWS,

    COUNT(
        DISTINCT SUBSCRIPTION_ID, MONTH_END_DATE
    ) AS UNIQUE_SUBSCRIPTION_MONTHS,

    COUNT(*) - COUNT(
        DISTINCT SUBSCRIPTION_ID, MONTH_END_DATE
    ) AS DUPLICATE_OR_NULL_KEYS,

    MIN(MONTH_END_DATE) AS FIRST_MONTH,

    MAX(MONTH_END_DATE) AS LAST_MONTH

FROM DBT_DEV.FCT_MONTHLY_SUBSCRIPTION;


-- Identify duplicate or invalid monthly business keys.
--
-- Expected result: Zero rows.

SELECT
    SUBSCRIPTION_ID,
    MONTH_END_DATE,

    COUNT(*) AS RECORD_COUNT

FROM DBT_DEV.FCT_MONTHLY_SUBSCRIPTION

GROUP BY
    SUBSCRIPTION_ID,
    MONTH_END_DATE

HAVING COUNT(*) > 1
    OR SUBSCRIPTION_ID IS NULL
    OR MONTH_END_DATE IS NULL;


-- ============================================================
-- SECTION 7: REVIEW HISTORICAL MONTHLY REVENUE
-- ============================================================

-- Historical MRR represents recurring revenue at each
-- reporting month-end based on captured subscription states.

SELECT *

FROM DBT_DEV.FCT_MONTHLY_REVENUE

ORDER BY
    MONTH_END_DATE DESC,
    CURRENCY;


-- ============================================================
-- SECTION 8: VALIDATE CUSTOMER MONTHLY REVENUE GRAIN
-- ============================================================

-- Expected grain:
-- One record per customer, reporting month and currency.

SELECT
    COUNT(*) AS TOTAL_ROWS,

    COUNT(
        DISTINCT
        CUSTOMER_ID,
        MONTH_END_DATE,
        CURRENCY
    ) AS UNIQUE_CUSTOMER_MONTHS,

    COUNT(*) - COUNT(
        DISTINCT
        CUSTOMER_ID,
        MONTH_END_DATE,
        CURRENCY
    ) AS DUPLICATE_OR_NULL_KEYS

FROM DBT_DEV.INT_CUSTOMER_MONTHLY_REVENUE;


-- Identify duplicate or invalid customer reporting keys.
--
-- Expected result: Zero rows.

SELECT
    CUSTOMER_ID,
    MONTH_END_DATE,
    CURRENCY,

    COUNT(*) AS RECORD_COUNT

FROM DBT_DEV.INT_CUSTOMER_MONTHLY_REVENUE

GROUP BY
    CUSTOMER_ID,
    MONTH_END_DATE,
    CURRENCY

HAVING COUNT(*) > 1
    OR CUSTOMER_ID IS NULL
    OR MONTH_END_DATE IS NULL
    OR CURRENCY IS NULL;


-- ============================================================
-- SECTION 9: HISTORICAL REVENUE RECONCILIATION
-- ============================================================

-- Reconcile MRR between:
--
--   1. Subscription-level monthly revenue.
--   2. Customer-level monthly revenue.
--   3. Monthly aggregated revenue.
--
-- Compare each reporting month and currency independently.
--
-- Expected result: Zero rows after successful dbt build.

WITH REVENUE_COMPARISON AS
(
    SELECT
        'SUBSCRIPTION' AS MODEL_LAYER,

        MONTH_END_DATE,
        CURRENCY,

        SUM(MRR) AS MRR

    FROM DBT_DEV.FCT_MONTHLY_SUBSCRIPTION

    GROUP BY
        MONTH_END_DATE,
        CURRENCY

    UNION ALL

    SELECT
        'CUSTOMER',

        MONTH_END_DATE,
        CURRENCY,

        SUM(MRR)

    FROM DBT_DEV.INT_CUSTOMER_MONTHLY_REVENUE

    GROUP BY
        MONTH_END_DATE,
        CURRENCY

    UNION ALL

    SELECT
        'MONTHLY_REVENUE',

        MONTH_END_DATE,
        CURRENCY,

        SUM(MRR)

    FROM DBT_DEV.FCT_MONTHLY_REVENUE

    GROUP BY
        MONTH_END_DATE,
        CURRENCY
)

SELECT
    MONTH_END_DATE,
    CURRENCY,

    MAX(
        IFF(MODEL_LAYER = 'SUBSCRIPTION', MRR, NULL)
    ) AS SUBSCRIPTION_MRR,

    MAX(
        IFF(MODEL_LAYER = 'CUSTOMER', MRR, NULL)
    ) AS CUSTOMER_MRR,

    MAX(
        IFF(MODEL_LAYER = 'MONTHLY_REVENUE', MRR, NULL)
    ) AS AGGREGATED_MRR,

    COUNT(DISTINCT MODEL_LAYER) AS AVAILABLE_LAYERS

FROM REVENUE_COMPARISON

GROUP BY
    MONTH_END_DATE,
    CURRENCY

HAVING COUNT(DISTINCT MODEL_LAYER) <> 3
    OR COUNT(MRR) <> 3
    OR MIN(MRR) <> MAX(MRR)

ORDER BY MONTH_END_DATE DESC, CURRENCY;


-- ============================================================
-- SECTION 10: INVESTIGATE HISTORICAL COVERAGE
-- ============================================================

-- Retrieve the earliest captured version of each
-- subscription.
--
-- Compare its effective date against the original
-- subscription start date.
--
-- A later first version indicates that the source does
-- not contain a captured state for the entire lifetime.

WITH FIRST_VERSIONS AS
(
    SELECT
        SUBSCRIPTION_ID,
        START_DATE,
        VALID_FROM,
        CANCELLATION_DATE,
        SUBSCRIPTION_STATUS

    FROM DBT_DEV.STG_SUBSCRIPTION_HISTORY

    QUALIFY ROW_NUMBER() OVER
    (
        PARTITION BY SUBSCRIPTION_ID
        ORDER BY VALID_FROM
    ) = 1
)

SELECT
    SUBSCRIPTION_STATUS,

    COUNT(*) AS TOTAL_SUBSCRIPTIONS,

    COUNT_IF(
        TO_DATE(VALID_FROM) = START_DATE
    ) AS HISTORY_FROM_START,

    COUNT_IF(
        TO_DATE(VALID_FROM) > START_DATE
    ) AS HISTORY_STARTED_LATE,

    COUNT_IF(
        TO_DATE(VALID_FROM) < START_DATE
    ) AS HISTORY_BEFORE_START

FROM FIRST_VERSIONS

GROUP BY SUBSCRIPTION_STATUS;


-- ============================================================
-- SECTION 11: INVESTIGATE INITIALLY CANCELLED SUBSCRIPTIONS
-- ============================================================

-- Identify subscriptions whose earliest captured version
-- is already cancelled and begins after their start date.
--
-- The capture of a cancelled version does not reconstruct
-- the preceding active subscription period.

WITH FIRST_VERSIONS AS
(
    SELECT
        SUBSCRIPTION_ID,
        START_DATE,
        CANCELLATION_DATE,
        VALID_FROM,
        SUBSCRIPTION_STATUS

    FROM DBT_DEV.STG_SUBSCRIPTION_HISTORY

    QUALIFY ROW_NUMBER() OVER
    (
        PARTITION BY SUBSCRIPTION_ID
        ORDER BY VALID_FROM
    ) = 1
)

SELECT
    COUNT(*) AS TOTAL_AFFECTED,

    COUNT_IF(
        TO_DATE(VALID_FROM) = CANCELLATION_DATE
    ) AS MATCHES_CANCELLATION_DATE,

    MIN(
        DATEDIFF(
            DAY,
            START_DATE,
            TO_DATE(VALID_FROM)
        )
    ) AS MIN_MISSING_DAYS,

    MAX(
        DATEDIFF(
            DAY,
            START_DATE,
            TO_DATE(VALID_FROM)
        )
    ) AS MAX_MISSING_DAYS,

    ROUND(
        AVG(
            DATEDIFF(
                DAY,
                START_DATE,
                TO_DATE(VALID_FROM)
            )
        ),
        2
    ) AS AVG_MISSING_DAYS

FROM FIRST_VERSIONS

WHERE SUBSCRIPTION_STATUS = 'CANCELLED'

  AND TO_DATE(VALID_FROM) > START_DATE;


-- ============================================================
-- SECTION 12: IDENTIFY CANCELLED SUBSCRIPTIONS WITHOUT
--             CAPTURED ACTIVE HISTORY
-- ============================================================

-- Determine whether currently cancelled subscriptions
-- have any captured active versions.
--
-- This diagnostic helps explain limitations in observed
-- historical churn and revenue retention.

WITH SUBSCRIPTION_COVERAGE AS
(
    SELECT
        SUBSCRIPTION_ID,

        COUNT(*) AS CAPTURED_VERSIONS,

        COUNT_IF(
            SUBSCRIPTION_STATUS = 'ACTIVE'
        ) AS CAPTURED_ACTIVE_VERSIONS,

        COUNT_IF(
            IS_CURRENT = TRUE
            AND SUBSCRIPTION_STATUS = 'CANCELLED'
        ) AS CURRENT_CANCELLED_VERSION

    FROM DBT_DEV.STG_SUBSCRIPTION_HISTORY

    GROUP BY SUBSCRIPTION_ID
)

SELECT
    COUNT(*) AS TOTAL_SUBSCRIPTIONS,

    COUNT_IF(
        CURRENT_CANCELLED_VERSION = 1
    ) AS CURRENT_CANCELLED_SUBSCRIPTIONS,

    COUNT_IF(
        CURRENT_CANCELLED_VERSION = 1
        AND CAPTURED_ACTIVE_VERSIONS = 0
    ) AS CANCELLED_WITHOUT_ACTIVE_HISTORY,

    COUNT_IF(
        CAPTURED_VERSIONS > 1
    ) AS SUBSCRIPTIONS_WITH_MULTIPLE_VERSIONS

FROM SUBSCRIPTION_COVERAGE;


-- ============================================================
-- SECTION 13: VALIDATE CUSTOMER REVENUE MOVEMENTS
-- ============================================================

-- Inspect classified revenue movements by currency.
--
-- Movement types are derived from observed customer
-- monthly recurring revenue changes.

SELECT
    CURRENCY,

    MOVEMENT_TYPE,

    COUNT(*) AS TOTAL_RECORDS,

    SUM(MRR_CHANGE) AS NET_MRR_CHANGE

FROM DBT_DEV.INT_CUSTOMER_REVENUE_MOVEMENT

GROUP BY
    CURRENCY,
    MOVEMENT_TYPE

ORDER BY
    CURRENCY,
    TOTAL_RECORDS DESC;


-- ============================================================
-- SECTION 14: IDENTIFY OBSERVED SUBSCRIPTION CANCELLATIONS
-- ============================================================

-- Detect transitions from active to inactive between
-- consecutive reporting months.
--
-- The absence of an observed transition does not prove
-- that a subscription never cancelled.
--
-- Earlier active versions may be missing from the source.

WITH SUBSCRIPTION_MOVEMENTS AS
(
    SELECT
        SUBSCRIPTION_ID,

        MONTH_END_DATE,

        IS_ACTIVE,

        LAG(IS_ACTIVE) OVER
        (
            PARTITION BY SUBSCRIPTION_ID
            ORDER BY MONTH_END_DATE
        ) AS PREVIOUS_IS_ACTIVE,

        LAG(MONTH_END_DATE) OVER
        (
            PARTITION BY SUBSCRIPTION_ID
            ORDER BY MONTH_END_DATE
        ) AS PREVIOUS_MONTH

    FROM DBT_DEV.FCT_MONTHLY_SUBSCRIPTION
)

SELECT
    COUNT(*) AS OBSERVED_CANCELLATIONS

FROM SUBSCRIPTION_MOVEMENTS

WHERE PREVIOUS_IS_ACTIVE = 1

  AND IS_ACTIVE = 0

  AND DATEDIFF(
      MONTH,
      PREVIOUS_MONTH,
      MONTH_END_DATE
  ) = 1;


-- ============================================================
-- SECTION 15: REVIEW MONTHLY REVENUE RETENTION
-- ============================================================

-- Inspect recurring revenue movement and retention metrics
-- by reporting month and currency.

SELECT
    MONTH_END_DATE,
    CURRENCY,

    OPENING_MRR,
    CLOSING_MRR,

    NEW_MRR,
    EXPANSION_MRR,
    CONTRACTION_MRR,
    CHURNED_MRR,
    REACTIVATION_MRR,

    NRR_PCT,
    GRR_PCT,
    CUSTOMER_CHURN_PCT

FROM DBT_DEV.FCT_MONTHLY_REVENUE_RETENTION

ORDER BY
    MONTH_END_DATE DESC,
    CURRENCY;


-- ============================================================
-- SECTION 16: VERIFY RETENTION MODEL GRAIN
-- ============================================================

-- Expected grain:
-- One record per reporting month and currency.
--
-- Expected result: Zero rows.

SELECT
    MONTH_END_DATE,
    CURRENCY,

    COUNT(*) AS RECORD_COUNT

FROM DBT_DEV.FCT_MONTHLY_REVENUE_RETENTION

GROUP BY
    MONTH_END_DATE,
    CURRENCY

HAVING COUNT(*) > 1
    OR MONTH_END_DATE IS NULL
    OR CURRENCY IS NULL;


-- ============================================================
-- SECTION 17: RECONCILE REVENUE AND RETENTION MODELS
-- ============================================================

-- Closing MRR in the retention model should match
-- the corresponding historical monthly revenue.
--
-- Expected result: Zero rows.
--
-- Compare equivalent reporting months and currencies.

SELECT
    COALESCE(R.MONTH_END_DATE, T.MONTH_END_DATE)
        AS MONTH_END_DATE,

    COALESCE(R.CURRENCY, T.CURRENCY)
        AS CURRENCY,

    R.MRR AS MONTHLY_REVENUE_MRR,

    T.CLOSING_MRR AS RETENTION_CLOSING_MRR

FROM DBT_DEV.FCT_MONTHLY_REVENUE R

FULL OUTER JOIN DBT_DEV.FCT_MONTHLY_REVENUE_RETENTION T

    ON R.MONTH_END_DATE = T.MONTH_END_DATE

    AND R.CURRENCY = T.CURRENCY

WHERE R.MONTH_END_DATE IS NULL
   OR T.MONTH_END_DATE IS NULL
   OR R.MRR IS DISTINCT FROM T.CLOSING_MRR

ORDER BY MONTH_END_DATE DESC, CURRENCY;


-- ============================================================
-- SECTION 18: RETENTION METRIC RANGE VALIDATION
-- ============================================================

-- GRR and customer churn percentages are expected
-- to remain between 0% and 100% when defined.
--
-- NRR may exceed 100% because existing customer
-- expansion can exceed lost recurring revenue.
--
-- Expected result: Zero rows.

SELECT
    MONTH_END_DATE,
    CURRENCY,
    OPENING_MRR,
    CLOSING_MRR,
    NRR_PCT,
    GRR_PCT,
    CUSTOMER_CHURN_PCT

FROM DBT_DEV.FCT_MONTHLY_REVENUE_RETENTION

WHERE GRR_PCT < 0
   OR GRR_PCT > 100
   OR CUSTOMER_CHURN_PCT < 0
   OR CUSTOMER_CHURN_PCT > 100
   OR NRR_PCT < 0;


-- ============================================================
-- SECTION 19: HISTORICAL COVERAGE ASSUMPTIONS AND LIMITATIONS
-- ============================================================

-- 1. CAPTURED SUBSCRIPTION HISTORY
--
--    Historical revenue is derived from subscription
--    versions available in the source datasets.
--
--    The effective start of a captured version is not
--    necessarily the original subscription start date.


-- 2. INITIALLY CANCELLED SUBSCRIPTIONS
--
--    Some subscriptions were already cancelled in the
--    initial historical dataset.
--
--    Their preceding active versions were not available
--    in the captured subscription history.


-- 3. IMPACT ON REVENUE RETENTION
--
--    Missing active versions can prevent the monthly
--    model from observing historical active-to-inactive
--    transitions.
--
--    Consequently, churned MRR and customer churn can be
--    understated, while retention can be overstated.
--
--    Results such as 100% GRR or 0% churn must therefore
--    be interpreted in the context of historical coverage.


-- 4. REVENUE RECONCILIATION
--
--    Matching MRR across subscription, customer and
--    aggregated models confirms internal consistency.
--
--    It does not establish completeness of the
--    underlying historical source data.


-- 5. REPORTING GRAIN
--
--    Historical recurring revenue is validated
--    independently for each reporting month and currency.
--
--    Summing monthly MRR across periods does not represent
--    current MRR.


-- 6. FUTURE IMPROVEMENT
--
--    Extend the synthetic source generator to provide
--    complete historical subscription lifecycle events.
--
--    Rebuild historical models and validate retention
--    calculations against known simulated movements.


-- ============================================================
-- END OF HISTORICAL REVENUE VALIDATION
-- ============================================================