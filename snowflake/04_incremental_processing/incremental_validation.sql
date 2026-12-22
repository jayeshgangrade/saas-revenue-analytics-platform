-- =============================================================================
-- PROJECT     : SaaS Revenue & Customer Intelligence Platform
-- MODULE      : 04 - Incremental Processing
-- FILE        : incremental_validation.sql
--
-- PURPOSE:
--   1. Inspect existing historical validation views.
--   2. Retain the reusable UTC timestamp conversion function.
--   3. Redirect all seven validation views to staging tables.
--   4. Preserve existing business validation rules.
--   5. Preserve existing view grants during replacement.
--   6. Verify incremental validation readiness.
--
-- PREREQUISITES:
--   - environment_setup.sql
--   - bronze_ingestion.sql
--   - bronze_streams.sql
--   - All seven historical Silver initialization scripts.
--   - incremental_setup.sql
--
-- DESIGN PRINCIPLES:
--   - Reuse historical business validation logic.
--   - Avoid scanning complete Bronze tables for each batch.
--   - Validate only records staged for incremental processing.
--   - Preserve raw values and ingestion metadata.
--   - Maintain consistent UTC timestamp conventions.
--   - Avoid unnecessary timestamp expression replacements.
--
-- EXECUTION NOTES:
--   - Execute after completing historical Silver initialization.
--   - Ensure all seven staging tables exist.
--   - Ensure the incremental pipeline is idle.
--   - Do not execute while processing or recovery is active.
--   - This script replaces validation view definitions.
--   - It does not consume streams or modify Silver records.
--   - View replacements are separate DDL operations.
--   - A failure may leave some views already redirected.
--   - Investigate failures before starting incremental processing.
-- =============================================================================


-- =============================================================================
-- SECTION 1: SESSION CONFIGURATION
-- =============================================================================

USE ROLE ACCOUNTADMIN;
USE WAREHOUSE TRANSFORM_WH;
USE DATABASE SAAS_ANALYTICS_DB;
USE SCHEMA UTILS;


-- =============================================================================
-- SECTION 2: INSPECT EXISTING VALIDATION VIEW DEFINITIONS
-- =============================================================================

-- GET_DDL retrieves the SQL definition of an existing object.
--
-- Inspect all seven validation views before redirecting
-- their source tables.
--
-- During historical initialization, these views read
-- from their corresponding Bronze tables.
--
-- After incremental configuration, they read from
-- their corresponding transient staging tables.


SELECT
    'CUSTOMERS' AS DATASET,
    GET_DDL(
        'VIEW',
        'UTILS.VW_CUSTOMERS_VALIDATED'
    ) AS VIEW_DDL

UNION ALL

SELECT
    'PLANS',
    GET_DDL(
        'VIEW',
        'UTILS.VW_PLANS_VALIDATED'
    )

UNION ALL

SELECT
    'SUBSCRIPTIONS',
    GET_DDL(
        'VIEW',
        'UTILS.VW_SUBSCRIPTIONS_VALIDATED'
    )

UNION ALL

SELECT
    'INVOICES',
    GET_DDL(
        'VIEW',
        'UTILS.VW_INVOICES_VALIDATED'
    )

UNION ALL

SELECT
    'PAYMENTS',
    GET_DDL(
        'VIEW',
        'UTILS.VW_PAYMENTS_VALIDATED'
    )

UNION ALL

SELECT
    'PRODUCT_USAGE',
    GET_DDL(
        'VIEW',
        'UTILS.VW_PRODUCT_USAGE_VALIDATED'
    )

UNION ALL

SELECT
    'SUPPORT_TICKETS',
    GET_DDL(
        'VIEW',
        'UTILS.VW_SUPPORT_TICKETS_VALIDATED'
    );


-- =============================================================================
-- SECTION 3: OPTIONAL INCREMENTAL SOURCE INSPECTION
-- =============================================================================

-- These diagnostic queries inspect source files directly
-- from Azure without loading them into Bronze.
--
-- They do not consume stream records.
--
-- Execute only when:
--   - Incremental source files are available.
--   - Azure stage credentials are valid.
--   - Source timestamp investigation is required.
--
-- These queries are not required for view configuration.


-- -----------------------------------------------------------------------------
-- 3.1 SUBSCRIPTION UPDATE TIMESTAMPS
-- -----------------------------------------------------------------------------

/*

SELECT
    $1 AS SUBSCRIPTION_ID,
    $9 AS UPDATED_AT,
    METADATA$FILENAME AS SOURCE_FILE

FROM @UTILS.AZURE_LANDING_STAGE/subscriptions/
(
    FILE_FORMAT => 'UTILS.FF_CSV',
    PATTERN => '.*subscriptions_incremental_.*[.]csv'
)

LIMIT 5;

*/


-- -----------------------------------------------------------------------------
-- 3.2 PAYMENT TIMESTAMPS
-- -----------------------------------------------------------------------------

/*

SELECT
    $1:payment_id AS PAYMENT_ID,
    $1:payment_date AS PAYMENT_DATE,
    METADATA$FILENAME AS SOURCE_FILE

FROM @UTILS.AZURE_LANDING_STAGE/payments/
(
    FILE_FORMAT => 'UTILS.FF_JSON',
    PATTERN => '.*payments_incremental_.*[.]json'
)

LIMIT 5;

*/


-- -----------------------------------------------------------------------------
-- 3.3 PRODUCT USAGE TIMESTAMPS
-- -----------------------------------------------------------------------------

/*

SELECT
    $1:event_id AS EVENT_ID,
    $1:event_timestamp AS EVENT_TIMESTAMP,
    TYPEOF($1:event_timestamp) AS SOURCE_DATA_TYPE,
    METADATA$FILENAME AS SOURCE_FILE

FROM @UTILS.AZURE_LANDING_STAGE/product_usage/
(
    FILE_FORMAT => 'UTILS.FF_PARQUET',
    PATTERN => '.*product_usage_incremental_.*[.]parquet'
)

LIMIT 5;

*/


-- -----------------------------------------------------------------------------
-- 3.4 SUPPORT TICKET TIMESTAMPS
-- -----------------------------------------------------------------------------

/*

SELECT
    $1:ticket_id AS TICKET_ID,
    $1:created_at AS CREATED_AT,
    $1:resolved_at AS RESOLVED_AT,
    METADATA$FILENAME AS SOURCE_FILE

FROM @UTILS.AZURE_LANDING_STAGE/support_tickets/
(
    FILE_FORMAT => 'UTILS.FF_JSON',
    PATTERN => '.*support_tickets_incremental_.*[.]json'
)

LIMIT 5;

*/


-- -----------------------------------------------------------------------------
-- 3.5 RESOLVED SUPPORT TICKET TIMESTAMPS
-- -----------------------------------------------------------------------------

/*

SELECT
    $1:ticket_id AS TICKET_ID,
    $1:created_at AS CREATED_AT,
    $1:resolved_at AS RESOLVED_AT

FROM @UTILS.AZURE_LANDING_STAGE/support_tickets/
(
    FILE_FORMAT => 'UTILS.FF_JSON',
    PATTERN => '.*support_tickets_incremental_.*[.]json'
)

WHERE UPPER(TRIM($1:ticket_status::VARCHAR)) = 'RESOLVED'

LIMIT 5;

*/


-- =============================================================================
-- SECTION 4: REUSABLE UTC TIMESTAMP CONVERSION FUNCTION
-- =============================================================================

-- Convert supported timestamp representations into
-- UTC TIMESTAMP_NTZ values.
--
-- Example source representations:
--
--   2026-12-02
--   2026-05-10T18:34:25.000
--   2026-12-07T20:18:43.727112+00:00
--   2026-12-08 09:16:23.000
--   2026-12-08T10:00:00-05:00
--
-- Timestamps without explicit timezone information
-- are assumed to represent UTC.
--
-- Invalid timestamps return NULL.
--
-- This function is retained for compatibility with
-- existing project utilities and development history.
--
-- Revised historical Silver views already contain
-- their own timestamp normalization expressions.
--
-- The dynamic view configuration below does not
-- require those expressions to be replaced.


CREATE OR REPLACE FUNCTION UTILS.FN_PARSE_UTC_TIMESTAMP(
    P_TIMESTAMP VARCHAR
)
RETURNS TIMESTAMP_NTZ
LANGUAGE SQL
AS
$$
    CASE

        WHEN REGEXP_LIKE(
            TRIM(P_TIMESTAMP),
            '.*(Z|[+-][0-9]{2}:[0-9]{2})$'
        )
        THEN CONVERT_TIMEZONE(
            'UTC',
            TRY_TO_TIMESTAMP_TZ(
                TRIM(P_TIMESTAMP),
                'AUTO'
            )
        )::TIMESTAMP_NTZ

        ELSE TRY_TO_TIMESTAMP_NTZ(
            TRIM(P_TIMESTAMP),
            'AUTO'
        )

    END
$$;


-- =============================================================================
-- SECTION 5: VERIFY UTC TIMESTAMP CONVERSION FUNCTION
-- =============================================================================

-- Test:
--   1. Date-only values.
--   2. Historical timestamp formats.
--   3. Incremental timestamp formats.
--   4. Positive and negative timezone offsets.
--   5. Invalid timestamps.
--   6. SQL NULL values.
--
-- Expected result: PASS for every test case.
--
-- These tests validate the reusable UDF independently.
-- They do not validate every inline timestamp expression
-- contained in the Silver validation views.


WITH TEST_CASES AS
(
    SELECT
        COLUMN1::VARCHAR AS TEST_NAME,
        COLUMN2::VARCHAR AS ORIGINAL_VALUE,
        COLUMN3::VARCHAR AS EXPECTED_VALUE

    FROM VALUES

        (
            'DATE_ONLY',
            '2026-12-02',
            '2026-12-02 00:00:00'
        ),

        (
            'HISTORICAL_TIMESTAMP',
            '2026-05-10T18:34:25.000',
            '2026-05-10 18:34:25'
        ),

        (
            'UTC_OFFSET_TIMESTAMP',
            '2026-12-07T20:18:43.727112+00:00',
            '2026-12-07 20:18:43.727112'
        ),

        (
            'TIMESTAMP_WITH_SPACE',
            '2026-12-08 09:16:23.000',
            '2026-12-08 09:16:23'
        ),

        (
            'NEGATIVE_TIMEZONE_OFFSET',
            '2026-12-08T10:00:00-05:00',
            '2026-12-08 15:00:00'
        ),

        (
            'POSITIVE_TIMEZONE_OFFSET',
            '2026-12-08T10:00:00+05:30',
            '2026-12-08 04:30:00'
        ),

        (
            'UTC_DATE_BOUNDARY',
            '2026-12-08T23:30:00-05:00',
            '2026-12-09 04:30:00'
        ),

        (
            'UTC_Z_SUFFIX',
            '2026-12-08T10:00:00Z',
            '2026-12-08 10:00:00'
        ),

        (
            'INVALID_TIMESTAMP',
            'invalid_timestamp',
            NULL
        ),

        (
            'NULL_TIMESTAMP',
            NULL,
            NULL
        )
),

TEST_RESULTS AS
(
    SELECT
        TEST_NAME,
        ORIGINAL_VALUE,

        TRY_TO_TIMESTAMP_NTZ(
            EXPECTED_VALUE,
            'AUTO'
        ) AS EXPECTED_TIMESTAMP,

        UTILS.FN_PARSE_UTC_TIMESTAMP(
            ORIGINAL_VALUE
        ) AS ACTUAL_TIMESTAMP

    FROM TEST_CASES
)

SELECT
    TEST_NAME,
    ORIGINAL_VALUE,
    EXPECTED_TIMESTAMP,
    ACTUAL_TIMESTAMP,

    CASE
        WHEN ACTUAL_TIMESTAMP
            IS NOT DISTINCT FROM EXPECTED_TIMESTAMP
            THEN 'PASS'

        ELSE 'FAIL'

    END AS TEST_STATUS

FROM TEST_RESULTS

ORDER BY TEST_NAME;


-- =============================================================================
-- SECTION 6: PRE-CONFIGURATION STAGING READINESS
-- =============================================================================

-- Staging tables should be empty before changing
-- validation view definitions.
--
-- Expected result: zero records for all seven datasets.
--
-- These counts are diagnostic and do not automatically
-- prevent subsequent execution.


SELECT
    'CUSTOMERS' AS DATASET,
    COUNT(*) AS STAGING_RECORD_COUNT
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


-- =============================================================================
-- SECTION 7: DYNAMIC VALIDATION VIEW CONFIGURATION
-- =============================================================================

-- Redirect all seven historical validation views.
--
-- Example:
--
--   BRONZE.RAW_CUSTOMERS
--
-- becomes:
--
--   UTILS.STG_CUSTOMERS
--
-- All existing column definitions, joins, timestamp
-- conversions and business validation rules are retained.
--
-- The revised Silver scripts already implement the
-- required timestamp normalization expressions.
--
-- Therefore, no timestamp expression replacement
-- is performed here.
--
-- COPY GRANTS preserves existing non-ownership grants
-- when a validation view is replaced.
--
-- The current database and schema must remain:
--
--   SAAS_ANALYTICS_DB.UTILS
--
-- GET_DDL can return an unqualified view name.
--
-- The replacement logic expects the unquoted,
-- schema-qualified source references used by this project.
--
-- Unexpected source references or DDL structures
-- raise an exception rather than silently continuing.
--
-- View replacements are not atomic across all seven views.


USE DATABASE SAAS_ANALYTICS_DB;
USE SCHEMA UTILS;


EXECUTE IMMEDIATE
$$

DECLARE

    V_DATASET VARCHAR;
    V_VIEW_NAME VARCHAR;

    V_BRONZE_SOURCE VARCHAR;
    V_STAGING_SOURCE VARCHAR;

    V_DDL VARCHAR;
    V_UPDATED_DDL VARCHAR;
    V_VERIFIED_DDL VARCHAR;

    V_UPDATED_COUNT NUMBER DEFAULT 0;
    V_SKIPPED_COUNT NUMBER DEFAULT 0;

    INVALID_VIEW_SOURCE EXCEPTION (
        -20001,
        'Unexpected validation view source. Inspect GET_DDL.'
    );

    INVALID_VIEW_DDL EXCEPTION (
        -20002,
        'Unexpected validation view DDL structure.'
    );

    VIEW_VERIFICATION_FAILED EXCEPTION (
        -20003,
        'Validation view source verification failed.'
    );


    -- Process all seven project datasets.

    DATASETS CURSOR FOR

        SELECT COLUMN1 AS DATASET

        FROM VALUES
            ('CUSTOMERS'),
            ('PLANS'),
            ('SUBSCRIPTIONS'),
            ('INVOICES'),
            ('PAYMENTS'),
            ('PRODUCT_USAGE'),
            ('SUPPORT_TICKETS');


BEGIN

    FOR REC IN DATASETS DO

        V_DATASET := REC.DATASET;

        V_VIEW_NAME :=
            'UTILS.VW_' || V_DATASET || '_VALIDATED';

        V_BRONZE_SOURCE :=
            'BRONZE.RAW_' || V_DATASET;

        V_STAGING_SOURCE :=
            'UTILS.STG_' || V_DATASET;


        -- ---------------------------------------------------------------------
        -- 7.1 RETRIEVE EXISTING VIEW DEFINITION
        -- ---------------------------------------------------------------------

        SELECT GET_DDL(
            'VIEW',
            :V_VIEW_NAME
        )
        INTO :V_DDL;


        -- ---------------------------------------------------------------------
        -- 7.2 CHECK CURRENT SOURCE CONFIGURATION
        -- ---------------------------------------------------------------------
        --
        -- If the view already references its staging
        -- table and no longer references Bronze,
        -- skip unnecessary replacement.
        --
        -- This supports re-execution after a partially
        -- completed configuration.


        IF (
            CONTAINS(
                UPPER(V_DDL),
                V_STAGING_SOURCE
            )

            AND NOT CONTAINS(
                UPPER(V_DDL),
                V_BRONZE_SOURCE
            )
        ) THEN

            V_SKIPPED_COUNT :=
                V_SKIPPED_COUNT + 1;


        ELSE

            -- Reject unexpected source configurations.

            IF (
                NOT CONTAINS(
                    UPPER(V_DDL),
                    V_BRONZE_SOURCE
                )

                OR CONTAINS(
                    UPPER(V_DDL),
                    V_STAGING_SOURCE
                )
            ) THEN

                RAISE INVALID_VIEW_SOURCE;

            END IF;


            -- -----------------------------------------------------------------
            -- 7.3 REPLACE HISTORICAL BRONZE SOURCE
            -- -----------------------------------------------------------------
            --
            -- Case-insensitive replacement is used
            -- for the project's known source identifier.
            --
            -- The remaining view definition is preserved.


            V_UPDATED_DDL := REGEXP_REPLACE(
                V_DDL,

                '(^|[^[:alnum:]_])'
                    || REPLACE(
                        V_BRONZE_SOURCE,
                        '.',
                        '[.]'
                    )
                    || '([^[:alnum:]_]|$)',

                '\\1' || V_STAGING_SOURCE || '\\2',

                1,
                0,
                'i'
            );


            -- Verify that the intended replacement
            -- occurred before executing any DDL.

            IF (
                V_UPDATED_DDL = V_DDL

                OR NOT CONTAINS(
                    UPPER(V_UPDATED_DDL),
                    V_STAGING_SOURCE
                )

                OR CONTAINS(
                    UPPER(V_UPDATED_DDL),
                    V_BRONZE_SOURCE
                )
            ) THEN

                RAISE INVALID_VIEW_SOURCE;

            END IF;


            -- -----------------------------------------------------------------
            -- 7.4 PRESERVE EXISTING VIEW GRANTS
            -- -----------------------------------------------------------------
            --
            -- GET_DDL does not normally include COPY GRANTS.
            --
            -- For the project's standard validation views,
            -- insert COPY GRANTS immediately before the
            -- AS keyword introducing the view query.
            --
            -- Expected query structure:
            --
            --   CREATE OR REPLACE VIEW ...
            --   [column list]
            --   AS SELECT ...
            --
            -- or:
            --
            --   CREATE OR REPLACE VIEW ...
            --   [column list]
            --   AS WITH ...


            IF (
                NOT CONTAINS(
                    UPPER(V_UPDATED_DDL),
                    'COPY GRANTS'
                )
            ) THEN

                IF (
                    NOT REGEXP_LIKE(
                        V_UPDATED_DDL,
                        '.*[[:space:]]AS[[:space:]]+(WITH|SELECT)[[:space:]].*',
                        'is'
                    )
                ) THEN

                    RAISE INVALID_VIEW_DDL;

                END IF;


                V_UPDATED_DDL := REGEXP_REPLACE(
                    V_UPDATED_DDL,

                    '[[:space:]]AS[[:space:]]+(WITH|SELECT)([[:space:]])',

                    ' COPY GRANTS AS \\1\\2',

                    1,
                    1,
                    'i'
                );

            END IF;


            -- -----------------------------------------------------------------
            -- 7.5 EXECUTE UPDATED VIEW DEFINITION
            -- -----------------------------------------------------------------

            EXECUTE IMMEDIATE :V_UPDATED_DDL;


            -- -----------------------------------------------------------------
            -- 7.6 VERIFY UPDATED VIEW DEFINITION
            -- -----------------------------------------------------------------

            SELECT GET_DDL(
                'VIEW',
                :V_VIEW_NAME
            )
            INTO :V_VERIFIED_DDL;


            IF (
                NOT CONTAINS(
                    UPPER(V_VERIFIED_DDL),
                    V_STAGING_SOURCE
                )

                OR CONTAINS(
                    UPPER(V_VERIFIED_DDL),
                    V_BRONZE_SOURCE
                )
            ) THEN

                RAISE VIEW_VERIFICATION_FAILED;

            END IF;


            V_UPDATED_COUNT :=
                V_UPDATED_COUNT + 1;

        END IF;

    END FOR;


    RETURN
        'Validation configuration completed. Updated: '
        || TO_VARCHAR(V_UPDATED_COUNT)
        || ', Already configured: '
        || TO_VARCHAR(V_SKIPPED_COUNT);

END;

$$;


-- =============================================================================
-- SECTION 8: VERIFY VALIDATION VIEW SOURCE CONFIGURATION
-- =============================================================================

-- Expected result:
-- All seven datasets return READY.
--
-- This diagnostic checks source identifier references
-- within the generated view definitions.
--
-- It is designed for the project's known view structure
-- and is not a general-purpose SQL dependency parser.


WITH VIEW_DEFINITIONS AS
(
    SELECT
        'CUSTOMERS' AS DATASET,

        GET_DDL(
            'VIEW',
            'UTILS.VW_CUSTOMERS_VALIDATED'
        ) AS VIEW_DDL

    UNION ALL

    SELECT
        'PLANS',
        GET_DDL(
            'VIEW',
            'UTILS.VW_PLANS_VALIDATED'
        )

    UNION ALL

    SELECT
        'SUBSCRIPTIONS',
        GET_DDL(
            'VIEW',
            'UTILS.VW_SUBSCRIPTIONS_VALIDATED'
        )

    UNION ALL

    SELECT
        'INVOICES',
        GET_DDL(
            'VIEW',
            'UTILS.VW_INVOICES_VALIDATED'
        )

    UNION ALL

    SELECT
        'PAYMENTS',
        GET_DDL(
            'VIEW',
            'UTILS.VW_PAYMENTS_VALIDATED'
        )

    UNION ALL

    SELECT
        'PRODUCT_USAGE',
        GET_DDL(
            'VIEW',
            'UTILS.VW_PRODUCT_USAGE_VALIDATED'
        )

    UNION ALL

    SELECT
        'SUPPORT_TICKETS',
        GET_DDL(
            'VIEW',
            'UTILS.VW_SUPPORT_TICKETS_VALIDATED'
        )
),

SOURCE_VERIFICATION AS
(
    SELECT
        DATASET,

        'UTILS.STG_' || DATASET
            AS EXPECTED_SOURCE,

        CONTAINS(
            UPPER(VIEW_DDL),
            'UTILS.STG_' || DATASET
        ) AS REFERENCES_STAGING,

        CONTAINS(
            UPPER(VIEW_DDL),
            'BRONZE.RAW_' || DATASET
        ) AS REFERENCES_BRONZE,

        CONTAINS(
            UPPER(VIEW_DDL),
            'FN_PARSE_UTC_TIMESTAMP'
        ) AS USES_TIMESTAMP_UDF

    FROM VIEW_DEFINITIONS
)

SELECT
    DATASET,
    EXPECTED_SOURCE,
    REFERENCES_STAGING,
    REFERENCES_BRONZE,
    USES_TIMESTAMP_UDF,

    CASE
        WHEN REFERENCES_STAGING
            AND NOT REFERENCES_BRONZE
            THEN 'READY'

        ELSE 'REVIEW_REQUIRED'

    END AS CONFIGURATION_STATUS

FROM SOURCE_VERIFICATION

ORDER BY DATASET;


-- =============================================================================
-- SECTION 9: VERIFY INCREMENTAL VALIDATION VIEW COUNTS
-- =============================================================================

-- When staging tables are empty, their corresponding
-- validation views should also return zero records.
--
-- This confirms that the configured views can be queried.
--
-- Zero counts alone do not prove that all business
-- validation rules behave correctly for incoming data.


WITH VALIDATION_COUNTS AS
(
    SELECT
        'CUSTOMERS' AS DATASET,
        COUNT(*) AS RECORD_COUNT
    FROM UTILS.VW_CUSTOMERS_VALIDATED

    UNION ALL

    SELECT
        'PLANS',
        COUNT(*)
    FROM UTILS.VW_PLANS_VALIDATED

    UNION ALL

    SELECT
        'SUBSCRIPTIONS',
        COUNT(*)
    FROM UTILS.VW_SUBSCRIPTIONS_VALIDATED

    UNION ALL

    SELECT
        'INVOICES',
        COUNT(*)
    FROM UTILS.VW_INVOICES_VALIDATED

    UNION ALL

    SELECT
        'PAYMENTS',
        COUNT(*)
    FROM UTILS.VW_PAYMENTS_VALIDATED

    UNION ALL

    SELECT
        'PRODUCT_USAGE',
        COUNT(*)
    FROM UTILS.VW_PRODUCT_USAGE_VALIDATED

    UNION ALL

    SELECT
        'SUPPORT_TICKETS',
        COUNT(*)
    FROM UTILS.VW_SUPPORT_TICKETS_VALIDATED
)

SELECT
    DATASET,
    RECORD_COUNT AS VALIDATION_RECORD_COUNT,

    CASE
        WHEN RECORD_COUNT = 0
            THEN 'EMPTY'

        ELSE 'RECORDS_PRESENT'

    END AS VALIDATION_STATUS

FROM VALIDATION_COUNTS

ORDER BY DATASET;


-- =============================================================================
-- SECTION 10: OPTIONAL VIEW DEFINITION INSPECTION
-- =============================================================================

-- Inspect the final view definitions when investigating
-- timestamp conversions or source configuration.
--
-- The reusable timestamp UDF is not mandatory inside
-- every validation view.
--
-- Revised Silver views may use inline UTC conversion
-- expressions instead.


/*

SELECT GET_DDL(
    'VIEW',
    'UTILS.VW_SUBSCRIPTIONS_VALIDATED'
);

SELECT GET_DDL(
    'VIEW',
    'UTILS.VW_PAYMENTS_VALIDATED'
);

SELECT GET_DDL(
    'VIEW',
    'UTILS.VW_PRODUCT_USAGE_VALIDATED'
);

SELECT GET_DDL(
    'VIEW',
    'UTILS.VW_SUPPORT_TICKETS_VALIDATED'
);

*/


-- =============================================================================
-- SECTION 11: INCREMENTAL VALIDATION READINESS
-- =============================================================================

-- Expected configuration:
--
-- VALIDATION VIEW                 SOURCE TABLE
-- ---------------------------------------------------------------------
-- VW_CUSTOMERS_VALIDATED          STG_CUSTOMERS
-- VW_PLANS_VALIDATED              STG_PLANS
-- VW_SUBSCRIPTIONS_VALIDATED      STG_SUBSCRIPTIONS
-- VW_INVOICES_VALIDATED           STG_INVOICES
-- VW_PAYMENTS_VALIDATED           STG_PAYMENTS
-- VW_PRODUCT_USAGE_VALIDATED      STG_PRODUCT_USAGE
-- VW_SUPPORT_TICKETS_VALIDATED    STG_SUPPORT_TICKETS
--
-- All objects are located in the UTILS schema.
--
-- Readiness conditions:
--
--   1. All seven staging tables exist.
--   2. Staging schemas match their Bronze counterparts.
--   3. Timestamp function diagnostic tests pass.
--   4. All seven validation views reference staging.
--   5. No validation view references its historical
--      Bronze source.
--   6. Validation views can be queried successfully.
--   7. Staging tables are empty when the pipeline is idle.
--
-- After configuration, incremental processing procedures
-- populate staging tables, validate incoming records,
-- update Silver tables, capture rejected records and
-- clear staging within their processing transactions.
--
-- Do not rerun historical Silver initialization scripts
-- after switching validation views to staging.


-- =============================================================================
-- END OF SCRIPT
-- =============================================================================