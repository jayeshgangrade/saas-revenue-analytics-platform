-- Purpose: Detect negative numeric values
-- and store failing records for investigation.

{% test non_negative(model, column_name) %}

    {{ config(store_failures=true) }}

    SELECT *
    FROM {{ model }}
    WHERE {{ column_name }} < 0

{% endtest %}
