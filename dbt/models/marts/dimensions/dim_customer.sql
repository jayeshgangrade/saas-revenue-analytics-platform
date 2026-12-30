-- =====================================================
-- Purpose: Create a reusable customer dimension
-- Grain: One row per customer
-- History: SCD Type 1 (latest customer attributes)
-- =====================================================

SELECT
    C.CUSTOMER_ID,
    C.CUSTOMER_NAME,
    C.COUNTRY,
    COALESCE(R.REGION, 'Unknown') AS REGION,
    C.SIGNUP_DATE

FROM {{ ref('stg_customers') }} C

LEFT JOIN {{ ref('country_region') }} R
    ON C.COUNTRY = R.COUNTRY
