-- Purpose: Calculate current MRR dynamically by subscription plan.
-- Grain: One row per currency.

-- Step 1: Prepare a query to retrieve available plans.

{% set query %}

    SELECT PLAN_ID, PLAN_NAME
    FROM {{ source('silver', 'plans') }}
    ORDER BY PLAN_ID

{% endset %}


-- Step 2: Execute the query and store the results.

{% if execute %}

    {% set results = run_query(query) %}
    {% set plans = results.rows %}

{% else %}

    {% set plans = [] %}

{% endif %}


-- Step 3: Dynamically generate revenue columns.

SELECT
    CURRENCY,
    SUM(MONTHLY_AMOUNT) AS TOTAL_MRR

    {% for plan in plans %}

        , SUM(
            CASE
                WHEN PLAN_ID = {{ plan[0] }}
                THEN MONTHLY_AMOUNT
                ELSE 0
            END
        ) AS {{ plan[1] | upper | replace(' ', '_') }}_MRR

    {% endfor %}

FROM {{ ref('stg_subscriptions') }}

WHERE SUBSCRIPTION_STATUS = 'ACTIVE'

GROUP BY CURRENCY
