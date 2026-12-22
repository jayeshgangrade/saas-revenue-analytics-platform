-- =====================================================
-- Purpose: Calculate company-level monthly SaaS metrics
-- Grain: One row per month per currency
-- =====================================================

SELECT
    MONTH_END_DATE,
    CURRENCY,

    -- Number of active subscriptions
    SUM(IS_ACTIVE) AS ACTIVE_SUBSCRIPTIONS,

    -- Number of customers with active subscriptions
    COUNT(DISTINCT CASE
        WHEN IS_ACTIVE = 1 THEN CUSTOMER_ID
    END) AS ACTIVE_CUSTOMERS,

    -- Monthly recurring revenue
    SUM(MRR) AS MRR,

    -- Annualized recurring revenue
    SUM(MRR) * 12 AS ARR,

    -- Average recurring revenue per active customer
    ROUND(
        SUM(MRR) / NULLIF(
            COUNT(DISTINCT CASE
                WHEN IS_ACTIVE = 1 THEN CUSTOMER_ID
            END), 0
        ), 2
    ) AS ARPA

FROM {{ ref('fct_monthly_subscription') }}

GROUP BY
    MONTH_END_DATE,
    CURRENCY
