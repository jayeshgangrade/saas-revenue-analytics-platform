-- ============================================================
-- PROJECT: SaaS Revenue & Customer Intelligence Platform
-- MODULE: Slowly Changing Dimension Type 2
--
-- PURPOSE:
--   1. Build a historical subscription dimension.
--   2. Generate deterministic surrogate keys.
--   3. Maintain subscription validity intervals.
--   4. Support point-in-time revenue analysis.
--   5. Provide historical subscription data to dbt.
--
-- SOURCE:
--   SILVER.SUBSCRIPTION_VERSIONS
--
-- TARGET:
--   GOLD.DIM_SUBSCRIPTION_HISTORY
--
-- IMPLEMENTATION:
--   Subscription versions are physically preserved in Silver.
--   Gold exposes SCD Type 2 validity intervals through a view.
--
-- IMPORTANT:
--   Historical coverage is limited to captured source versions.
--   Subscription states that were never supplied by the source
--   cannot be reconstructed reliably.
-- ============================================================


USE ROLE ACCOUNTADMIN;
USE DATABASE SAAS_ANALYTICS_DB;
USE SCHEMA GOLD;
USE WAREHOUSE TRANSFORM_WH;


-- ============================================================
-- SECTION 1: VERIFY SOURCE VERSION UNIQUENESS
-- ============================================================

-- SUBSCRIPTION_ID + UPDATED_AT identifies a captured version.
--
-- Expected result: Zero rows.
-- Duplicate version keys must be investigated because they
-- can produce invalid validity intervals and surrogate keys.

SELECT
    SUBSCRIPTION_ID,
    UPDATED_AT,
    COUNT(*) AS VERSION_COUNT

FROM SILVER.SUBSCRIPTION_VERSIONS

GROUP BY
    SUBSCRIPTION_ID,
    UPDATED_AT

HAVING COUNT(*) > 1
    OR SUBSCRIPTION_ID IS NULL
    OR UPDATED_AT IS NULL;


-- ============================================================
-- SECTION 2: CREATE SCD TYPE 2 DIMENSION
-- ============================================================

-- VALID_FROM:
--   Beginning of the captured subscription version.
--
-- VALID_TO:
--   Beginning of the next captured subscription version.
--
-- Validity intervals use the following convention:
--
--   VALID_FROM <= reporting timestamp < VALID_TO
--
-- NULL VALID_TO identifies the latest captured version.
--
-- COPY GRANTS preserves existing explicit access privileges
-- other than ownership when replacing the view.

CREATE OR REPLACE VIEW GOLD.DIM_SUBSCRIPTION_HISTORY
COPY GRANTS
AS

WITH VERSION_HISTORY AS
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

        -- Beginning of the captured version's validity period.

        UPDATED_AT AS VALID_FROM,

        -- Beginning of the next captured version.

        LEAD(UPDATED_AT) OVER
        (
            PARTITION BY SUBSCRIPTION_ID
            ORDER BY UPDATED_AT
        ) AS VALID_TO

    FROM SILVER.SUBSCRIPTION_VERSIONS
)

SELECT

    -- Deterministic surrogate key based on the subscription
    -- business key and source version timestamp.

    SHA2(
        CONCAT(
            TO_VARCHAR(SUBSCRIPTION_ID),
            '|',
            TO_VARCHAR(
                VALID_FROM,
                'YYYY-MM-DD HH24:MI:SS.FF9'
            )
        ),
        256
    ) AS SUBSCRIPTION_SK,

    SUBSCRIPTION_ID,
    CUSTOMER_ID,
    PLAN_ID,
    START_DATE,
    CANCELLATION_DATE,
    SUBSCRIPTION_STATUS,
    MONTHLY_AMOUNT,
    CURRENCY,
    VALID_FROM,
    VALID_TO,

    -- The latest version may represent either an active
    -- or a cancelled subscription.

    CASE
        WHEN VALID_TO IS NULL THEN TRUE
        ELSE FALSE
    END AS IS_CURRENT

FROM VERSION_HISTORY;


-- ============================================================
-- SECTION 3: VERIFY SCD TYPE 2 RECORD COUNTS
-- ============================================================

-- Compare total versions, distinct subscription IDs,
-- unique surrogate keys and current/historical versions.

SELECT
    COUNT(*) AS TOTAL_VERSIONS,

    COUNT(DISTINCT SUBSCRIPTION_ID)
        AS DISTINCT_SUBSCRIPTIONS,

    COUNT(DISTINCT SUBSCRIPTION_SK)
        AS DISTINCT_SURROGATE_KEYS,

    COUNT_IF(IS_CURRENT = TRUE)
        AS CURRENT_VERSIONS,

    COUNT_IF(IS_CURRENT = FALSE)
        AS HISTORICAL_VERSIONS

FROM GOLD.DIM_SUBSCRIPTION_HISTORY;


-- ============================================================
-- SECTION 4: INSPECT SUBSCRIPTIONS WITH MULTIPLE VERSIONS
-- ============================================================

-- Demonstrate captured subscription changes over time,
-- including plan, amount and status changes.

SELECT
    SUBSCRIPTION_SK,
    SUBSCRIPTION_ID,
    PLAN_ID,
    MONTHLY_AMOUNT,
    CURRENCY,
    SUBSCRIPTION_STATUS,
    VALID_FROM,
    VALID_TO,
    IS_CURRENT

FROM GOLD.DIM_SUBSCRIPTION_HISTORY

QUALIFY COUNT(*) OVER
(
    PARTITION BY SUBSCRIPTION_ID
) > 1

ORDER BY
    SUBSCRIPTION_ID,
    VALID_FROM

LIMIT 30;


-- ============================================================
-- SECTION 5: VALIDATE SCD TYPE 2 DIMENSION
-- ============================================================

-- CHECK 1: Verify surrogate key uniqueness.
-- Expected result: Zero rows.

SELECT
    SUBSCRIPTION_SK,
    COUNT(*) AS RECORD_COUNT

FROM GOLD.DIM_SUBSCRIPTION_HISTORY

GROUP BY SUBSCRIPTION_SK

HAVING COUNT(*) > 1
    OR SUBSCRIPTION_SK IS NULL;


-- CHECK 2: Every captured subscription must have exactly
-- one current version, including cancelled subscriptions.
-- Expected result: Zero rows.

SELECT
    SUBSCRIPTION_ID,
    SUM(IFF(IS_CURRENT, 1, 0)) AS CURRENT_COUNT

FROM GOLD.DIM_SUBSCRIPTION_HISTORY

GROUP BY SUBSCRIPTION_ID

HAVING SUM(IFF(IS_CURRENT, 1, 0)) <> 1;


-- CHECK 3: Verify validity periods.
-- Expected result: Zero rows.

SELECT *

FROM GOLD.DIM_SUBSCRIPTION_HISTORY

WHERE VALID_FROM IS NULL
   OR VALID_TO <= VALID_FROM;


-- CHECK 4: Verify current flag consistency.
-- Expected result: Zero rows.

SELECT *

FROM GOLD.DIM_SUBSCRIPTION_HISTORY

WHERE (IS_CURRENT = TRUE AND VALID_TO IS NOT NULL)
   OR (IS_CURRENT = FALSE AND VALID_TO IS NULL)
   OR IS_CURRENT IS NULL;


-- ============================================================
-- SECTION 6: VERIFY CURRENT STATE CONSISTENCY
-- ============================================================

-- The latest captured version must match the corresponding
-- current subscription record in Silver.
--
-- Identify missing records or mismatched business attributes.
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

    S.PLAN_ID AS SILVER_PLAN_ID,
    H.PLAN_ID AS HISTORY_PLAN_ID,

    S.MONTHLY_AMOUNT AS SILVER_MONTHLY_AMOUNT,
    H.MONTHLY_AMOUNT AS HISTORY_MONTHLY_AMOUNT,

    S.SUBSCRIPTION_STATUS AS SILVER_STATUS,
    H.SUBSCRIPTION_STATUS AS HISTORY_STATUS,

    S.UPDATED_AT AS SILVER_UPDATED_AT,
    H.VALID_FROM AS HISTORY_VALID_FROM

FROM SILVER.SUBSCRIPTIONS S

FULL OUTER JOIN CURRENT_HISTORY H
    ON S.SUBSCRIPTION_ID = H.SUBSCRIPTION_ID

WHERE S.SUBSCRIPTION_ID IS NULL
   OR H.SUBSCRIPTION_ID IS NULL
   OR S.CUSTOMER_ID IS DISTINCT FROM H.CUSTOMER_ID
   OR S.PLAN_ID IS DISTINCT FROM H.PLAN_ID
   OR S.START_DATE IS DISTINCT FROM H.START_DATE
   OR S.CANCELLATION_DATE IS DISTINCT FROM H.CANCELLATION_DATE
   OR S.SUBSCRIPTION_STATUS IS DISTINCT FROM H.SUBSCRIPTION_STATUS
   OR S.MONTHLY_AMOUNT IS DISTINCT FROM H.MONTHLY_AMOUNT
   OR S.CURRENCY IS DISTINCT FROM H.CURRENCY
   OR S.UPDATED_AT IS DISTINCT FROM H.VALID_FROM;


-- ============================================================
-- SECTION 7: HISTORICAL COVERAGE ANALYSIS
-- ============================================================

-- Inspect captured historical coverage.
--
-- A subscription may have a current cancelled version but
-- no previously captured active version.
--
-- This limits historical MRR, churn and retention analysis.
-- Missing active versions are not fabricated.

WITH SUBSCRIPTION_COVERAGE AS
(
    SELECT
        SUBSCRIPTION_ID,

        COUNT(*) AS TOTAL_VERSIONS,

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

    COUNT_IF(TOTAL_VERSIONS > 1)
        AS SUBSCRIPTIONS_WITH_MULTIPLE_VERSIONS,

    COUNT_IF(CURRENT_CANCELLED_VERSION = 1)
        AS CURRENT_CANCELLED_SUBSCRIPTIONS,

    COUNT_IF(
        CURRENT_CANCELLED_VERSION = 1
        AND CAPTURED_ACTIVE_VERSIONS = 0
    ) AS CANCELLED_WITHOUT_CAPTURED_ACTIVE_HISTORY

FROM SUBSCRIPTION_COVERAGE;


-- ============================================================
-- SECTION 8: HISTORICAL MRR ANALYSIS
-- ============================================================

-- Calculate historical MRR using a point-in-time query.
--
-- Only versions valid at the selected reporting timestamp
-- are included.
--
-- The example reporting timestamp is interpreted as UTC.
-- Results reflect captured history, not reconstructed
-- subscription lifecycle history.
--
-- Group by currency to avoid combining unconverted amounts.

WITH REPORTING_TIMESTAMP AS
(
    SELECT
        '2026-12-01 00:00:00'::TIMESTAMP_NTZ
            AS AS_OF_TIMESTAMP
)

SELECT
    R.AS_OF_TIMESTAMP,
    H.CURRENCY,

    COUNT(*) AS ACTIVE_SUBSCRIPTIONS,

    SUM(H.MONTHLY_AMOUNT) AS HISTORICAL_MRR

FROM GOLD.DIM_SUBSCRIPTION_HISTORY H

CROSS JOIN REPORTING_TIMESTAMP R

WHERE H.VALID_FROM <= R.AS_OF_TIMESTAMP

  AND (
        H.VALID_TO > R.AS_OF_TIMESTAMP
        OR H.VALID_TO IS NULL
  )

  AND H.SUBSCRIPTION_STATUS = 'ACTIVE'

GROUP BY
    R.AS_OF_TIMESTAMP,
    H.CURRENCY;


-- ============================================================
-- SECTION 9: CURRENT MRR FROM SUBSCRIPTION HISTORY
-- ============================================================

-- Current MRR includes only the latest active versions.
-- Cancelled subscriptions retain current versions but do
-- not contribute to active recurring revenue.

SELECT
    CURRENCY,

    COUNT(*) AS ACTIVE_SUBSCRIPTIONS,

    SUM(MONTHLY_AMOUNT) AS CURRENT_MRR

FROM GOLD.DIM_SUBSCRIPTION_HISTORY

WHERE IS_CURRENT = TRUE
  AND SUBSCRIPTION_STATUS = 'ACTIVE'

GROUP BY CURRENCY;


-- ============================================================
-- SECTION 10: CURRENT MRR RECONCILIATION
-- ============================================================

-- Compare current revenue from the SCD Type 2 dimension
-- with direct aggregation from Silver.
--
-- Expected result: Zero rows.

WITH SILVER_REVENUE AS
(
    SELECT
        CURRENCY,
        COUNT(*) AS ACTIVE_SUBSCRIPTIONS,
        SUM(MONTHLY_AMOUNT) AS MRR

    FROM SILVER.SUBSCRIPTIONS

    WHERE SUBSCRIPTION_STATUS = 'ACTIVE'

    GROUP BY CURRENCY
),

HISTORY_REVENUE AS
(
    SELECT
        CURRENCY,
        COUNT(*) AS ACTIVE_SUBSCRIPTIONS,
        SUM(MONTHLY_AMOUNT) AS MRR

    FROM GOLD.DIM_SUBSCRIPTION_HISTORY

    WHERE IS_CURRENT = TRUE
      AND SUBSCRIPTION_STATUS = 'ACTIVE'

    GROUP BY CURRENCY
)

SELECT
    COALESCE(S.CURRENCY, H.CURRENCY) AS CURRENCY,

    S.ACTIVE_SUBSCRIPTIONS AS SILVER_ACTIVE_SUBSCRIPTIONS,
    H.ACTIVE_SUBSCRIPTIONS AS HISTORY_ACTIVE_SUBSCRIPTIONS,

    S.MRR AS SILVER_MRR,
    H.MRR AS HISTORY_MRR

FROM SILVER_REVENUE S

FULL OUTER JOIN HISTORY_REVENUE H
    ON S.CURRENCY = H.CURRENCY

WHERE S.CURRENCY IS NULL
   OR H.CURRENCY IS NULL
   OR S.ACTIVE_SUBSCRIPTIONS
        IS DISTINCT FROM H.ACTIVE_SUBSCRIPTIONS
   OR S.MRR IS DISTINCT FROM H.MRR;


-- ============================================================
-- SECTION 11: IMPLEMENTATION ASSUMPTIONS AND LIMITATIONS
-- ============================================================

-- 1. VERSION IDENTIFICATION
--
--    SUBSCRIPTION_ID + UPDATED_AT identifies a source version.
--
--    Conflicting records with the same combination require
--    separate source correction or versioning rules.


-- 2. TIMESTAMP NORMALIZATION
--
--    UPDATED_AT represents a normalized UTC source timestamp.
--    Historical validity intervals are derived from this field
--    rather than ingestion timestamps.


-- 3. HISTORICAL COVERAGE
--
--    The initial historical load contains subscription states
--    available at the time of ingestion.
--
--    Some initially cancelled subscriptions do not have an
--    earlier captured active version.
--
--    Historical revenue, churn and retention completeness
--    are therefore dependent on source history availability.


-- 4. CAPTURED VERSION SEMANTICS
--
--    VALID_FROM represents the source version timestamp.
--    It is not automatically backdated to START_DATE.
--
--    Earlier business states are not inferred when the
--    source does not provide sufficient evidence.


-- 5. VIEW-BASED SCD TYPE 2
--
--    Physical subscription versions are maintained in Silver.
--
--    Gold derives surrogate keys, validity intervals and
--    current-version flags through a SQL view.
--
--    New captured versions can change prior validity intervals
--    when late-arriving historical records are processed.


-- 6. CURRENT VERSION VS ACTIVE SUBSCRIPTION
--
--    IS_CURRENT identifies the latest captured version.
--
--    SUBSCRIPTION_STATUS identifies the business state.
--
--    A cancelled subscription can have IS_CURRENT = TRUE
--    without contributing to current MRR.


-- ============================================================
-- END OF SUBSCRIPTION HISTORY SCD TYPE 2
-- ============================================================