-- Purpose: Expose cleaned customer data for downstream analytics.

SELECT
    CUSTOMER_ID,
    CUSTOMER_NAME,
    COUNTRY,
    SIGNUP_DATE
FROM {{ source('silver', 'customers') }}
