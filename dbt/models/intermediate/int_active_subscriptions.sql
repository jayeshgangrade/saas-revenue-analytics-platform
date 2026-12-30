-- Purpose: Provide reusable logic for active subscriptions.
-- Materialization: Ephemeral (no physical Snowflake object).
-- Grain: One row per active subscription.

{{ config(materialized='ephemeral') }}

SELECT
    SUBSCRIPTION_ID,
    CUSTOMER_ID,
    PLAN_ID,
    MONTHLY_AMOUNT,
    CURRENCY
FROM {{ ref('int_customer_subscriptions') }}
WHERE SUBSCRIPTION_STATUS = 'ACTIVE'
