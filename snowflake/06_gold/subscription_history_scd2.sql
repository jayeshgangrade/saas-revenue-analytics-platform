-- ============================================================
-- PROJECT: SaaS Revenue & Customer Intelligence Platform
-- MODULE: Slowly Changing Dimension Type 2
--
-- PURPOSE:
--   1. Build a historical subscription dimension.
--   2. Preserve captured subscription versions.
--   3. Reconstruct missing initial active versions where
--      supported by source generation rules and invoice evidence.
--   4. Generate deterministic surrogate keys.
--   5. Maintain subscription validity intervals.
--   6. Support point-in-time revenue and retention analysis.
--
-- SOURCES:
--   SILVER.SUBSCRIPTION_VERSIONS
--   SILVER.INVOICES
--
-- TARGET:
--   GOLD.DIM_SUBSCRIPTION_HISTORY
--
-- IMPLEMENTATION:
--   Captured subscription versions are physically preserved
--   in Silver.
--
--   Gold combines captured versions with evidence-based
--   reconstructed historical versions and exposes SCD Type 2
--   validity intervals through a view.
--
-- IMPORTANT:
--   Reconstruction is specific to this project's synthetic
--   historical data generation rules.
--
--   Reconstructed versions are explicitly identified and must
--   not be interpreted as originally captured source events.
--
--   Bronze and Silver records remain unchanged.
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
--
-- Investigate any violations before creating the dimension.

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

-- Historical source files contain one initial subscription
-- record per subscription.
--
-- For initially cancelled subscriptions, UPDATED_AT represents
-- the cancellation date rather than the subscription start date.
--
-- Consequently, some subscriptions are missing their initial
-- active version even though historical invoices confirm that
-- billing activity existed during their earlier lifecycle.
--
-- Reconstruction is permitted only when:
--
--   1. The earliest captured version is cancelled.
--   2. Cancellation occurred after subscription activation.
--   3. The version originated from a historical source file.
--   4. UPDATED_AT corresponds to the cancellation date.
--   5. An invoice exists on the subscription start date with
--      matching customer, plan, amount and currency.
--   6. Available invoices contain no conflicting business values
--      during the reconstructed period.
--
-- COPY GRANTS preserves existing explicit access privileges
-- other than ownership when replacing the view.


CREATE OR REPLACE VIEW GOLD.DIM_SUBSCRIPTION_HISTORY
COPY GRANTS
AS

WITH CAPTURED_VERSIONS AS
(
    -- Retrieve genuine subscription versions from Silver.
    -- Preserve the source filename for historical eligibility.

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
        SOURCE_FILE

    FROM SILVER.SUBSCRIPTION_VERSIONS
),


FIRST_VERSION AS
(
    -- Identify the earliest available captured version
    -- for each subscription.

    SELECT *

    FROM CAPTURED_VERSIONS

    QUALIFY ROW_NUMBER() OVER
    (
        PARTITION BY SUBSCRIPTION_ID
        ORDER BY UPDATED_AT
    ) = 1
),


MISSING_HISTORY AS
(
    -- Identify initially cancelled historical subscriptions
    -- that are missing an earlier active version.
    --
    -- Subscriptions cancelled on their start date are excluded
    -- because they have no positive-length active interval
    -- under the source's date-level semantics.
    --
    -- Incremental source versions are not used to infer
    -- missing initial subscription states.

    SELECT
        SUBSCRIPTION_ID,
        CUSTOMER_ID,
        PLAN_ID,
        START_DATE,
        CANCELLATION_DATE,
        MONTHLY_AMOUNT,
        CURRENCY,
        UPDATED_AT

    FROM FIRST_VERSION

    WHERE SUBSCRIPTION_STATUS = 'CANCELLED'

      AND START_DATE IS NOT NULL

      AND CANCELLATION_DATE IS NOT NULL

      AND CANCELLATION_DATE > START_DATE

      AND TO_DATE(UPDATED_AT) = CANCELLATION_DATE

      AND SOURCE_FILE ILIKE '%subscriptions_historical_%'
),


INVOICE_EVIDENCE AS
(
    -- Validate reconstruction candidates against Silver invoices.
    --
    -- The historical generator assigns a fixed subscription
    -- plan and monthly amount during the initial lifecycle.
    --
    -- Its invoice generator creates the first invoice on the
    -- subscription start date using the same business values.
    --
    -- Require matching evidence and reject conflicting invoices.

    SELECT
        M.SUBSCRIPTION_ID,

        COUNT(
            CASE
                WHEN I.INVOICE_DATE = M.START_DATE
                 AND I.CUSTOMER_ID = M.CUSTOMER_ID
                 AND I.PLAN_ID = M.PLAN_ID
                 AND I.INVOICE_AMOUNT = M.MONTHLY_AMOUNT
                 AND I.CURRENCY = M.CURRENCY

                THEN 1
            END
        ) AS MATCHING_START_INVOICES,

        COUNT(
            CASE
                WHEN I.CUSTOMER_ID IS DISTINCT FROM M.CUSTOMER_ID
                  OR I.PLAN_ID IS DISTINCT FROM M.PLAN_ID
                  OR I.INVOICE_AMOUNT IS DISTINCT FROM M.MONTHLY_AMOUNT
                  OR I.CURRENCY IS DISTINCT FROM M.CURRENCY

                THEN 1
            END
        ) AS CONFLICTING_INVOICES

    FROM MISSING_HISTORY M

    INNER JOIN SILVER.INVOICES I
        ON M.SUBSCRIPTION_ID = I.SUBSCRIPTION_ID

       AND I.INVOICE_DATE >= M.START_DATE

       AND I.INVOICE_DATE <= M.CANCELLATION_DATE

    GROUP BY M.SUBSCRIPTION_ID
),


RECONSTRUCTED_VERSIONS AS
(
    -- Reconstruct the initial active state only when
    -- sufficient supporting evidence exists.
    --
    -- The reconstructed version begins at START_DATE.
    --
    -- CANCELLATION_DATE is NULL because the subscription
    -- represents its earlier active state, before cancellation.

    SELECT
        M.SUBSCRIPTION_ID,
        M.CUSTOMER_ID,
        M.PLAN_ID,
        M.START_DATE,

        NULL::DATE AS CANCELLATION_DATE,

        'ACTIVE' AS SUBSCRIPTION_STATUS,

        M.MONTHLY_AMOUNT,
        M.CURRENCY,

        M.START_DATE::TIMESTAMP_NTZ AS UPDATED_AT,

        'RECONSTRUCTED' AS VERSION_ORIGIN

    FROM MISSING_HISTORY M

    INNER JOIN INVOICE_EVIDENCE E
        ON M.SUBSCRIPTION_ID = E.SUBSCRIPTION_ID

    WHERE E.MATCHING_START_INVOICES > 0

      AND E.CONFLICTING_INVOICES = 0
),


COMBINED_HISTORY AS
(
    -- Preserve every captured subscription version.
    --
    -- UNION ALL retains both captured and reconstructed
    -- versions without unnecessary deduplication.
    --
    -- VERSION_ORIGIN distinguishes source events from
    -- inferred initial historical states.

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

        'CAPTURED' AS VERSION_ORIGIN

    FROM CAPTURED_VERSIONS

    UNION ALL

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
        VERSION_ORIGIN

    FROM RECONSTRUCTED_VERSIONS
),


VERSION_HISTORY AS
(
    -- VALID_FROM represents the beginning of a version.
    --
    -- VALID_TO represents the beginning of the next version.
    --
    -- Validity intervals follow the half-open convention:
    --
    --   VALID_FROM <= reporting timestamp < VALID_TO
    --
    -- NULL VALID_TO identifies the current version.
    --
    -- Late-arriving captured versions may change previously
    -- calculated validity intervals.

    SELECT
        SUBSCRIPTION_ID,
        CUSTOMER_ID,
        PLAN_ID,
        START_DATE,
        CANCELLATION_DATE,
        SUBSCRIPTION_STATUS,
        MONTHLY_AMOUNT,
        CURRENCY,

        UPDATED_AT AS VALID_FROM,

        LEAD(UPDATED_AT) OVER
        (
            PARTITION BY SUBSCRIPTION_ID
            ORDER BY UPDATED_AT
        ) AS VALID_TO,

        VERSION_ORIGIN

    FROM COMBINED_HISTORY
)


SELECT

    -- Deterministic surrogate key based on subscription
    -- business key and effective version timestamp.
    --
    -- Existing captured versions retain their original keys.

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
    END AS IS_CURRENT,

    -- CAPTURED      : Genuine source subscription version.
    -- RECONSTRUCTED : Evidence-based initial active version.

    VERSION_ORIGIN

FROM VERSION_HISTORY;


-- ============================================================
-- SECTION 3: VERIFY SCD TYPE 2 RECORD COUNTS
-- ============================================================

SELECT
    COUNT(*) AS TOTAL_VERSIONS,

    COUNT(DISTINCT SUBSCRIPTION_ID)
        AS DISTINCT_SUBSCRIPTIONS,

    COUNT(DISTINCT SUBSCRIPTION_SK)
        AS DISTINCT_SURROGATE_KEYS,

    COUNT_IF(IS_CURRENT = TRUE)
        AS CURRENT_VERSIONS,

    COUNT_IF(IS_CURRENT = FALSE)
        AS HISTORICAL_VERSIONS,

    COUNT_IF(VERSION_ORIGIN = 'CAPTURED')
        AS CAPTURED_VERSIONS,

    COUNT_IF(VERSION_ORIGIN = 'RECONSTRUCTED')
        AS RECONSTRUCTED_VERSIONS

FROM GOLD.DIM_SUBSCRIPTION_HISTORY;


-- Verify historical version provenance.

SELECT
    VERSION_ORIGIN,

    COUNT(*) AS TOTAL_VERSIONS,

    COUNT(DISTINCT SUBSCRIPTION_ID)
        AS DISTINCT_SUBSCRIPTIONS

FROM GOLD.DIM_SUBSCRIPTION_HISTORY

GROUP BY VERSION_ORIGIN

ORDER BY VERSION_ORIGIN;


-- ============================================================
-- SECTION 4: INSPECT SUBSCRIPTION LIFECYCLE HISTORY
-- ============================================================

-- Examine subscriptions with multiple historical versions.

SELECT
    SUBSCRIPTION_SK,
    SUBSCRIPTION_ID,
    PLAN_ID,
    MONTHLY_AMOUNT,
    CURRENCY,
    SUBSCRIPTION_STATUS,
    VALID_FROM,
    VALID_TO,
    IS_CURRENT,
    VERSION_ORIGIN

FROM GOLD.DIM_SUBSCRIPTION_HISTORY

QUALIFY COUNT(*) OVER
(
    PARTITION BY SUBSCRIPTION_ID
) > 1

ORDER BY
    SUBSCRIPTION_ID,
    VALID_FROM

LIMIT 30;


-- Inspect reconstructed subscription lifecycles.

WITH RECONSTRUCTED_SUBSCRIPTIONS AS
(
    SELECT DISTINCT SUBSCRIPTION_ID

    FROM GOLD.DIM_SUBSCRIPTION_HISTORY

    WHERE VERSION_ORIGIN = 'RECONSTRUCTED'
)

SELECT
    H.SUBSCRIPTION_ID,
    H.PLAN_ID,
    H.MONTHLY_AMOUNT,
    H.SUBSCRIPTION_STATUS,
    H.VALID_FROM,
    H.VALID_TO,
    H.IS_CURRENT,
    H.VERSION_ORIGIN

FROM GOLD.DIM_SUBSCRIPTION_HISTORY H

INNER JOIN RECONSTRUCTED_SUBSCRIPTIONS R
    ON H.SUBSCRIPTION_ID = R.SUBSCRIPTION_ID

ORDER BY
    H.SUBSCRIPTION_ID,
    H.VALID_FROM

LIMIT 30;


-- ============================================================
-- SECTION 5: VALIDATE SCD TYPE 2 DIMENSION
-- ============================================================

-- CHECK 1: Surrogate key uniqueness.
-- Expected result: Zero rows.

SELECT
    SUBSCRIPTION_SK,
    COUNT(*) AS RECORD_COUNT

FROM GOLD.DIM_SUBSCRIPTION_HISTORY

GROUP BY SUBSCRIPTION_SK

HAVING COUNT(*) > 1
    OR SUBSCRIPTION_SK IS NULL;


-- CHECK 2: Each subscription must have exactly one
-- current version, including cancelled subscriptions.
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


-- CHECK 5: Verify subscription version uniqueness.
-- Expected result: Zero rows.

SELECT
    SUBSCRIPTION_ID,
    VALID_FROM,
    COUNT(*) AS VERSION_COUNT

FROM GOLD.DIM_SUBSCRIPTION_HISTORY

GROUP BY
    SUBSCRIPTION_ID,
    VALID_FROM

HAVING COUNT(*) > 1;


-- CHECK 6: Verify validity interval continuity.
--
-- The end of each historical version must match
-- the beginning of its next version.
--
-- Expected result: Zero rows.

WITH INTERVAL_CHECK AS
(
    SELECT
        SUBSCRIPTION_ID,
        VALID_FROM,
        VALID_TO,

        LEAD(VALID_FROM) OVER
        (
            PARTITION BY SUBSCRIPTION_ID
            ORDER BY VALID_FROM
        ) AS NEXT_VALID_FROM

    FROM GOLD.DIM_SUBSCRIPTION_HISTORY
)

SELECT *

FROM INTERVAL_CHECK

WHERE VALID_TO IS DISTINCT FROM NEXT_VALID_FROM;


-- CHECK 7: Verify version provenance.
-- Expected result: Zero rows.

SELECT *

FROM GOLD.DIM_SUBSCRIPTION_HISTORY

WHERE VERSION_ORIGIN IS NULL

   OR VERSION_ORIGIN NOT IN (
       'CAPTURED',
       'RECONSTRUCTED'
   );


-- CHECK 8: Verify reconstructed version semantics.
--
-- Reconstructed versions must represent historical active
-- states, never current subscription states.
--
-- Expected result: Zero rows.

SELECT *

FROM GOLD.DIM_SUBSCRIPTION_HISTORY

WHERE VERSION_ORIGIN = 'RECONSTRUCTED'

  AND (
       SUBSCRIPTION_STATUS IS DISTINCT FROM 'ACTIVE'

       OR IS_CURRENT IS DISTINCT FROM FALSE

       OR CANCELLATION_DATE IS NOT NULL

       OR VALID_FROM IS DISTINCT FROM
          START_DATE::TIMESTAMP_NTZ
  );


-- CHECK 9: A subscription must not have more than one
-- reconstructed initial version.
-- Expected result: Zero rows.

SELECT
    SUBSCRIPTION_ID,
    COUNT(*) AS RECONSTRUCTED_COUNT

FROM GOLD.DIM_SUBSCRIPTION_HISTORY

WHERE VERSION_ORIGIN = 'RECONSTRUCTED'

GROUP BY SUBSCRIPTION_ID

HAVING COUNT(*) > 1;


-- ============================================================
-- SECTION 6: VERIFY CAPTURED VERSION PRESERVATION
-- ============================================================

-- Confirm that reconstruction has not removed or modified
-- genuine subscription versions.
--
-- Expected result: Zero rows.

WITH CAPTURED_HISTORY AS
(
    SELECT *

    FROM GOLD.DIM_SUBSCRIPTION_HISTORY

    WHERE VERSION_ORIGIN = 'CAPTURED'
)

SELECT
    COALESCE(S.SUBSCRIPTION_ID, H.SUBSCRIPTION_ID)
        AS SUBSCRIPTION_ID,

    S.UPDATED_AT AS SOURCE_UPDATED_AT,

    H.VALID_FROM AS HISTORY_VALID_FROM

FROM SILVER.SUBSCRIPTION_VERSIONS S

FULL OUTER JOIN CAPTURED_HISTORY H

    ON S.SUBSCRIPTION_ID = H.SUBSCRIPTION_ID

   AND S.UPDATED_AT = H.VALID_FROM

WHERE S.SUBSCRIPTION_ID IS NULL

   OR H.SUBSCRIPTION_ID IS NULL

   OR S.CUSTOMER_ID IS DISTINCT FROM H.CUSTOMER_ID

   OR S.PLAN_ID IS DISTINCT FROM H.PLAN_ID

   OR S.START_DATE IS DISTINCT FROM H.START_DATE

   OR S.CANCELLATION_DATE
        IS DISTINCT FROM H.CANCELLATION_DATE

   OR S.SUBSCRIPTION_STATUS
        IS DISTINCT FROM H.SUBSCRIPTION_STATUS

   OR S.MONTHLY_AMOUNT
        IS DISTINCT FROM H.MONTHLY_AMOUNT

   OR S.CURRENCY IS DISTINCT FROM H.CURRENCY;


-- ============================================================
-- SECTION 7: VERIFY CURRENT STATE CONSISTENCY
-- ============================================================

-- The latest captured subscription version must match
-- the corresponding current Silver record.
--
-- Historical reconstruction must not modify current
-- subscription state.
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
    H.VALID_FROM AS HISTORY_VALID_FROM,

    H.VERSION_ORIGIN

FROM SILVER.SUBSCRIPTIONS S

FULL OUTER JOIN CURRENT_HISTORY H
    ON S.SUBSCRIPTION_ID = H.SUBSCRIPTION_ID

WHERE S.SUBSCRIPTION_ID IS NULL

   OR H.SUBSCRIPTION_ID IS NULL

   OR S.CUSTOMER_ID IS DISTINCT FROM H.CUSTOMER_ID

   OR S.PLAN_ID IS DISTINCT FROM H.PLAN_ID

   OR S.START_DATE IS DISTINCT FROM H.START_DATE

   OR S.CANCELLATION_DATE
        IS DISTINCT FROM H.CANCELLATION_DATE

   OR S.SUBSCRIPTION_STATUS
        IS DISTINCT FROM H.SUBSCRIPTION_STATUS

   OR S.MONTHLY_AMOUNT
        IS DISTINCT FROM H.MONTHLY_AMOUNT

   OR S.CURRENCY IS DISTINCT FROM H.CURRENCY

   OR S.UPDATED_AT IS DISTINCT FROM H.VALID_FROM

   OR H.VERSION_ORIGIN IS DISTINCT FROM 'CAPTURED';


-- ============================================================
-- SECTION 8: HISTORICAL COVERAGE ANALYSIS
-- ============================================================

-- Measure captured and reconstructed historical coverage.
--
-- Remaining cancelled subscriptions without active history
-- may include subscriptions cancelled on their start date
-- or records lacking sufficient reconstruction evidence.

WITH SUBSCRIPTION_COVERAGE AS
(
    SELECT
        SUBSCRIPTION_ID,

        COUNT(*) AS TOTAL_VERSIONS,

        SUM(
            IFF(
                SUBSCRIPTION_STATUS = 'ACTIVE'
                AND VERSION_ORIGIN = 'CAPTURED',
                1,
                0
            )
        ) AS CAPTURED_ACTIVE_VERSIONS,

        SUM(
            IFF(
                SUBSCRIPTION_STATUS = 'ACTIVE'
                AND VERSION_ORIGIN = 'RECONSTRUCTED',
                1,
                0
            )
        ) AS RECONSTRUCTED_ACTIVE_VERSIONS,

        SUM(
            IFF(
                IS_CURRENT = TRUE
                AND SUBSCRIPTION_STATUS = 'CANCELLED',
                1,
                0
            )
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

    COUNT_IF(RECONSTRUCTED_ACTIVE_VERSIONS > 0)
        AS SUBSCRIPTIONS_WITH_RECONSTRUCTED_HISTORY,

    COUNT_IF(
        CURRENT_CANCELLED_VERSION = 1
        AND CAPTURED_ACTIVE_VERSIONS = 0
    ) AS CANCELLED_WITHOUT_CAPTURED_ACTIVE_HISTORY,

    COUNT_IF(
        CURRENT_CANCELLED_VERSION = 1
        AND CAPTURED_ACTIVE_VERSIONS = 0
        AND RECONSTRUCTED_ACTIVE_VERSIONS = 0
    ) AS CANCELLED_WITHOUT_ANY_ACTIVE_HISTORY

FROM SUBSCRIPTION_COVERAGE;


-- ============================================================
-- SECTION 9: HISTORICAL MRR ANALYSIS
-- ============================================================

-- Calculate point-in-time Monthly Recurring Revenue.
--
-- Include only active subscription versions valid at
-- the selected reporting timestamp.
--
-- Historical results incorporate both captured and
-- evidence-based reconstructed subscription states.
--
-- Group by currency to avoid combining unconverted amounts.
--
-- The example reporting timestamp is interpreted as UTC.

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

    SUM(H.MONTHLY_AMOUNT) AS HISTORICAL_MRR,

    COUNT_IF(H.VERSION_ORIGIN = 'RECONSTRUCTED')
        AS RECONSTRUCTED_ACTIVE_SUBSCRIPTIONS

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
-- SECTION 10: CURRENT MRR FROM SUBSCRIPTION HISTORY
-- ============================================================

-- Current MRR includes only the latest active versions.
--
-- Cancelled subscriptions retain current versions but
-- do not contribute to active recurring revenue.

SELECT
    CURRENCY,

    COUNT(*) AS ACTIVE_SUBSCRIPTIONS,

    SUM(MONTHLY_AMOUNT) AS CURRENT_MRR

FROM GOLD.DIM_SUBSCRIPTION_HISTORY

WHERE IS_CURRENT = TRUE

  AND SUBSCRIPTION_STATUS = 'ACTIVE'

GROUP BY CURRENCY;


-- ============================================================
-- SECTION 11: CURRENT MRR RECONCILIATION
-- ============================================================

-- Verify that historical reconstruction has not changed
-- current revenue metrics.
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
-- SECTION 12: IMPLEMENTATION ASSUMPTIONS AND LIMITATIONS
-- ============================================================

-- 1. VERSION IDENTIFICATION
--
--    SUBSCRIPTION_ID + UPDATED_AT identifies a captured
--    source version.
--
--    Conflicting records with the same combination require
--    separate source correction or versioning rules.


-- 2. TIMESTAMP NORMALIZATION
--
--    UPDATED_AT represents a normalized UTC source timestamp.
--
--    Captured versions retain their original timestamps.
--
--    Reconstructed initial versions use the subscription
--    start date at midnight under the project's date-level
--    source semantics.


-- 3. ROOT CAUSE OF INCOMPLETE HISTORY
--
--    The historical data generator exports the final available
--    subscription state rather than its complete lifecycle.
--
--    For initially cancelled subscriptions, UPDATED_AT is
--    assigned the cancellation date.
--
--    Their earlier active state was therefore absent from
--    the initial Silver subscription version history.
--
--    This caused historical revenue and retention metrics
--    to underrepresent cancellations and lost revenue.


-- 4. RECONSTRUCTION ASSUMPTIONS
--
--    The historical generator assigns a fixed plan, monthly
--    amount and currency during the initial subscription
--    lifecycle.
--
--    Matching invoices support reconstruction under these
--    known synthetic source generation rules.
--
--    Invoice evidence alone would not establish a complete
--    subscription lifecycle in an arbitrary production system.


-- 5. INVOICE COVERAGE LIMITATION
--
--    Historical invoice generation is capped at eight invoices
--    per subscription.
--
--    Consequently, the absence of a later invoice does not
--    establish a cancellation date or an inactive state.
--
--    Subscription cancellation information is obtained
--    from captured subscription records, not inferred from
--    the last available invoice.


-- 6. HISTORICAL DATA PROVENANCE
--
--    CAPTURED versions represent original source states.
--
--    RECONSTRUCTED versions represent evidence-based inferred
--    initial active states.
--
--    Bronze and Silver source history remain unchanged.
--
--    Downstream reporting must preserve the distinction
--    between observed and reconstructed history where relevant.


-- 7. VIEW-BASED SCD TYPE 2
--
--    Physical captured subscription versions are maintained
--    in Silver.
--
--    Gold derives surrogate keys, validity intervals,
--    reconstructed states and current flags through a view.
--
--    Late-arriving captured versions or corrected invoice
--    evidence can affect calculated historical intervals
--    and reconstruction eligibility.


-- 8. CURRENT VERSION VS ACTIVE SUBSCRIPTION
--
--    IS_CURRENT identifies the latest subscription version.
--
--    SUBSCRIPTION_STATUS identifies the business state.
--
--    A cancelled subscription can have IS_CURRENT = TRUE
--    without contributing to current MRR.


-- 9. LONG-TERM SOURCE IMPROVEMENT
--
--    Future historical data generation should export complete
--    subscription lifecycle events.
--
--    Initial Silver history loading should preserve every
--    valid source version rather than only the latest state.
--
--    This would reduce the need for downstream reconstruction.


-- ============================================================
-- END OF SUBSCRIPTION HISTORY SCD TYPE 2
-- ============================================================