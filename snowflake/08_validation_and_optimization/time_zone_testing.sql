-- ============================================================
-- PROJECT: SaaS Revenue & Customer Intelligence Platform
-- MODULE: Timezone Testing and Diagnostics
--
-- PURPOSE:
--   1. Inspect Snowflake session timezone configuration.
--   2. Compare session and UTC dates.
--   3. Investigate timestamp-related rejection patterns.
--   4. Inspect existing validation view definitions.
--
-- IMPORTANT:
--   This script performs read-only diagnostics.
--   Timestamp corrections and rejected-record recovery
--   are handled separately.
-- ============================================================


USE ROLE ACCOUNTADMIN;
USE WAREHOUSE TRANSFORM_WH;
USE DATABASE SAAS_ANALYTICS_DB;
USE SCHEMA UTILS;


-- ============================================================
-- SECTION 1: INSPECT SESSION TIMEZONE
-- ============================================================

SHOW PARAMETERS LIKE 'TIMEZONE' IN SESSION;


-- ============================================================
-- SECTION 2: COMPARE SESSION AND UTC TIMESTAMPS
-- ============================================================

SELECT
    CURRENT_TIMESTAMP() AS SESSION_TIMESTAMP,

    CURRENT_DATE() AS SESSION_DATE,

    CONVERT_TIMEZONE(
        'UTC', CURRENT_TIMESTAMP()
    ) AS UTC_TIMESTAMP,

    TO_DATE(
        CONVERT_TIMEZONE('UTC', CURRENT_TIMESTAMP())
    ) AS UTC_DATE,

    CASE
        WHEN CURRENT_DATE() =
            TO_DATE(
                CONVERT_TIMEZONE('UTC', CURRENT_TIMESTAMP())
            )

        THEN 'SAME DATE'

        ELSE 'DATE DIFFERENCE DETECTED'

    END AS DATE_COMPARISON;


-- ============================================================
-- SECTION 3: DEMONSTRATE UTC DATE BOUNDARY
-- ============================================================

-- A timestamp shortly after midnight UTC can correspond
-- to the previous calendar date in another timezone.
--
-- This fixed example provides reproducible diagnostic
-- results regardless of the current execution time.

WITH SAMPLE_TIMESTAMP AS
(
    SELECT
        '2026-12-08 00:30:00'::TIMESTAMP_NTZ
            AS SOURCE_UTC_TIMESTAMP
)

SELECT
    SOURCE_UTC_TIMESTAMP,

    SOURCE_UTC_TIMESTAMP::DATE AS UTC_DATE,

    CONVERT_TIMEZONE(
        'UTC',
        'America/Los_Angeles',
        SOURCE_UTC_TIMESTAMP
    ) AS PACIFIC_TIMESTAMP,

    TO_DATE(
        CONVERT_TIMEZONE(
            'UTC',
            'America/Los_Angeles',
            SOURCE_UTC_TIMESTAMP
        )
    ) AS PACIFIC_DATE

FROM SAMPLE_TIMESTAMP;


-- ============================================================
-- SECTION 4: IDENTIFY REJECTED RECORDS BY DATASET
-- ============================================================

-- Audit counts represent cumulative rejection history.
-- Previously rejected records may subsequently have
-- been corrected and recovered.

SELECT
    'CUSTOMERS' AS DATASET,
    COUNT(*) AS REJECTED_RECORDS
FROM AUDIT.REJECTED_CUSTOMERS

UNION ALL

SELECT
    'PLANS',
    COUNT(*)
FROM AUDIT.REJECTED_PLANS

UNION ALL

SELECT
    'SUBSCRIPTIONS',
    COUNT(*)
FROM AUDIT.REJECTED_SUBSCRIPTIONS

UNION ALL

SELECT
    'INVOICES',
    COUNT(*)
FROM AUDIT.REJECTED_INVOICES

UNION ALL

SELECT
    'PAYMENTS',
    COUNT(*)
FROM AUDIT.REJECTED_PAYMENTS

UNION ALL

SELECT
    'PRODUCT_USAGE',
    COUNT(*)
FROM AUDIT.REJECTED_PRODUCT_USAGE

UNION ALL

SELECT
    'SUPPORT_TICKETS',
    COUNT(*)
FROM AUDIT.REJECTED_SUPPORT_TICKETS

ORDER BY REJECTED_RECORDS DESC;


-- ============================================================
-- SECTION 5: INVESTIGATE FUTURE DATE AND TIMESTAMP REJECTIONS
-- ============================================================

-- Identify rejection reasons that require investigation
-- for possible timezone or source timestamp inconsistencies.
--
-- Not every future-dated rejection is necessarily caused
-- by a timezone mismatch.

WITH REJECTION_HISTORY AS
(
    SELECT
        'CUSTOMERS' AS DATASET,
        REJECTION_REASON
    FROM AUDIT.REJECTED_CUSTOMERS

    UNION ALL

    SELECT
        'SUBSCRIPTIONS',
        REJECTION_REASON
    FROM AUDIT.REJECTED_SUBSCRIPTIONS

    UNION ALL

    SELECT
        'INVOICES',
        REJECTION_REASON
    FROM AUDIT.REJECTED_INVOICES

    UNION ALL

    SELECT
        'PAYMENTS',
        REJECTION_REASON
    FROM AUDIT.REJECTED_PAYMENTS

    UNION ALL

    SELECT
        'PRODUCT_USAGE',
        REJECTION_REASON
    FROM AUDIT.REJECTED_PRODUCT_USAGE

    UNION ALL

    SELECT
        'SUPPORT_TICKETS',
        REJECTION_REASON
    FROM AUDIT.REJECTED_SUPPORT_TICKETS
)

SELECT
    DATASET,
    REJECTION_REASON,

    COUNT(*) AS REJECTED_RECORDS

FROM REJECTION_HISTORY

WHERE REJECTION_REASON ILIKE '%future%'

GROUP BY
    DATASET,
    REJECTION_REASON

ORDER BY REJECTED_RECORDS DESC;


-- ============================================================
-- SECTION 6: INSPECT VALIDATION VIEW DEFINITIONS
-- ============================================================

-- Review existing validation logic to identify
-- inconsistent timestamp conversions or date comparisons.

SELECT
    'CUSTOMERS' AS DATASET,

    GET_DDL(
        'VIEW',
        'SAAS_ANALYTICS_DB.UTILS.VW_CUSTOMERS_VALIDATED'
    ) AS VIEW_DEFINITION

UNION ALL

SELECT
    'SUBSCRIPTIONS',

    GET_DDL(
        'VIEW',
        'SAAS_ANALYTICS_DB.UTILS.VW_SUBSCRIPTIONS_VALIDATED'
    )

UNION ALL

SELECT
    'INVOICES',

    GET_DDL(
        'VIEW',
        'SAAS_ANALYTICS_DB.UTILS.VW_INVOICES_VALIDATED'
    )

UNION ALL

SELECT
    'PAYMENTS',

    GET_DDL(
        'VIEW',
        'SAAS_ANALYTICS_DB.UTILS.VW_PAYMENTS_VALIDATED'
    )

UNION ALL

SELECT
    'PRODUCT_USAGE',

    GET_DDL(
        'VIEW',
        'SAAS_ANALYTICS_DB.UTILS.VW_PRODUCT_USAGE_VALIDATED'
    )

UNION ALL

SELECT
    'SUPPORT_TICKETS',

    GET_DDL(
        'VIEW',
        'SAAS_ANALYTICS_DB.UTILS.VW_SUPPORT_TICKETS_VALIDATED'
    );


-- ============================================================
-- SECTION 7: DIAGNOSTIC NOTES
-- ============================================================

-- 1. SESSION TIMEZONE
--
--    CURRENT_DATE() reflects the Snowflake session timezone.
--
--    The session date may differ from the UTC calendar date
--    around midnight boundaries.


-- 2. SOURCE TIMESTAMP STANDARDIZATION
--
--    Source timestamps are normalized using the project's
--    UTC timestamp conversion approach.
--
--    Timestamps without timezone information are assumed
--    to represent UTC under the source-data contract.


-- 3. DATA QUALITY INVESTIGATION
--
--    Comparing UTC-based source dates against a different
--    session date can incorrectly classify valid records
--    as future-dated.


-- 4. CONTROLLED RECOVERY
--
--    Validation corrections and rejected-record recovery
--    are documented and implemented separately in:
--
--    timezone_fix_and_data_recovery.sql


-- ============================================================
-- END OF TIMEZONE TESTING AND DIAGNOSTICS
-- ============================================================