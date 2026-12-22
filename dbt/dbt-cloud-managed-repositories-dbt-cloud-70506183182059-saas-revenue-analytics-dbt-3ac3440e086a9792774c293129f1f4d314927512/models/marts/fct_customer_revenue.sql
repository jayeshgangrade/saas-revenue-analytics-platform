-- Purpose: Calculate monthly recurring revenue per customer.
-- Grain: One row per customer per currency with active subscriptions.
-- Materialization: Table (inherited from dbt_project.yml).

SELECT
    CUSTOMER_ID,
    CURRENCY,
    COUNT(*) AS ACTIVE_SUBSCRIPTIONS,
    SUM(MONTHLY_AMOUNT) AS MRR,
    SUM(MONTHLY_AMOUNT) * 12 AS ARR
FROM {{ ref('int_active_subscriptions') }}
GROUP BY
    CUSTOMER_ID,
    CURRENCY
