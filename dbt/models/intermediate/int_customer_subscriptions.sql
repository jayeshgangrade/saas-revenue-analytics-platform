-- Purpose: Combine customer and subscription information.
-- Grain: One row per subscription.

WITH customers AS (

    SELECT *
    FROM {{ ref('stg_customers') }}

),

subscriptions AS (

    SELECT *
    FROM {{ ref('stg_subscriptions') }}

)

SELECT
    s.SUBSCRIPTION_ID,
    c.CUSTOMER_ID,
    c.CUSTOMER_NAME,
    c.COUNTRY,
    c.SIGNUP_DATE,
    s.PLAN_ID,
    s.START_DATE,
    s.CANCELLATION_DATE,
    s.SUBSCRIPTION_STATUS,
    s.MONTHLY_AMOUNT,
    s.CURRENCY,
    s.UPDATED_AT

FROM subscriptions s
INNER JOIN customers c
    ON s.CUSTOMER_ID = c.CUSTOMER_ID
