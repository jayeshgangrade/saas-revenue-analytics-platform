-- Purpose: Expose payment data for financial analytics.
-- Retain PROCESSED_AT for incremental processing.
-- Grain: One row per payment.

SELECT
    PAYMENT_ID,
    INVOICE_ID,
    CUSTOMER_ID,
    PAYMENT_DATE,
    PAYMENT_AMOUNT,
    PAYMENT_STATUS,
    PAYMENT_METHOD,
    FAILURE_REASON,
    CURRENCY,
    PROCESSED_AT
FROM {{ source('silver', 'payments') }}
