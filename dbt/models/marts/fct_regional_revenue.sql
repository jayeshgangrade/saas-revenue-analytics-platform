-- Purpose: Calculate recurring revenue by geographical region.
-- Grain: One row per region and currency.

SELECT
    COALESCE(R.REGION, 'Unknown') AS REGION,
    S.CURRENCY,
    COUNT(DISTINCT S.CUSTOMER_ID) AS ACTIVE_CUSTOMERS,
    COUNT(*) AS ACTIVE_SUBSCRIPTIONS,
    SUM(S.MONTHLY_AMOUNT) AS MRR,
    SUM(S.MONTHLY_AMOUNT) * 12 AS ARR

FROM {{ ref('int_customer_subscriptions') }} S

LEFT JOIN {{ ref('country_region') }} R
    ON S.COUNTRY = R.COUNTRY

WHERE S.SUBSCRIPTION_STATUS = 'ACTIVE'

GROUP BY 1, 2
