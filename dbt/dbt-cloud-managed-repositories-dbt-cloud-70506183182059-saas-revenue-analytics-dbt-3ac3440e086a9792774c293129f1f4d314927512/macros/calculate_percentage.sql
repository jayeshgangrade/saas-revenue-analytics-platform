
-- =====================================================
-- Purpose: Calculate reusable percentage metrics
-- Supports both individual columns and SQL expressions
-- =====================================================

{% macro calculate_percentage(numerator, denominator, precision=2) %}

    ROUND(
        (
            ({{ numerator }})
            / NULLIF(({{ denominator }}), 0)
        ) * 100,
        {{ precision }}
    )

{% endmacro %}
