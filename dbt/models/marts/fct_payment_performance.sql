-- Purpose: Calculate monthly payment performance by currency.
-- Grain: One record per month per currency.

WITH monthly_payments AS (

    SELECT
        DATE_TRUNC('MONTH', PAYMENT_DATE) AS PAYMENT_MONTH,
        CURRENCY,
        COUNT(*) AS TOTAL_PAYMENTS,
        COUNT_IF(PAYMENT_STATUS = 'SUCCESS') AS SUCCESSFUL_PAYMENTS,
        COUNT_IF(PAYMENT_STATUS = 'FAILED') AS FAILED_PAYMENTS

    FROM {{ ref('fct_payments') }}

    GROUP BY 1, 2

)

SELECT
    PAYMENT_MONTH,
    CURRENCY,
    TOTAL_PAYMENTS,
    SUCCESSFUL_PAYMENTS,
    FAILED_PAYMENTS,

    -- Calculate rates using our reusable macro.
    {{ calculate_percentage('SUCCESSFUL_PAYMENTS', 'TOTAL_PAYMENTS') }}
        AS SUCCESS_RATE,

    {{ calculate_percentage('FAILED_PAYMENTS', 'TOTAL_PAYMENTS') }}
        AS FAILURE_RATE

FROM monthly_payments
