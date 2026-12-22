-- =====================================================
-- Purpose: Create a reusable subscription plan dimension
-- Grain: One row per subscription plan
-- History: Latest plan attributes
-- =====================================================

SELECT
    PLAN_ID,
    PLAN_NAME,
    MONTHLY_PRICE,
    CURRENCY,
    MAX_USERS

FROM {{ source('silver', 'plans') }}
