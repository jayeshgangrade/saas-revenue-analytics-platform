-- ============================================================
-- PROJECT: SaaS Revenue & Customer Intelligence Platform
-- MODULE: Timezone Correction and Rejected Record Recovery
--
-- PURPOSE:
--   1. Standardize the business date to UTC.
--   2. Correct session-dependent validation rules.
--   3. Identify previously rejected source records.
--   4. Replay eligible records from Bronze through staging.
--   5. Preserve original ingestion metadata.
--   6. Verify post-recovery data integrity.
--
-- RECOVERY ARCHITECTURE:
--
--   Bronze
--      -> Transient Staging
--      -> Validation Views
--      -> Transactional Processing Procedures
--      -> Silver
--
-- IMPORTANT:
--   This script contains controlled maintenance operations.
--   It is not intended for unattended or full-file execution.
--
--   All view replacement, recovery INSERT and procedure CALL
--   statements are intentionally commented out.
--
--   Execute individual maintenance sections only after
--   reviewing their prerequisites and diagnostic results.
-- ============================================================


USE ROLE ACCOUNTADMIN;
USE WAREHOUSE TRANSFORM_WH;
USE DATABASE SAAS_ANALYTICS_DB;
USE SCHEMA UTILS;


-- ============================================================
-- SECTION 1: VERIFY PIPELINE READINESS
-- ============================================================

-- Before performing maintenance:
--
--   1. Suspend automatic or conflicting task execution.
--   2. Ensure no Task Graph execution is active.
--   3. Prevent additional Bronze ingestion during recovery.
--   4. Ensure staging tables are empty.
--   5. Ensure Streams have no pending normal-processing records.
--
-- These diagnostics do not automatically enforce the
-- prerequisites. Review the results before proceeding.

SHOW TASKS IN SCHEMA UTILS;


-- Inspect active task executions.

SELECT
    NAME,
    STATE,
    QUERY_START_TIME,
    COMPLETED_TIME,
    QUERY_ID

FROM TABLE(
    INFORMATION_SCHEMA.TASK_HISTORY(
        RESULT_LIMIT => 1000
    )
)

WHERE STATE = 'EXECUTING'

AND (
    NAME LIKE 'TASK_SAAS_%'
    OR NAME = 'TASK_PROCESS_CUSTOMERS'
)

ORDER BY QUERY_START_TIME DESC;


-- Verify Stream and staging readiness for all datasets.

SELECT
    'CUSTOMERS' AS DATASET,

    (SELECT COUNT(*) FROM BRONZE.STREAM_CUSTOMERS)
        AS STREAM_COUNT,

    (SELECT COUNT(*) FROM UTILS.STG_CUSTOMERS)
        AS STAGING_COUNT

UNION ALL

SELECT
    'PLANS',
    (SELECT COUNT(*) FROM BRONZE.STREAM_PLANS),
    (SELECT COUNT(*) FROM UTILS.STG_PLANS)

UNION ALL

SELECT
    'SUBSCRIPTIONS',
    (SELECT COUNT(*) FROM BRONZE.STREAM_SUBSCRIPTIONS),
    (SELECT COUNT(*) FROM UTILS.STG_SUBSCRIPTIONS)

UNION ALL

SELECT
    'INVOICES',
    (SELECT COUNT(*) FROM BRONZE.STREAM_INVOICES),
    (SELECT COUNT(*) FROM UTILS.STG_INVOICES)

UNION ALL

SELECT
    'PAYMENTS',
    (SELECT COUNT(*) FROM BRONZE.STREAM_PAYMENTS),
    (SELECT COUNT(*) FROM UTILS.STG_PAYMENTS)

UNION ALL

SELECT
    'PRODUCT_USAGE',
    (SELECT COUNT(*) FROM BRONZE.STREAM_PRODUCT_USAGE),
    (SELECT COUNT(*) FROM UTILS.STG_PRODUCT_USAGE)

UNION ALL

SELECT
    'SUPPORT_TICKETS',
    (SELECT COUNT(*) FROM BRONZE.STREAM_SUPPORT_TICKETS),
    (SELECT COUNT(*) FROM UTILS.STG_SUPPORT_TICKETS);


-- ============================================================
-- SECTION 2: STANDARDIZE THE BUSINESS DATE TO UTC
-- ============================================================

-- Create a reusable function that returns the current UTC
-- calendar date rather than the session-dependent date.
--
-- Execute this definition before updating validation views.

/*

CREATE OR REPLACE FUNCTION UTILS.FN_CURRENT_UTC_DATE()
RETURNS DATE
LANGUAGE SQL
AS
$$
    TO_DATE(
        CONVERT_TIMEZONE('UTC', CURRENT_TIMESTAMP())
    )
$$;

*/


-- Compare the session date with the UTC business date.

SELECT
    CURRENT_TIMESTAMP() AS SESSION_TIMESTAMP,

    CURRENT_DATE() AS SESSION_DATE,

    CONVERT_TIMEZONE(
        'UTC', CURRENT_TIMESTAMP()
    ) AS UTC_TIMESTAMP,

    TO_DATE(
        CONVERT_TIMEZONE('UTC', CURRENT_TIMESTAMP())
    ) AS UTC_DATE;


-- Verify the reusable function after deployment.

-- SELECT UTILS.FN_CURRENT_UTC_DATE() AS UTC_DATE;


-- ============================================================
-- SECTION 3: IDENTIFY SESSION-DEPENDENT VALIDATION RULES
-- ============================================================

-- Locate validation views containing CURRENT_DATE references.

SELECT
    TABLE_NAME AS VIEW_NAME,

    REGEXP_COUNT(
        VIEW_DEFINITION,
        'CURRENT_DATE',
        1,
        'i'
    ) AS OCCURRENCES

FROM SAAS_ANALYTICS_DB.INFORMATION_SCHEMA.VIEWS

WHERE TABLE_SCHEMA = 'UTILS'

  AND VIEW_DEFINITION ILIKE '%CURRENT_DATE%'

ORDER BY TABLE_NAME;


-- ============================================================
-- SECTION 4: PREVIEW VALIDATION VIEW CORRECTIONS
-- ============================================================

-- Retrieve complete view DDL using GET_DDL.
--
-- Replace CURRENT_DATE() references with the standardized
-- UTC business date function.
--
-- Add COPY GRANTS to preserve existing explicit privileges
-- when replacing the view.
--
-- Review every generated statement before applying it.
-- The replacement targets the project's existing simple
-- validation view definitions.

WITH VIEW_DDL AS
(
    SELECT
        'VW_CUSTOMERS_VALIDATED' AS VIEW_NAME,

        GET_DDL(
            'VIEW',
            'SAAS_ANALYTICS_DB.UTILS.VW_CUSTOMERS_VALIDATED',
            TRUE
        ) AS ORIGINAL_SQL

    UNION ALL

    SELECT
        'VW_INVOICES_VALIDATED',

        GET_DDL(
            'VIEW',
            'SAAS_ANALYTICS_DB.UTILS.VW_INVOICES_VALIDATED',
            TRUE
        )

    UNION ALL

    SELECT
        'VW_PAYMENTS_VALIDATED',

        GET_DDL(
            'VIEW',
            'SAAS_ANALYTICS_DB.UTILS.VW_PAYMENTS_VALIDATED',
            TRUE
        )

    UNION ALL

    SELECT
        'VW_SUBSCRIPTIONS_VALIDATED',

        GET_DDL(
            'VIEW',
            'SAAS_ANALYTICS_DB.UTILS.VW_SUBSCRIPTIONS_VALIDATED',
            TRUE
        )
)

SELECT
    VIEW_NAME,

    ORIGINAL_SQL,

    REGEXP_REPLACE(
        REGEXP_REPLACE(
            ORIGINAL_SQL,
            'CURRENT_DATE[[:space:]]*[(][[:space:]]*[)]',
            'SAAS_ANALYTICS_DB.UTILS.FN_CURRENT_UTC_DATE()',
            1,
            0,
            'i'
        ),
        '[[:space:]]+AS[[:space:]]+',
        ' COPY GRANTS AS ',
        1,
        1,
        'i'
    ) AS UPDATED_SQL

FROM VIEW_DDL

WHERE REGEXP_COUNT(
    ORIGINAL_SQL,
    'CURRENT_DATE[[:space:]]*[(][[:space:]]*[)]',
    1,
    'i'
) > 0

ORDER BY VIEW_NAME;


-- ============================================================
-- SECTION 5: APPLY UTC VALIDATION CORRECTIONS
-- ============================================================

-- Execute only after:
--
--   1. Confirming the pipeline is idle.
--   2. Creating FN_CURRENT_UTC_DATE.
--   3. Reviewing the original and generated DDL.
--   4. Confirming the views reference the intended tables.
--
-- Each view replacement is a separate DDL operation.
-- The entire correction is not one atomic transaction.
--
-- Views already using the UTC function are skipped.

/*

EXECUTE IMMEDIATE
$$

DECLARE

    V_SQL VARCHAR;

    C_VIEWS CURSOR FOR

        SELECT
            GET_DDL(
                'VIEW',
                'SAAS_ANALYTICS_DB.UTILS.VW_CUSTOMERS_VALIDATED',
                TRUE
            ) AS VIEW_DDL

        UNION ALL

        SELECT
            GET_DDL(
                'VIEW',
                'SAAS_ANALYTICS_DB.UTILS.VW_INVOICES_VALIDATED',
                TRUE
            )

        UNION ALL

        SELECT
            GET_DDL(
                'VIEW',
                'SAAS_ANALYTICS_DB.UTILS.VW_PAYMENTS_VALIDATED',
                TRUE
            )

        UNION ALL

        SELECT
            GET_DDL(
                'VIEW',
                'SAAS_ANALYTICS_DB.UTILS.VW_SUBSCRIPTIONS_VALIDATED',
                TRUE
            );

BEGIN

    FOR REC IN C_VIEWS DO

        IF (
            REGEXP_COUNT(
                REC.VIEW_DDL,
                'CURRENT_DATE[[:space:]]*[(][[:space:]]*[)]',
                1,
                'i'
            ) > 0
        ) THEN

            V_SQL := REGEXP_REPLACE(
                REC.VIEW_DDL,
                'CURRENT_DATE[[:space:]]*[(][[:space:]]*[)]',
                'SAAS_ANALYTICS_DB.UTILS.FN_CURRENT_UTC_DATE()',
                1,
                0,
                'i'
            );

            V_SQL := REGEXP_REPLACE(
                V_SQL,
                '[[:space:]]+AS[[:space:]]+',
                ' COPY GRANTS AS ',
                1,
                1,
                'i'
            );

            EXECUTE IMMEDIATE :V_SQL;

        END IF;

    END FOR;

    RETURN 'UTC validation view correction completed';

END;
$$;

*/


-- ============================================================
-- SECTION 6: VERIFY UTC VALIDATION IMPLEMENTATION
-- ============================================================

-- Inspect all four affected validation views.
--
-- Expected:
--   OLD_OCCURRENCES = 0
--   NEW_OCCURRENCES > 0
--
-- Review remaining references manually if necessary.

SELECT
    TABLE_NAME AS VIEW_NAME,

    REGEXP_COUNT(
        VIEW_DEFINITION,
        'CURRENT_DATE',
        1,
        'i'
    ) AS OLD_OCCURRENCES,

    REGEXP_COUNT(
        VIEW_DEFINITION,
        'FN_CURRENT_UTC_DATE',
        1,
        'i'
    ) AS NEW_OCCURRENCES

FROM SAAS_ANALYTICS_DB.INFORMATION_SCHEMA.VIEWS

WHERE TABLE_SCHEMA = 'UTILS'

AND TABLE_NAME IN (
    'VW_CUSTOMERS_VALIDATED',
    'VW_INVOICES_VALIDATED',
    'VW_PAYMENTS_VALIDATED',
    'VW_SUBSCRIPTIONS_VALIDATED'
)

ORDER BY TABLE_NAME;


-- ============================================================
-- SECTION 7: IDENTIFY CUSTOMERS REQUIRING RECOVERY
-- ============================================================

-- Audit tables contain cumulative rejection events.
--
-- Compare previously rejected customer IDs with current
-- Silver records to identify potential recovery candidates.

SELECT
    COUNT(*) AS REJECTION_EVENTS,

    COUNT(DISTINCT TRY_TO_NUMBER(A.CUSTOMER_ID))
        AS DISTINCT_REJECTED_CUSTOMERS,

    COUNT(
        DISTINCT CASE
            WHEN S.CUSTOMER_ID IS NULL
            THEN TRY_TO_NUMBER(A.CUSTOMER_ID)
        END
    ) AS DISTINCT_MISSING_CUSTOMERS

FROM AUDIT.REJECTED_CUSTOMERS A

LEFT JOIN SILVER.CUSTOMERS S
    ON TRY_TO_NUMBER(A.CUSTOMER_ID) = S.CUSTOMER_ID;


-- ============================================================
-- SECTION 8: PREVIEW ORIGINAL BRONZE CUSTOMER RECORDS
-- ============================================================

-- Match original source files and file row numbers.
--
-- EXISTS avoids multiplying Bronze records when multiple
-- Audit entries refer to the same source record.
--
-- Exclude customer IDs already present in Silver.

SELECT
    B.*

FROM BRONZE.RAW_CUSTOMERS B

WHERE EXISTS
(
    SELECT 1

    FROM AUDIT.REJECTED_CUSTOMERS A

    WHERE A.SOURCE_FILE = B.SOURCE_FILE
      AND A.FILE_ROW_NUMBER = B.FILE_ROW_NUMBER
)

AND NOT EXISTS
(
    SELECT 1

    FROM SILVER.CUSTOMERS S

    WHERE S.CUSTOMER_ID = TRY_TO_NUMBER(B.CUSTOMER_ID)
);


-- ============================================================
-- SECTION 9: RECOVER CUSTOMERS
-- ============================================================

-- Recover parent customer records first so dependent
-- subscriptions and downstream records can be validated.
--
-- Ensure customer staging and Stream are empty before
-- loading recovery candidates.

/*

INSERT INTO UTILS.STG_CUSTOMERS
(
    CUSTOMER_ID,
    CUSTOMER_NAME,
    COUNTRY,
    SIGNUP_DATE,
    SOURCE_FILE,
    FILE_ROW_NUMBER,
    FILE_CHECKSUM,
    FILE_MODIFIED_AT,
    SCAN_TIME
)
SELECT
    B.CUSTOMER_ID,
    B.CUSTOMER_NAME,
    B.COUNTRY,
    B.SIGNUP_DATE,
    B.SOURCE_FILE,
    B.FILE_ROW_NUMBER,
    B.FILE_CHECKSUM,
    B.FILE_MODIFIED_AT,
    B.SCAN_TIME

FROM BRONZE.RAW_CUSTOMERS B

WHERE EXISTS
(
    SELECT 1

    FROM AUDIT.REJECTED_CUSTOMERS A

    WHERE A.SOURCE_FILE = B.SOURCE_FILE
      AND A.FILE_ROW_NUMBER = B.FILE_ROW_NUMBER
)

AND NOT EXISTS
(
    SELECT 1

    FROM SILVER.CUSTOMERS S

    WHERE S.CUSTOMER_ID = TRY_TO_NUMBER(B.CUSTOMER_ID)
);

*/


-- Review validation results before processing staged records.

SELECT
    VALIDATION_STATUS,

    COUNT(*) AS TOTAL_RECORDS

FROM UTILS.VW_CUSTOMERS_VALIDATED

GROUP BY VALIDATION_STATUS;


-- Execute after reviewing the validation results.

-- CALL UTILS.SP_PROCESS_CUSTOMERS();


-- ============================================================
-- SECTION 10: RECOVER SUBSCRIPTION VERSIONS
-- ============================================================

-- Recover subscription records after parent customer
-- and plan records are available.
--
-- SUBSCRIPTION_ID + UPDATED_AT identifies a source version.
--
-- Previously missing historical versions are eligible
-- even when the subscription ID already exists in Silver.

/*

INSERT INTO UTILS.STG_SUBSCRIPTIONS
(
    SUBSCRIPTION_ID,
    CUSTOMER_ID,
    PLAN_ID,
    START_DATE,
    CANCELLATION_DATE,
    SUBSCRIPTION_STATUS,
    MONTHLY_AMOUNT,
    CURRENCY,
    UPDATED_AT,
    SOURCE_FILE,
    FILE_ROW_NUMBER,
    FILE_CHECKSUM,
    FILE_MODIFIED_AT,
    SCAN_TIME
)
SELECT
    B.SUBSCRIPTION_ID,
    B.CUSTOMER_ID,
    B.PLAN_ID,
    B.START_DATE,
    B.CANCELLATION_DATE,
    B.SUBSCRIPTION_STATUS,
    B.MONTHLY_AMOUNT,
    B.CURRENCY,
    B.UPDATED_AT,
    B.SOURCE_FILE,
    B.FILE_ROW_NUMBER,
    B.FILE_CHECKSUM,
    B.FILE_MODIFIED_AT,
    B.SCAN_TIME

FROM BRONZE.RAW_SUBSCRIPTIONS B

WHERE EXISTS
(
    SELECT 1

    FROM AUDIT.REJECTED_SUBSCRIPTIONS A

    WHERE A.SOURCE_FILE = B.SOURCE_FILE
      AND A.FILE_ROW_NUMBER = B.FILE_ROW_NUMBER
)

AND NOT EXISTS
(
    SELECT 1

    FROM SILVER.SUBSCRIPTION_VERSIONS S

    WHERE S.SUBSCRIPTION_ID =
        TRY_TO_NUMBER(B.SUBSCRIPTION_ID)

      AND S.UPDATED_AT =
        UTILS.FN_PARSE_UTC_TIMESTAMP(B.UPDATED_AT)
);

*/


-- Validate staged subscription versions.

SELECT
    VALIDATION_STATUS,

    COUNT(*) AS TOTAL_RECORDS

FROM UTILS.VW_SUBSCRIPTIONS_VALIDATED

GROUP BY VALIDATION_STATUS;


-- Execute after reviewing the validation results.

-- CALL UTILS.SP_PROCESS_SUBSCRIPTIONS();


-- ============================================================
-- SECTION 11: RECOVER INVOICES
-- ============================================================

-- Recover invoices after their required subscription
-- and customer records are available.

/*

INSERT INTO UTILS.STG_INVOICES
(
    INVOICE_ID,
    SUBSCRIPTION_ID,
    CUSTOMER_ID,
    PLAN_ID,
    INVOICE_DATE,
    DUE_DATE,
    INVOICE_AMOUNT,
    CURRENCY,
    SOURCE_FILE,
    FILE_ROW_NUMBER,
    FILE_CHECKSUM,
    FILE_MODIFIED_AT,
    SCAN_TIME
)
SELECT
    B.INVOICE_ID,
    B.SUBSCRIPTION_ID,
    B.CUSTOMER_ID,
    B.PLAN_ID,
    B.INVOICE_DATE,
    B.DUE_DATE,
    B.INVOICE_AMOUNT,
    B.CURRENCY,
    B.SOURCE_FILE,
    B.FILE_ROW_NUMBER,
    B.FILE_CHECKSUM,
    B.FILE_MODIFIED_AT,
    B.SCAN_TIME

FROM BRONZE.RAW_INVOICES B

WHERE EXISTS
(
    SELECT 1

    FROM AUDIT.REJECTED_INVOICES A

    WHERE A.SOURCE_FILE = B.SOURCE_FILE
      AND A.FILE_ROW_NUMBER = B.FILE_ROW_NUMBER
)

AND NOT EXISTS
(
    SELECT 1

    FROM SILVER.INVOICES S

    WHERE S.INVOICE_ID = TRY_TO_NUMBER(B.INVOICE_ID)
);

*/


-- Validate staged invoice records.

SELECT
    VALIDATION_STATUS,

    COUNT(*) AS TOTAL_RECORDS

FROM UTILS.VW_INVOICES_VALIDATED

GROUP BY VALIDATION_STATUS;


-- CALL UTILS.SP_PROCESS_INVOICES();


-- ============================================================
-- SECTION 12: RECOVER PAYMENTS
-- ============================================================

-- Recover payment attempts after their parent invoices
-- are available.
--
-- Match records by PAYMENT_ID, not INVOICE_ID,
-- to preserve separate payment attempts.

/*

INSERT INTO UTILS.STG_PAYMENTS
(
    RAW_DATA,
    SOURCE_FILE,
    FILE_ROW_NUMBER,
    FILE_CHECKSUM,
    FILE_MODIFIED_AT,
    SCAN_TIME
)
SELECT
    B.RAW_DATA,
    B.SOURCE_FILE,
    B.FILE_ROW_NUMBER,
    B.FILE_CHECKSUM,
    B.FILE_MODIFIED_AT,
    B.SCAN_TIME

FROM BRONZE.RAW_PAYMENTS B

WHERE EXISTS
(
    SELECT 1

    FROM AUDIT.REJECTED_PAYMENTS A

    WHERE A.SOURCE_FILE = B.SOURCE_FILE
      AND A.FILE_ROW_NUMBER = B.FILE_ROW_NUMBER
)

AND NOT EXISTS
(
    SELECT 1

    FROM SILVER.PAYMENTS S

    WHERE S.PAYMENT_ID =
        TRY_TO_NUMBER(B.RAW_DATA:payment_id::VARCHAR)
);

*/


-- Validate staged payment records.

SELECT
    VALIDATION_STATUS,

    COUNT(*) AS TOTAL_RECORDS

FROM UTILS.VW_PAYMENTS_VALIDATED

GROUP BY VALIDATION_STATUS;


-- CALL UTILS.SP_PROCESS_PAYMENTS();


-- ============================================================
-- SECTION 13: RECOVER PRODUCT USAGE EVENTS
-- ============================================================

-- Recover usage events after their required customer
-- and subscription records are available.
--
-- Existing event IDs are excluded because product usage
-- follows an insert-only processing strategy.

/*

INSERT INTO UTILS.STG_PRODUCT_USAGE
(
    RAW_DATA,
    SOURCE_FILE,
    FILE_ROW_NUMBER,
    FILE_CHECKSUM,
    FILE_MODIFIED_AT,
    SCAN_TIME
)
SELECT
    B.RAW_DATA,
    B.SOURCE_FILE,
    B.FILE_ROW_NUMBER,
    B.FILE_CHECKSUM,
    B.FILE_MODIFIED_AT,
    B.SCAN_TIME

FROM BRONZE.RAW_PRODUCT_USAGE B

WHERE EXISTS
(
    SELECT 1

    FROM AUDIT.REJECTED_PRODUCT_USAGE A

    WHERE A.SOURCE_FILE = B.SOURCE_FILE
      AND A.FILE_ROW_NUMBER = B.FILE_ROW_NUMBER
)

AND NOT EXISTS
(
    SELECT 1

    FROM SILVER.PRODUCT_USAGE S

    WHERE S.EVENT_ID =
        TRY_TO_NUMBER(B.RAW_DATA:event_id::VARCHAR)
);

*/


-- Validate staged product usage records.

SELECT
    VALIDATION_STATUS,

    COUNT(*) AS TOTAL_RECORDS

FROM UTILS.VW_PRODUCT_USAGE_VALIDATED

GROUP BY VALIDATION_STATUS;


-- CALL UTILS.SP_PROCESS_PRODUCT_USAGE();


-- ============================================================
-- SECTION 14: IDENTIFY UNRESOLVED REJECTION EVENTS
-- ============================================================

-- Count Audit entries whose associated business key or
-- subscription version is not currently represented in Silver.
--
-- These counts represent rejection events, not distinct
-- recoverable records.
--
-- Duplicate rejection events and permanently invalid source
-- records may remain in the Audit layer.

SELECT
    'CUSTOMERS' AS DATASET,

    COUNT(*) AS UNRESOLVED_REJECTION_EVENTS

FROM AUDIT.REJECTED_CUSTOMERS A

WHERE NOT EXISTS
(
    SELECT 1

    FROM SILVER.CUSTOMERS S

    WHERE S.CUSTOMER_ID = TRY_TO_NUMBER(A.CUSTOMER_ID)
)

UNION ALL

SELECT
    'SUBSCRIPTION_VERSIONS',

    COUNT(*)

FROM AUDIT.REJECTED_SUBSCRIPTIONS A

WHERE NOT EXISTS
(
    SELECT 1

    FROM SILVER.SUBSCRIPTION_VERSIONS S

    WHERE S.SUBSCRIPTION_ID =
        TRY_TO_NUMBER(A.SUBSCRIPTION_ID)

      AND S.UPDATED_AT =
        UTILS.FN_PARSE_UTC_TIMESTAMP(A.UPDATED_AT)
)

UNION ALL

SELECT
    'INVOICES',

    COUNT(*)

FROM AUDIT.REJECTED_INVOICES A

WHERE NOT EXISTS
(
    SELECT 1

    FROM SILVER.INVOICES S

    WHERE S.INVOICE_ID = TRY_TO_NUMBER(A.INVOICE_ID)
)

UNION ALL

SELECT
    'PAYMENTS',

    COUNT(*)

FROM AUDIT.REJECTED_PAYMENTS A

WHERE NOT EXISTS
(
    SELECT 1

    FROM SILVER.PAYMENTS S

    WHERE S.PAYMENT_ID =
        TRY_TO_NUMBER(A.RAW_DATA:payment_id::VARCHAR)
)

UNION ALL

SELECT
    'PRODUCT_USAGE',

    COUNT(*)

FROM AUDIT.REJECTED_PRODUCT_USAGE A

WHERE NOT EXISTS
(
    SELECT 1

    FROM SILVER.PRODUCT_USAGE S

    WHERE S.EVENT_ID =
        TRY_TO_NUMBER(A.RAW_DATA:event_id::VARCHAR)
)

ORDER BY DATASET;


-- ============================================================
-- SECTION 15: POST-RECOVERY BUSINESS KEY VALIDATION
-- ============================================================

-- Expected result: Zero issues for each dataset.
--
-- COUNT(*) - COUNT(DISTINCT business key) identifies
-- excess duplicate records and NULL business keys.

SELECT
    'Customer duplicate or NULL keys' AS CHECK_NAME,

    COUNT(*) - COUNT(DISTINCT CUSTOMER_ID) AS ISSUES

FROM SILVER.CUSTOMERS

UNION ALL

SELECT
    'Plan duplicate or NULL keys',
    COUNT(*) - COUNT(DISTINCT PLAN_ID)
FROM SILVER.PLANS

UNION ALL

SELECT
    'Subscription duplicate or NULL keys',
    COUNT(*) - COUNT(DISTINCT SUBSCRIPTION_ID)
FROM SILVER.SUBSCRIPTIONS

UNION ALL

SELECT
    'Invoice duplicate or NULL keys',
    COUNT(*) - COUNT(DISTINCT INVOICE_ID)
FROM SILVER.INVOICES

UNION ALL

SELECT
    'Payment duplicate or NULL keys',
    COUNT(*) - COUNT(DISTINCT PAYMENT_ID)
FROM SILVER.PAYMENTS

UNION ALL

SELECT
    'Usage event duplicate or NULL keys',
    COUNT(*) - COUNT(DISTINCT EVENT_ID)
FROM SILVER.PRODUCT_USAGE

UNION ALL

SELECT
    'Support ticket duplicate or NULL keys',
    COUNT(*) - COUNT(DISTINCT TICKET_ID)
FROM SILVER.SUPPORT_TICKETS

ORDER BY CHECK_NAME;


-- ============================================================
-- SECTION 16: POST-RECOVERY REFERENTIAL INTEGRITY
-- ============================================================

-- Verify required parent records exist.
--
-- Expected result: Zero issues for each relationship.

SELECT
    'Subscriptions without customers' AS CHECK_NAME,

    COUNT(*) AS ISSUES

FROM SILVER.SUBSCRIPTIONS S

WHERE NOT EXISTS
(
    SELECT 1

    FROM SILVER.CUSTOMERS C

    WHERE C.CUSTOMER_ID = S.CUSTOMER_ID
)

UNION ALL

SELECT
    'Subscriptions without plans',

    COUNT(*)

FROM SILVER.SUBSCRIPTIONS S

WHERE NOT EXISTS
(
    SELECT 1

    FROM SILVER.PLANS P

    WHERE P.PLAN_ID = S.PLAN_ID
)

UNION ALL

SELECT
    'Invoices without subscriptions',

    COUNT(*)

FROM SILVER.INVOICES I

WHERE NOT EXISTS
(
    SELECT 1

    FROM SILVER.SUBSCRIPTIONS S

    WHERE S.SUBSCRIPTION_ID = I.SUBSCRIPTION_ID
)

UNION ALL

SELECT
    'Payments without invoices',

    COUNT(*)

FROM SILVER.PAYMENTS P

WHERE NOT EXISTS
(
    SELECT 1

    FROM SILVER.INVOICES I

    WHERE I.INVOICE_ID = P.INVOICE_ID
)

UNION ALL

SELECT
    'Usage events without subscriptions',

    COUNT(*)

FROM SILVER.PRODUCT_USAGE U

WHERE NOT EXISTS
(
    SELECT 1

    FROM SILVER.SUBSCRIPTIONS S

    WHERE S.SUBSCRIPTION_ID = U.SUBSCRIPTION_ID
)

UNION ALL

SELECT
    'Support tickets without customers',

    COUNT(*)

FROM SILVER.SUPPORT_TICKETS T

WHERE NOT EXISTS
(
    SELECT 1

    FROM SILVER.CUSTOMERS C

    WHERE C.CUSTOMER_ID = T.CUSTOMER_ID
)

ORDER BY CHECK_NAME;


-- ============================================================
-- SECTION 17: POST-RECOVERY SUBSCRIPTION HISTORY VALIDATION
-- ============================================================

-- Verify version key uniqueness, current-state consistency
-- and SCD Type 2 validity intervals.
--
-- Expected result: Zero issues.

SELECT
    'Duplicate or NULL subscription version keys'
        AS CHECK_NAME,

    COUNT(*) AS ISSUES

FROM
(
    SELECT
        SUBSCRIPTION_ID,
        UPDATED_AT

    FROM SILVER.SUBSCRIPTION_VERSIONS

    GROUP BY
        SUBSCRIPTION_ID,
        UPDATED_AT

    HAVING COUNT(*) > 1
        OR SUBSCRIPTION_ID IS NULL
        OR UPDATED_AT IS NULL
)

UNION ALL

SELECT
    'Current subscriptions missing or outdated',

    COUNT(*)

FROM
(
    SELECT
        SUBSCRIPTION_ID,

        MAX(UPDATED_AT) AS LATEST_UPDATE

    FROM SILVER.SUBSCRIPTION_VERSIONS

    GROUP BY SUBSCRIPTION_ID
) H

FULL OUTER JOIN SILVER.SUBSCRIPTIONS S

    ON H.SUBSCRIPTION_ID = S.SUBSCRIPTION_ID

WHERE H.SUBSCRIPTION_ID IS NULL
   OR S.SUBSCRIPTION_ID IS NULL
   OR H.LATEST_UPDATE IS DISTINCT FROM S.UPDATED_AT

UNION ALL

SELECT
    'Invalid SCD2 validity intervals',

    COUNT(*)

FROM GOLD.DIM_SUBSCRIPTION_HISTORY

WHERE VALID_FROM IS NULL
   OR VALID_TO <= VALID_FROM

UNION ALL

SELECT
    'Incorrect SCD2 current record count',

    COUNT(*)

FROM
(
    SELECT
        SUBSCRIPTION_ID

    FROM GOLD.DIM_SUBSCRIPTION_HISTORY

    GROUP BY SUBSCRIPTION_ID

    HAVING SUM(IFF(IS_CURRENT, 1, 0)) <> 1
)

ORDER BY CHECK_NAME;


-- ============================================================
-- SECTION 18: VERIFY STAGING CLEANUP
-- ============================================================

-- Expected result: Zero remaining staging records.
--
-- Review Stream readiness again before resuming normal
-- incremental processing.

SELECT
    'CUSTOMERS' AS DATASET,

    COUNT(*) AS REMAINING_STAGING_RECORDS

FROM UTILS.STG_CUSTOMERS

UNION ALL

SELECT
    'PLANS',
    COUNT(*)
FROM UTILS.STG_PLANS

UNION ALL

SELECT
    'SUBSCRIPTIONS',
    COUNT(*)
FROM UTILS.STG_SUBSCRIPTIONS

UNION ALL

SELECT
    'INVOICES',
    COUNT(*)
FROM UTILS.STG_INVOICES

UNION ALL

SELECT
    'PAYMENTS',
    COUNT(*)
FROM UTILS.STG_PAYMENTS

UNION ALL

SELECT
    'PRODUCT_USAGE',
    COUNT(*)
FROM UTILS.STG_PRODUCT_USAGE

UNION ALL

SELECT
    'SUPPORT_TICKETS',
    COUNT(*)
FROM UTILS.STG_SUPPORT_TICKETS;


-- ============================================================
-- SECTION 19: RECONCILE SILVER AND GOLD REVENUE
-- ============================================================

-- Verify source currency before interpreting company-wide
-- monetary totals.

SELECT
    COUNT(DISTINCT CURRENCY) AS DISTINCT_CURRENCIES

FROM SILVER.SUBSCRIPTIONS

WHERE SUBSCRIPTION_STATUS = 'ACTIVE';


-- Compare current revenue after Dynamic Table refresh.
--
-- Combined monetary totals are meaningful only when
-- the underlying amounts use a common currency.

SELECT
    'SILVER' AS DATA_LAYER,

    COUNT(*) AS ACTIVE_SUBSCRIPTIONS,

    SUM(MONTHLY_AMOUNT) AS MRR,

    SUM(MONTHLY_AMOUNT) * 12 AS ARR

FROM SILVER.SUBSCRIPTIONS

WHERE SUBSCRIPTION_STATUS = 'ACTIVE'

UNION ALL

SELECT
    'GOLD',

    TOTAL_ACTIVE_SUBSCRIPTIONS,

    TOTAL_MRR,

    TOTAL_ARR

FROM GOLD.DT_COMPANY_REVENUE;


-- ============================================================
-- SECTION 20: INSPECT dbt SNAPSHOT HISTORY
-- ============================================================

-- Inspect a subscription with multiple snapshot versions.
--
-- Execute after the relevant dbt snapshot job has completed.
--
-- A recovery operation in Snowflake does not automatically
-- execute dbt models or snapshots.

SELECT
    SUBSCRIPTION_ID,
    PLAN_ID,
    MONTHLY_AMOUNT,
    SUBSCRIPTION_STATUS,
    UPDATED_AT,
    DBT_VALID_FROM,
    DBT_VALID_TO

FROM SAAS_ANALYTICS_DB.DBT_DEV.SNAPSHOT_SUBSCRIPTIONS

WHERE SUBSCRIPTION_ID =
(
    SELECT MIN(SUBSCRIPTION_ID)

    FROM SAAS_ANALYTICS_DB.DBT_DEV.SNAPSHOT_SUBSCRIPTIONS

    WHERE DBT_VALID_TO IS NOT NULL
)

ORDER BY DBT_VALID_FROM;


-- ============================================================
-- SECTION 21: RECOVERY DESIGN ASSUMPTIONS
-- ============================================================

-- 1. CONTROLLED MAINTENANCE
--
--    Recovery is performed while normal incremental
--    processing and additional ingestion are idle.
--
--    Staging tables must be empty before loading
--    recovery candidates.


-- 2. ORIGINAL SOURCE LINEAGE
--
--    Previously rejected records are retrieved from Bronze
--    using their original source filenames and row numbers.
--
--    Original ingestion metadata is preserved.
--
--    This assumes that file names and row positions
--    reliably identify the original source records.


-- 3. DEPENDENCY-AWARE RECOVERY
--
--    Recovery follows parent-child dependencies:
--
--      Customers
--          -> Subscriptions
--          -> Invoices
--          -> Payments
--
--    Product usage is recovered after required customer
--    and subscription records become available.


-- 4. VERSION PRESERVATION
--
--    Subscription recovery checks both SUBSCRIPTION_ID
--    and normalized UPDATED_AT.
--
--    Previously missing valid historical versions can
--    be retained without overwriting newer current states.


-- 5. RECOVERY SCOPE
--
--    For customers, invoices, payments and product usage,
--    this workflow targets missing business keys.
--
--    It does not automatically correct existing Silver
--    records with the same business key.


-- 6. AUDIT HISTORY
--
--    Original Audit records are retained.
--
--    Records that remain invalid during replay may
--    generate additional Audit entries.
--
--    A rejection event is not equivalent to a unique
--    rejected or recoverable business record.


-- 7. TRANSACTION BOUNDARIES
--
--    Each processing procedure manages its own transaction.
--
--    Manual staging and procedure execution are separate
--    operations.
--
--    If a procedure fails, investigate the remaining
--    staged records before attempting another replay.


-- 8. DOWNSTREAM REFRESH
--
--    After completing recovery, verify Dynamic Table
--    refresh results and execute the required dbt jobs
--    or snapshots separately.


-- 9. HISTORICAL COVERAGE LIMITATION
--
--    Recovery can restore previously rejected records
--    that are present in Bronze.
--
--    It cannot reliably reconstruct subscription versions
--    that were never supplied by the source system.


-- ============================================================
-- END OF TIMEZONE CORRECTION AND DATA RECOVERY
-- ============================================================