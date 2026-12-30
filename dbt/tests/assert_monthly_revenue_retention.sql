-- =====================================================
-- Purpose: Validate monthly SaaS revenue calculations
-- Test passes when zero invalid records are returned
-- =====================================================

SELECT *

FROM {{ ref('fct_monthly_revenue_retention') }}

WHERE

    -- Revenue cannot be negative
    OPENING_MRR < 0
    OR CLOSING_MRR < 0

    -- Revenue movement reconciliation
    OR (
        OPENING_MRR > 0
        AND UNKNOWN_GAP_RECORDS = 0
        AND ABS(
            CLOSING_MRR - (
                OPENING_MRR
                + NEW_MRR
                + EXPANSION_MRR
                - CONTRACTION_MRR
                - CHURNED_MRR
                + REACTIVATION_MRR
            )
        ) > 0.01
    )

    -- GRR must remain between 0% and 100%
    OR GRR_PCT < 0
    OR GRR_PCT > 100

    -- NRR cannot be negative
    OR NRR_PCT < 0

    -- NRR cannot be lower than GRR
    OR NRR_PCT < GRR_PCT

    -- Customer churn must remain between 0% and 100%
    OR CUSTOMER_CHURN_PCT < 0
    OR CUSTOMER_CHURN_PCT > 100
