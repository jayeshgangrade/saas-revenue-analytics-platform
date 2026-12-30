-- =====================================================
-- Purpose: Create a reusable calendar dimension
-- Grain: One row per calendar date
-- =====================================================

WITH date_spine AS (

    -- Generate consecutive dates starting from 2024
    SELECT
        DATEADD(
            DAY,
            ROW_NUMBER() OVER (ORDER BY SEQ4()) - 1,
            '2024-01-01'::DATE
        ) AS CALENDAR_DATE

    FROM TABLE(GENERATOR(ROWCOUNT => 3653))

)

SELECT
    TO_NUMBER(TO_CHAR(CALENDAR_DATE, 'YYYYMMDD')) AS DATE_KEY,
    CALENDAR_DATE,
    YEAR(CALENDAR_DATE) AS YEAR,
    QUARTER(CALENDAR_DATE) AS QUARTER,
    MONTH(CALENDAR_DATE) AS MONTH_NUMBER,
    MONTHNAME(CALENDAR_DATE) AS MONTH_NAME,
    DAY(CALENDAR_DATE) AS DAY_OF_MONTH,
    DAYNAME(CALENDAR_DATE) AS DAY_NAME,
    DATE_TRUNC('MONTH', CALENDAR_DATE) AS MONTH_START_DATE,
    LAST_DAY(CALENDAR_DATE) AS MONTH_END_DATE,
    DAYOFWEEKISO(CALENDAR_DATE) IN (6, 7) AS IS_WEEKEND,
    CALENDAR_DATE = LAST_DAY(CALENDAR_DATE) AS IS_MONTH_END

FROM date_spine
