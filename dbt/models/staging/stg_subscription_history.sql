-- =====================================================
-- Purpose: Prepare historical subscription versions
-- Grain: One row per subscription version
-- =====================================================

SELECT
    SUBSCRIPTION_SK,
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
    IS_CURRENT

FROM {{ source('gold', 'dim_subscription_history') }}
