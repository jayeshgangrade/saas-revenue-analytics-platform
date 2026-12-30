-- =====================================================
-- Purpose: Calculate monthly revenue movements
--          and revenue retention metrics
--
-- Grain: One row per month per currency
--
-- Limitation: Metrics reflect observed history only.
-- Incomplete initial history may affect accuracy.
-- =====================================================

{{ config(materialized='table') }}

WITH monthly_movements AS (

    SELECT
        MONTH_END_DATE,
        CURRENCY,

        -- Opening and closing recurring revenue
        SUM(PREVIOUS_MRR) AS OPENING_MRR,
        SUM(CURRENT_MRR) AS CLOSING_MRR,

        -- Revenue movement categories
        SUM(CASE
            WHEN MOVEMENT_TYPE = 'NEW'
            THEN MRR_CHANGE ELSE 0
        END) AS NEW_MRR,

        SUM(CASE
            WHEN MOVEMENT_TYPE = 'EXPANSION'
            THEN MRR_CHANGE ELSE 0
        END) AS EXPANSION_MRR,

        SUM(CASE
            WHEN MOVEMENT_TYPE = 'CONTRACTION'
            THEN ABS(MRR_CHANGE) ELSE 0
        END) AS CONTRACTION_MRR,

        SUM(CASE
            WHEN MOVEMENT_TYPE = 'CHURN'
            THEN ABS(MRR_CHANGE) ELSE 0
        END) AS CHURNED_MRR,

        SUM(CASE
            WHEN MOVEMENT_TYPE = 'REACTIVATION'
            THEN MRR_CHANGE ELSE 0
        END) AS REACTIVATION_MRR,

        -- Customers paying in the previous month
        SUM(CASE
            WHEN PREVIOUS_MRR > 0
            THEN 1 ELSE 0
        END) AS OPENING_PAYING_CUSTOMERS,

        -- Customers who stopped paying
        SUM(CASE
            WHEN MOVEMENT_TYPE = 'CHURN'
            THEN 1 ELSE 0
        END) AS CHURNED_CUSTOMERS,

        -- Track uncertain historical movements
        SUM(CASE
            WHEN MOVEMENT_TYPE = 'UNKNOWN_GAP'
            THEN 1 ELSE 0
        END) AS UNKNOWN_GAP_RECORDS

    FROM {{ ref('int_customer_revenue_movement') }}

    GROUP BY MONTH_END_DATE, CURRENCY

)

SELECT
    *,

    -- Net recurring revenue movement
    CLOSING_MRR - OPENING_MRR AS NET_MRR_CHANGE,

    -- Monthly MRR growth percentage
    CASE WHEN UNKNOWN_GAP_RECORDS = 0 THEN
        {{ calculate_percentage(
            'CLOSING_MRR - OPENING_MRR',
            'OPENING_MRR'
        ) }}
    END AS MRR_GROWTH_PCT,

    -- Net Revenue Retention
    CASE WHEN UNKNOWN_GAP_RECORDS = 0 THEN
        {{ calculate_percentage(
            'OPENING_MRR + EXPANSION_MRR
             - CONTRACTION_MRR - CHURNED_MRR',
            'OPENING_MRR'
        ) }}
    END AS NRR_PCT,

    -- Gross Revenue Retention
    CASE WHEN UNKNOWN_GAP_RECORDS = 0 THEN
        {{ calculate_percentage(
            'OPENING_MRR - CONTRACTION_MRR
             - CHURNED_MRR',
            'OPENING_MRR'
        ) }}
    END AS GRR_PCT,

    -- Paying customer churn rate
    CASE WHEN UNKNOWN_GAP_RECORDS = 0 THEN
        {{ calculate_percentage(
            'CHURNED_CUSTOMERS',
            'OPENING_PAYING_CUSTOMERS'
        ) }}
    END AS CUSTOMER_CHURN_PCT

FROM monthly_movements
