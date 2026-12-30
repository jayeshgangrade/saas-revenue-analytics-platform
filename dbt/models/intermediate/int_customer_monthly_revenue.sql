-- =====================================================
-- Purpose: Aggregate monthly subscription revenue
--          at the customer level
--
-- Grain: One row per customer per month per currency
-- =====================================================

SELECT
    MONTH_END_DATE,
    CUSTOMER_ID,
    CURRENCY,

    -- Number of active subscriptions per customer
    SUM(IS_ACTIVE) AS ACTIVE_SUBSCRIPTIONS,

    -- Total monthly recurring revenue per customer
    SUM(MRR) AS MRR

FROM {{ ref('fct_monthly_subscription') }}

GROUP BY
    MONTH_END_DATE,
    CUSTOMER_ID,
    CURRENCY
