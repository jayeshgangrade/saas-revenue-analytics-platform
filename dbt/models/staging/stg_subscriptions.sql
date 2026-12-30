-- Purpose: Expose subscription data for revenue,
-- churn and customer analytics.

SELECT
    SUBSCRIPTION_ID,
    CUSTOMER_ID,
    PLAN_ID,
    START_DATE,
    CANCELLATION_DATE,
    SUBSCRIPTION_STATUS,
    MONTHLY_AMOUNT,
    CURRENCY,
    UPDATED_AT
FROM {{ source('silver', 'subscriptions') }}
