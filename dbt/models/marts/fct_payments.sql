-- Purpose: Maintain an incrementally updated payment fact table.
-- Grain: One row per payment ID.
-- Strategy: MERGE for inserts and updates.
-- Watermark: Silver processing timestamp.

{{ config(
    materialized='incremental',
    incremental_strategy='merge',
    unique_key='PAYMENT_ID'
) }}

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

FROM {{ ref('stg_payments') }}

-- Apply the filter only during incremental runs.
{% if is_incremental() %}

-- Reprocess recent records to capture late-arriving updates.

WHERE PROCESSED_AT >= (

    SELECT DATEADD(
        'day',
        -{{ var('incremental_lookback_days') }},
        COALESCE(MAX(PROCESSED_AT), '1900-01-01')
    )

    FROM {{ this }}

)

{% endif %}
