-- =============================================================================
-- PROJECT     : SaaS Revenue & Customer Intelligence Platform
-- MODULE      : 04 - Incremental Processing
-- FILE        : incremental_customers.sql
--
-- PURPOSE:
--   1. Process incremental customer records from Bronze streams.
--   2. Validate staged records using existing business rules.
--   3. Deduplicate valid records by customer ID.
--   4. Insert or update Silver customer records.
--   5. Capture rejected records in the Audit layer.
--   6. Maintain transactional consistency.
--   7. Demonstrate rollback through controlled failure testing.
--
-- PREREQUISITES:
--   - environment_setup.sql
--   - bronze_ingestion.sql
--   - bronze_streams.sql
--   - silver_customer.sql
--   - incremental_setup.sql
--   - incremental_validation.sql
--
-- DESIGN PRINCIPLES:
--   - Process incremental records rather than full Bronze tables.
--   - Preserve raw values and ingestion metadata.
--   - Reuse centralized validation rules.
--   - Prevent duplicate customer records within each batch.
--   - Use ingestion timestamps for update precedence.
--   - Commit stream consumption and downstream changes together.
--   - Roll back processing changes when an exception occurs.
--
-- EXECUTION NOTES:
--   - Procedure definitions do not consume stream records.
--   - Manual procedure calls are optional and commented out.
--   - Failure testing intentionally raises an exception.
--   - Do not execute failure tests during normal processing.
--   - Do not run concurrent customer processing transactions.
--   - Existing staging records may be intentionally supplied
--     during controlled data recovery operations.
-- =============================================================================


-- =============================================================================
-- SECTION 1: SESSION CONFIGURATION
-- =============================================================================

USE ROLE ACCOUNTADMIN;
USE WAREHOUSE TRANSFORM_WH;
USE DATABASE SAAS_ANALYTICS_DB;
USE SCHEMA UTILS;


-- =============================================================================
-- SECTION 2: VERIFY CUSTOMER PROCESSING DEPENDENCIES
-- =============================================================================

-- The customer stream is created in bronze_streams.sql.
--
-- The transient staging table is created in
-- incremental_setup.sql.
--
-- The customer validation view is redirected to staging
-- by incremental_validation.sql.
--
-- These checks inspect existing objects without replacing
-- infrastructure or consuming stream records.


DESC STREAM BRONZE.STREAM_CUSTOMERS;

DESC TABLE UTILS.STG_CUSTOMERS;

DESC TABLE SILVER.CUSTOMERS;

DESC TABLE AUDIT.REJECTED_CUSTOMERS;


-- Verify the expected incremental validation source.
--
-- Expected result: READY.
--
-- This is a diagnostic check, not an execution guard.

SELECT
    CASE
        WHEN CONTAINS(
            UPPER(
                GET_DDL(
                    'VIEW',
                    'UTILS.VW_CUSTOMERS_VALIDATED'
                )
            ),
            'UTILS.STG_CUSTOMERS'
        )

        AND NOT CONTAINS(
            UPPER(
                GET_DDL(
                    'VIEW',
                    'UTILS.VW_CUSTOMERS_VALIDATED'
                )
            ),
            'BRONZE.RAW_CUSTOMERS'
        )

        THEN 'READY'

        ELSE 'REVIEW_REQUIRED'

    END AS VALIDATION_VIEW_STATUS;


-- =============================================================================
-- SECTION 3: CUSTOMER INCREMENTAL PROCESSING PROCEDURE
-- =============================================================================

-- Processing sequence:
--
--   Bronze Stream
--        |
--        v
--   Transient Staging
--        |
--        v
--   Validation View
--        |
--        +---- Valid records ----> Silver MERGE
--        |
--        +---- Invalid records --> Audit INSERT
--        |
--        v
--   Staging Cleanup
--        |
--        v
--   Transaction Commit
--
-- All processing DML is executed within one transaction.
--
-- If processing fails, the exception handler rolls back
-- the transaction and propagates the original error.
--
-- Stream offsets advance when the consuming DML
-- transaction successfully commits.
--
-- EXECUTE AS CALLER requires the invoking role to have
-- the necessary privileges on all referenced objects.


CREATE OR REPLACE PROCEDURE UTILS.SP_PROCESS_CUSTOMERS()
RETURNS VARCHAR
LANGUAGE SQL
EXECUTE AS CALLER
AS
$$

BEGIN

    BEGIN TRANSACTION;


    -- -------------------------------------------------------------------------
    -- STEP 1: LOAD INCREMENTAL RECORDS INTO STAGING
    -- -------------------------------------------------------------------------
    --
    -- Explicit column mapping avoids dependence on
    -- the physical column order of the source stream.
    --
    -- Stream metadata columns are not copied because
    -- the Bronze stream is append-only.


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
        CUSTOMER_ID,
        CUSTOMER_NAME,
        COUNTRY,
        SIGNUP_DATE,
        SOURCE_FILE,
        FILE_ROW_NUMBER,
        FILE_CHECKSUM,
        FILE_MODIFIED_AT,
        SCAN_TIME

    FROM BRONZE.STREAM_CUSTOMERS;


    -- -------------------------------------------------------------------------
    -- STEP 2: MERGE VALID CUSTOMER RECORDS INTO SILVER
    -- -------------------------------------------------------------------------
    --
    -- Select one valid record per customer ID.
    --
    -- Deduplication precedence:
    --   1. Latest ingestion timestamp.
    --   2. Source filename.
    --   3. Source file row number.
    --
    -- Existing customers are updated when the incoming
    -- ingestion timestamp is at least as recent as the
    -- currently stored ingestion timestamp.
    --
    -- This is an ingestion-time precedence strategy,
    -- not a source-system event-time versioning strategy.
    --
    -- Customer records use current-state (SCD Type 1)
    -- processing rather than historical version tracking.


    MERGE INTO SILVER.CUSTOMERS AS T

    USING
    (
        SELECT
            CUSTOMER_ID,
            CUSTOMER_NAME,
            COUNTRY,
            SIGNUP_DATE,
            SOURCE_FILE,
            SCAN_TIME

        FROM UTILS.VW_CUSTOMERS_VALIDATED

        WHERE VALIDATION_STATUS = 'VALID'

        QUALIFY ROW_NUMBER() OVER
        (
            PARTITION BY CUSTOMER_ID

            ORDER BY
                SCAN_TIME DESC,
                SOURCE_FILE DESC,
                FILE_ROW_NUMBER DESC
        ) = 1

    ) AS S

    ON T.CUSTOMER_ID = S.CUSTOMER_ID


    WHEN MATCHED
        AND S.SCAN_TIME >= T.SCAN_TIME

    THEN UPDATE SET

        T.CUSTOMER_NAME = S.CUSTOMER_NAME,
        T.COUNTRY = S.COUNTRY,
        T.SIGNUP_DATE = S.SIGNUP_DATE,
        T.SOURCE_FILE = S.SOURCE_FILE,
        T.SCAN_TIME = S.SCAN_TIME,
        T.PROCESSED_AT = CURRENT_TIMESTAMP()


    WHEN NOT MATCHED THEN

        INSERT
        (
            CUSTOMER_ID,
            CUSTOMER_NAME,
            COUNTRY,
            SIGNUP_DATE,
            SOURCE_FILE,
            SCAN_TIME,
            PROCESSED_AT
        )

        VALUES
        (
            S.CUSTOMER_ID,
            S.CUSTOMER_NAME,
            S.COUNTRY,
            S.SIGNUP_DATE,
            S.SOURCE_FILE,
            S.SCAN_TIME,
            CURRENT_TIMESTAMP()
        );


    -- -------------------------------------------------------------------------
    -- STEP 3: CAPTURE REJECTED CUSTOMER RECORDS
    -- -------------------------------------------------------------------------
    --
    -- Preserve original source values instead of cleaned
    -- or converted values.
    --
    -- Rejection reasons support investigation and
    -- controlled recovery.
    --
    -- Audit records are retained as processing evidence.


    INSERT INTO AUDIT.REJECTED_CUSTOMERS
    (
        CUSTOMER_ID,
        CUSTOMER_NAME,
        COUNTRY,
        SIGNUP_DATE,
        SOURCE_FILE,
        FILE_ROW_NUMBER,
        SCAN_TIME,
        REJECTION_REASON
    )
    SELECT
        RAW_CUSTOMER_ID,
        RAW_CUSTOMER_NAME,
        RAW_COUNTRY,
        RAW_SIGNUP_DATE,
        SOURCE_FILE,
        FILE_ROW_NUMBER,
        SCAN_TIME,
        VALIDATION_STATUS

    FROM UTILS.VW_CUSTOMERS_VALIDATED

    WHERE VALIDATION_STATUS <> 'VALID';


    -- -------------------------------------------------------------------------
    -- STEP 4: CLEAR PROCESSED STAGING RECORDS
    -- -------------------------------------------------------------------------
    --
    -- Staging cleanup is part of the same transaction.
    --
    -- DELETE is used instead of replacing or dropping
    -- the staging table.
    --
    -- The original source records remain in Bronze.


    DELETE FROM UTILS.STG_CUSTOMERS;


    -- -------------------------------------------------------------------------
    -- STEP 5: COMMIT PROCESSING TRANSACTION
    -- -------------------------------------------------------------------------
    --
    -- Commit:
    --   - Stream consumption.
    --   - Silver inserts and updates.
    --   - Audit rejection records.
    --   - Staging cleanup.


    COMMIT;


    RETURN 'Customer processing completed successfully';


-- -----------------------------------------------------------------------------
-- EXCEPTION HANDLING
-- -----------------------------------------------------------------------------
--
-- Roll back processing changes when an exception occurs.
--
-- Re-raise the original exception so the calling session
-- or automated Task can detect the failure.


EXCEPTION

    WHEN OTHER THEN

        ROLLBACK;

        RAISE;

END;

$$;


-- =============================================================================
-- SECTION 4: OPTIONAL MANUAL CUSTOMER PROCESSING
-- =============================================================================

-- Execute only when:
--   - All processing dependencies are configured.
--   - The customer validation view references staging.
--   - The pipeline is idle.
--   - Pending records are ready for processing.
--
-- This call can consume stream records and modify
-- Silver and Audit tables.
--
-- Normal orchestration is handled by the Task graph.


-- CALL UTILS.SP_PROCESS_CUSTOMERS();


-- =============================================================================
-- SECTION 5: CUSTOMER PROCESSING MONITORING
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 5.1 INSPECT RECORD COUNTS ACROSS PROCESSING LAYERS
-- -----------------------------------------------------------------------------
--
-- Bronze:  All retained source records.
-- Stream:  Pending incremental records.
-- Staging: Records currently committed in staging.
-- Silver:  Current validated customer records.
-- Audit:   Historical rejected processing records.
--
-- These counts are operational diagnostics.
--
-- They are not a strict reconciliation equation because
-- Bronze may contain multiple versions of a customer,
-- while Silver stores only the current record.
--
-- Audit records may also include previously recovered
-- records.


SELECT
    'BRONZE' AS LAYER,
    COUNT(*) AS RECORD_COUNT

FROM BRONZE.RAW_CUSTOMERS

UNION ALL

SELECT
    'STREAM',
    COUNT(*)

FROM BRONZE.STREAM_CUSTOMERS

UNION ALL

SELECT
    'STAGING',
    COUNT(*)

FROM UTILS.STG_CUSTOMERS

UNION ALL

SELECT
    'SILVER',
    COUNT(*)

FROM SILVER.CUSTOMERS

UNION ALL

SELECT
    'AUDIT',
    COUNT(*)

FROM AUDIT.REJECTED_CUSTOMERS;


-- -----------------------------------------------------------------------------
-- 5.2 VERIFY CUSTOMER BUSINESS KEY UNIQUENESS
-- -----------------------------------------------------------------------------
--
-- Expected result: zero rows.
--
-- Snowflake primary key constraints on standard tables
-- are informational rather than enforced.


SELECT
    CUSTOMER_ID,
    COUNT(*) AS RECORD_COUNT

FROM SILVER.CUSTOMERS

GROUP BY CUSTOMER_ID

HAVING COUNT(*) > 1;


-- -----------------------------------------------------------------------------
-- 5.3 VERIFY REQUIRED CUSTOMER ATTRIBUTES
-- -----------------------------------------------------------------------------
--
-- Expected result: zero rows.


SELECT
    CUSTOMER_ID,
    CUSTOMER_NAME,
    COUNTRY,
    SIGNUP_DATE

FROM SILVER.CUSTOMERS

WHERE CUSTOMER_ID IS NULL
   OR CUSTOMER_ID <= 0
   OR NULLIF(TRIM(CUSTOMER_NAME), '') IS NULL
   OR NULLIF(TRIM(COUNTRY), '') IS NULL
   OR SIGNUP_DATE IS NULL
   OR SIGNUP_DATE >
       TO_DATE(
           CONVERT_TIMEZONE(
               'UTC',
               CURRENT_TIMESTAMP()
           )
       );


-- -----------------------------------------------------------------------------
-- 5.4 INSPECT CUSTOMER REJECTION REASONS
-- -----------------------------------------------------------------------------
--
-- Historical rejection records are retained even when
-- the corresponding source records are later recovered.


SELECT
    REJECTION_REASON,
    COUNT(*) AS REJECTED_RECORD_COUNT,
    MIN(REJECTED_AT) AS FIRST_REJECTION_AT,
    MAX(REJECTED_AT) AS LAST_REJECTION_AT

FROM AUDIT.REJECTED_CUSTOMERS

GROUP BY REJECTION_REASON

ORDER BY REJECTED_RECORD_COUNT DESC;


-- -----------------------------------------------------------------------------
-- 5.5 CHECK CUSTOMER PROCESSING READINESS
-- -----------------------------------------------------------------------------
--
-- Non-empty staging requires investigation unless a
-- controlled recovery operation is intentionally staged.


SELECT
    COUNT(*) AS STAGING_RECORD_COUNT,

    CASE
        WHEN COUNT(*) = 0
            THEN 'EMPTY'

        ELSE 'REVIEW_REQUIRED'

    END AS STAGING_STATUS

FROM UTILS.STG_CUSTOMERS;


-- Inspect whether the customer stream may contain changes.

SELECT
    SYSTEM$STREAM_HAS_DATA(
        'SAAS_ANALYTICS_DB.BRONZE.STREAM_CUSTOMERS'
    ) AS STREAM_HAS_DATA;


-- =============================================================================
-- SECTION 6: CONTROLLED TRANSACTION FAILURE TEST
-- =============================================================================

-- PURPOSE:
-- Demonstrate transactional rollback when processing
-- fails after consuming stream records and executing
-- a Silver MERGE.
--
-- TEST SEQUENCE:
--   1. Begin a transaction.
--   2. Load stream records into staging.
--   3. Merge valid customer records into Silver.
--   4. Raise a deliberate exception.
--   5. Roll back the transaction.
--   6. Propagate the exception.
--
-- EXPECTED BEHAVIOR:
--   - The procedure returns an intentional error.
--   - Uncommitted Silver changes are rolled back.
--   - Uncommitted staging inserts are rolled back.
--   - The stream offset does not advance.
--
-- This procedure is a development and testing utility.
-- It is not part of the normal orchestration graph.
--
-- It intentionally does not test failure after the
-- Audit INSERT or staging cleanup.
--
-- Execute only in a controlled testing environment
-- with the normal pipeline stopped.


CREATE OR REPLACE PROCEDURE UTILS.SP_TEST_CUSTOMER_FAILURE()
RETURNS VARCHAR
LANGUAGE SQL
EXECUTE AS CALLER
AS
$$

DECLARE

    TEST_FAILURE EXCEPTION
    (
        -20001,
        'Simulated pipeline failure'
    );


BEGIN

    BEGIN TRANSACTION;


    -- -------------------------------------------------------------------------
    -- STEP 1: LOAD STREAM RECORDS INTO STAGING
    -- -------------------------------------------------------------------------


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
        CUSTOMER_ID,
        CUSTOMER_NAME,
        COUNTRY,
        SIGNUP_DATE,
        SOURCE_FILE,
        FILE_ROW_NUMBER,
        FILE_CHECKSUM,
        FILE_MODIFIED_AT,
        SCAN_TIME

    FROM BRONZE.STREAM_CUSTOMERS;


    -- -------------------------------------------------------------------------
    -- STEP 2: MERGE VALID RECORDS INTO SILVER
    -- -------------------------------------------------------------------------
    --
    -- Mirror the normal customer processing MERGE
    -- before introducing the controlled failure.


    MERGE INTO SILVER.CUSTOMERS AS T

    USING
    (
        SELECT
            CUSTOMER_ID,
            CUSTOMER_NAME,
            COUNTRY,
            SIGNUP_DATE,
            SOURCE_FILE,
            SCAN_TIME

        FROM UTILS.VW_CUSTOMERS_VALIDATED

        WHERE VALIDATION_STATUS = 'VALID'

        QUALIFY ROW_NUMBER() OVER
        (
            PARTITION BY CUSTOMER_ID

            ORDER BY
                SCAN_TIME DESC,
                SOURCE_FILE DESC,
                FILE_ROW_NUMBER DESC
        ) = 1

    ) AS S

    ON T.CUSTOMER_ID = S.CUSTOMER_ID


    WHEN MATCHED
        AND S.SCAN_TIME >= T.SCAN_TIME

    THEN UPDATE SET

        T.CUSTOMER_NAME = S.CUSTOMER_NAME,
        T.COUNTRY = S.COUNTRY,
        T.SIGNUP_DATE = S.SIGNUP_DATE,
        T.SOURCE_FILE = S.SOURCE_FILE,
        T.SCAN_TIME = S.SCAN_TIME,
        T.PROCESSED_AT = CURRENT_TIMESTAMP()


    WHEN NOT MATCHED THEN

        INSERT
        (
            CUSTOMER_ID,
            CUSTOMER_NAME,
            COUNTRY,
            SIGNUP_DATE,
            SOURCE_FILE,
            SCAN_TIME,
            PROCESSED_AT
        )

        VALUES
        (
            S.CUSTOMER_ID,
            S.CUSTOMER_NAME,
            S.COUNTRY,
            S.SIGNUP_DATE,
            S.SOURCE_FILE,
            S.SCAN_TIME,
            CURRENT_TIMESTAMP()
        );


    -- -------------------------------------------------------------------------
    -- STEP 3: DELIBERATELY RAISE A FAILURE
    -- -------------------------------------------------------------------------
    --
    -- No COMMIT is executed.
    --
    -- Control passes directly to the exception handler.


    RAISE TEST_FAILURE;


-- -----------------------------------------------------------------------------
-- STEP 4: ROLLBACK AND PROPAGATE THE FAILURE
-- -----------------------------------------------------------------------------


EXCEPTION

    WHEN OTHER THEN

        ROLLBACK;

        RAISE;

END;

$$;


-- =============================================================================
-- SECTION 7: OPTIONAL FAILURE TEST EXECUTION
-- =============================================================================

-- Execute the following statements individually.
--
-- Preconditions:
--   - Use a controlled testing environment.
--   - Suspend normal pipeline execution.
--   - Ensure staging is empty.
--   - Ensure the stream contains valid pending records.
--   - Capture the affected Silver customer records
--     before executing the failure test.
--
-- A test with no pending records does not demonstrate
-- rollback of actual customer changes.


-- -----------------------------------------------------------------------------
-- 7.1 CAPTURE PRE-FAILURE COUNTS
-- -----------------------------------------------------------------------------

/*

SELECT
    'STREAM' AS LAYER,
    COUNT(*) AS RECORD_COUNT
FROM BRONZE.STREAM_CUSTOMERS

UNION ALL

SELECT
    'STAGING',
    COUNT(*)
FROM UTILS.STG_CUSTOMERS

UNION ALL

SELECT
    'SILVER',
    COUNT(*)
FROM SILVER.CUSTOMERS

UNION ALL

SELECT
    'AUDIT',
    COUNT(*)
FROM AUDIT.REJECTED_CUSTOMERS;

*/


-- -----------------------------------------------------------------------------
-- 7.2 EXECUTE CONTROLLED FAILURE
-- -----------------------------------------------------------------------------
--
-- Expected exception:
--   -20001: Simulated pipeline failure
--
-- An error is the intended outcome of this test.


-- CALL UTILS.SP_TEST_CUSTOMER_FAILURE();


-- -----------------------------------------------------------------------------
-- 7.3 CAPTURE POST-FAILURE COUNTS
-- -----------------------------------------------------------------------------

/*

SELECT
    'STREAM' AS LAYER,
    COUNT(*) AS RECORD_COUNT
FROM BRONZE.STREAM_CUSTOMERS

UNION ALL

SELECT
    'STAGING',
    COUNT(*)
FROM UTILS.STG_CUSTOMERS

UNION ALL

SELECT
    'SILVER',
    COUNT(*)
FROM SILVER.CUSTOMERS

UNION ALL

SELECT
    'AUDIT',
    COUNT(*)
FROM AUDIT.REJECTED_CUSTOMERS;

*/


-- Compare pre-failure and post-failure results.
--
-- Also compare affected Silver customer values because
-- unchanged row counts alone cannot prove that updates
-- were successfully rolled back.
--
-- Expected behavior in an isolated test:
--   - Pending stream records remain available.
--   - Staging returns to its original state.
--   - Silver customer values remain unchanged.
--   - Audit records remain unchanged.


-- -----------------------------------------------------------------------------
-- 7.4 OPTIONAL RECOVERY THROUGH NORMAL PROCESSING
-- -----------------------------------------------------------------------------
--
-- After confirming rollback behavior, the pending
-- records can be processed using the normal procedure.


-- CALL UTILS.SP_PROCESS_CUSTOMERS();


-- =============================================================================
-- SECTION 8: PROCEDURE INVENTORY
-- =============================================================================

SHOW PROCEDURES LIKE 'SP_PROCESS_CUSTOMERS'
IN SCHEMA UTILS;

SHOW PROCEDURES LIKE 'SP_TEST_CUSTOMER_FAILURE'
IN SCHEMA UTILS;


-- =============================================================================
-- END OF SCRIPT
-- =============================================================================