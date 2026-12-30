-- =====================================================
-- Purpose: Capture subscription state at each month end
-- Grain: One row per subscription per completed month
-- Timezone: UTC
-- =====================================================

WITH month_ends AS (

    -- Select completed calendar months only
    SELECT
        DATE_KEY,
        CALENDAR_DATE AS MONTH_END_DATE,
        DATEADD(
            DAY, 1, CALENDAR_DATE
        )::TIMESTAMP_NTZ AS NEXT_MONTH_START

    FROM {{ ref('dim_date') }}

    WHERE IS_MONTH_END = TRUE
      AND CALENDAR_DATE <
          TO_DATE(CONVERT_TIMEZONE('UTC', CURRENT_TIMESTAMP()))

),

subscription_history AS (

    SELECT *
    FROM {{ ref('stg_subscription_history') }}

)

SELECT
    M.DATE_KEY,
    M.MONTH_END_DATE,
    S.SUBSCRIPTION_SK,
    S.SUBSCRIPTION_ID,
    S.CUSTOMER_ID,
    S.PLAN_ID,
    S.CURRENCY,
    S.SUBSCRIPTION_STATUS,

    -- Recurring revenue from active subscriptions only
    CASE
        WHEN S.SUBSCRIPTION_STATUS = 'ACTIVE'
        THEN S.MONTHLY_AMOUNT
        ELSE 0
    END AS MRR,

    -- Indicator for active subscriptions
    CASE
        WHEN S.SUBSCRIPTION_STATUS = 'ACTIVE'
        THEN 1
        ELSE 0
    END AS IS_ACTIVE

FROM month_ends M

INNER JOIN subscription_history S

    -- Find the version effective immediately before
    -- the beginning of the following month
    ON S.VALID_FROM < M.NEXT_MONTH_START

    AND (
        S.VALID_TO >= M.NEXT_MONTH_START
        OR S.VALID_TO IS NULL
    )

    AND S.START_DATE <= M.MONTH_END_DATE
