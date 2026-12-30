-- =====================================================
-- Purpose: Calculate reusable percentage metrics
--
-- Multiply the numerator by 100 before division to
-- reduce premature rounding during intermediate
-- percentage calculations.
--
-- NULLIF prevents division by zero.
--
-- Supports individual columns and SQL expressions.
-- =====================================================

{% macro calculate_percentage(numerator, denominator, precision=2) %}

    ROUND(
        (
            100.0 * ({{ numerator }})
        ) / NULLIF(
            ({{ denominator }}), 0
        ),
        {{ precision }}
    )

{% endmacro %}
