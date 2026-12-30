-- =====================================================
-- Purpose: Classify monthly customer revenue movements
-- Grain: One row per customer per month per currency
--
-- Limitation: Based on captured subscription history.
-- New and reactivated customers are identified using
-- observed historical MRR, not complete lifetime history.
-- =====================================================

WITH customer_revenue AS (

    SELECT *
    FROM {{ ref('int_customer_monthly_revenue') }}

),

revenue_history AS (

    SELECT
        *,

        -- Previous observed month
        LAG(MONTH_END_DATE) OVER (
            PARTITION BY CUSTOMER_ID, CURRENCY
            ORDER BY MONTH_END_DATE
        ) AS PREVIOUS_MONTH,

        -- Previous observed MRR
        LAG(MRR, 1, 0) OVER (
            PARTITION BY CUSTOMER_ID, CURRENCY
            ORDER BY MONTH_END_DATE
        ) AS PREVIOUS_MRR,

        -- Check whether customer had revenue before
        MAX(MRR) OVER (
            PARTITION BY CUSTOMER_ID, CURRENCY
            ORDER BY MONTH_END_DATE
            ROWS BETWEEN UNBOUNDED PRECEDING
                     AND 1 PRECEDING
        ) AS HISTORICAL_MAX_MRR

    FROM customer_revenue

)

SELECT
    MONTH_END_DATE,
    CUSTOMER_ID,
    CURRENCY,
    ACTIVE_SUBSCRIPTIONS,
    PREVIOUS_MRR,
    MRR AS CURRENT_MRR,

    MRR - PREVIOUS_MRR AS MRR_CHANGE,

    CASE

        -- Do not classify the first reporting month
        WHEN MONTH_END_DATE = '2024-01-31'::DATE
            THEN 'BASELINE'

        -- Avoid comparing non-consecutive months
        WHEN PREVIOUS_MONTH IS NOT NULL
             AND DATEDIFF(
                 MONTH, PREVIOUS_MONTH, MONTH_END_DATE
             ) <> 1
            THEN 'UNKNOWN_GAP'

        WHEN PREVIOUS_MRR = 0 AND MRR > 0
             AND COALESCE(HISTORICAL_MAX_MRR, 0) = 0
            THEN 'NEW'

        WHEN PREVIOUS_MRR = 0 AND MRR > 0
             AND HISTORICAL_MAX_MRR > 0
            THEN 'REACTIVATION'

        WHEN PREVIOUS_MRR > 0 AND MRR = 0
            THEN 'CHURN'

        WHEN MRR > PREVIOUS_MRR
            THEN 'EXPANSION'

        WHEN MRR < PREVIOUS_MRR
            THEN 'CONTRACTION'

        ELSE 'NO_CHANGE'

    END AS MOVEMENT_TYPE

FROM revenue_history
