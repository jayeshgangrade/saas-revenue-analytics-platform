-- ============================================================
-- PROJECT: SaaS Revenue & Customer Intelligence Platform
-- MODULE: Incremental Data Processing
--
-- PURPOSE:
--   1. Consume incremental records from Bronze Streams.
--   2. Validate and deduplicate records using staging tables.
--   3. Maintain current-state Silver tables.
--   4. Preserve historical subscription versions.
--   5. Capture rejected records for auditing and recovery.
--   6. Ensure transactional consistency and rollback.
--
-- PREREQUISITES:
--   - Historical Bronze and Silver tables are initialized.
--   - Incremental Streams and staging tables exist.
--   - Validation views reference staging tables.
--   - Timestamp normalization UDF is configured.
--
-- IMPORTANT:
--   Execute procedures through the configured Task Graph
--   during normal incremental processing.
--
--   Manual procedure calls are provided for controlled testing
--   and recovery only.
--
--   Avoid concurrent processing of the same dataset.
-- ============================================================


USE ROLE ACCOUNTADMIN;
USE WAREHOUSE TRANSFORM_WH;
USE DATABASE SAAS_ANALYTICS_DB;
USE SCHEMA UTILS;


-- ============================================================
-- SECTION 1: PLANS INCREMENTAL PROCESSING
-- ============================================================

CREATE OR REPLACE PROCEDURE UTILS.SP_PROCESS_PLANS()
RETURNS VARCHAR
LANGUAGE SQL
EXECUTE AS CALLER
AS
$$
BEGIN

    BEGIN TRANSACTION;


    -- STEP 1: Transfer incremental records into staging.
    -- Stream consumption is committed with the transaction.

    INSERT INTO UTILS.STG_PLANS
    (
        PLAN_ID,
        PLAN_NAME,
        MONTHLY_PRICE,
        CURRENCY,
        MAX_USERS,
        SOURCE_FILE,
        FILE_ROW_NUMBER,
        FILE_CHECKSUM,
        FILE_MODIFIED_AT,
        SCAN_TIME
    )
    SELECT
        PLAN_ID,
        PLAN_NAME,
        MONTHLY_PRICE,
        CURRENCY,
        MAX_USERS,
        SOURCE_FILE,
        FILE_ROW_NUMBER,
        FILE_CHECKSUM,
        FILE_MODIFIED_AT,
        SCAN_TIME
    FROM BRONZE.STREAM_PLANS;


    -- STEP 2: Validate, deduplicate and merge.
    -- Plans do not contain a source UPDATED_AT column.
    -- Therefore, SCAN_TIME determines ingestion freshness.

    MERGE INTO SILVER.PLANS AS T
    USING
    (
        SELECT *
        FROM UTILS.VW_PLANS_VALIDATED
        WHERE VALIDATION_STATUS = 'VALID'

        QUALIFY ROW_NUMBER() OVER
        (
            PARTITION BY PLAN_ID
            ORDER BY
                SCAN_TIME DESC,
                SOURCE_FILE DESC,
                FILE_ROW_NUMBER DESC
        ) = 1
    ) AS S

    ON T.PLAN_ID = S.PLAN_ID

    WHEN MATCHED
        AND S.SCAN_TIME >= T.SCAN_TIME

    THEN UPDATE SET
        T.PLAN_NAME = S.PLAN_NAME,
        T.MONTHLY_PRICE = S.MONTHLY_PRICE,
        T.CURRENCY = S.CURRENCY,
        T.MAX_USERS = S.MAX_USERS,
        T.SOURCE_FILE = S.SOURCE_FILE,
        T.SCAN_TIME = S.SCAN_TIME,
        T.PROCESSED_AT = CURRENT_TIMESTAMP()

    WHEN NOT MATCHED THEN INSERT
    (
        PLAN_ID,
        PLAN_NAME,
        MONTHLY_PRICE,
        CURRENCY,
        MAX_USERS,
        SOURCE_FILE,
        SCAN_TIME,
        PROCESSED_AT
    )
    VALUES
    (
        S.PLAN_ID,
        S.PLAN_NAME,
        S.MONTHLY_PRICE,
        S.CURRENCY,
        S.MAX_USERS,
        S.SOURCE_FILE,
        S.SCAN_TIME,
        CURRENT_TIMESTAMP()
    );


    -- STEP 3: Capture rejected records.

    INSERT INTO AUDIT.REJECTED_PLANS
    (
        PLAN_ID,
        PLAN_NAME,
        MONTHLY_PRICE,
        CURRENCY,
        MAX_USERS,
        SOURCE_FILE,
        FILE_ROW_NUMBER,
        SCAN_TIME,
        REJECTION_REASON
    )
    SELECT
        RAW_PLAN_ID,
        RAW_PLAN_NAME,
        RAW_MONTHLY_PRICE,
        RAW_CURRENCY,
        RAW_MAX_USERS,
        SOURCE_FILE,
        FILE_ROW_NUMBER,
        SCAN_TIME,
        VALIDATION_STATUS
    FROM UTILS.VW_PLANS_VALIDATED
    WHERE VALIDATION_STATUS <> 'VALID';


    -- STEP 4: Clear staging within the transaction.

    DELETE FROM UTILS.STG_PLANS;


    -- STEP 5: Commit all processing operations.

    COMMIT;

    RETURN 'Plans processing completed successfully';


EXCEPTION
    WHEN OTHER THEN
        ROLLBACK;
        RAISE;

END;
$$;


-- ============================================================
-- SECTION 2: SUBSCRIPTION HISTORY INITIALIZATION
-- ============================================================

-- SILVER.SUBSCRIPTIONS:
--   Maintains the latest valid subscription state.
--
-- SILVER.SUBSCRIPTION_VERSIONS:
--   Preserves captured subscription versions for historical
--   analysis and downstream SCD Type 2 modeling.
--
-- Initialize once, after the historical subscription load
-- and before processing incremental subscription updates.
--
-- IF NOT EXISTS prevents replacing an existing history table.
--
-- LIMITATION:
-- The initial snapshot represents the historical source state
-- available at initialization. It does not reconstruct earlier
-- subscription versions that were never provided by the source.


CREATE TABLE IF NOT EXISTS SILVER.SUBSCRIPTION_VERSIONS AS
SELECT *
FROM SILVER.SUBSCRIPTIONS;


-- ============================================================
-- SECTION 3: SUBSCRIPTIONS INCREMENTAL PROCESSING
-- ============================================================

CREATE OR REPLACE PROCEDURE UTILS.SP_PROCESS_SUBSCRIPTIONS()
RETURNS VARCHAR
LANGUAGE SQL
EXECUTE AS CALLER
AS
$$
BEGIN

    BEGIN TRANSACTION;


    -- STEP 1: Transfer incremental records into staging.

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
    FROM BRONZE.STREAM_SUBSCRIPTIONS;


    -- STEP 2: Preserve valid subscription versions.
    --
    -- SUBSCRIPTION_ID + UPDATED_AT identifies a source version
    -- under the project's source-data assumptions.
    --
    -- Older arriving versions may be retained in history
    -- without overwriting the current subscription state.

    MERGE INTO SILVER.SUBSCRIPTION_VERSIONS AS T
    USING
    (
        SELECT *
        FROM UTILS.VW_SUBSCRIPTIONS_VALIDATED
        WHERE VALIDATION_STATUS = 'VALID'

        QUALIFY ROW_NUMBER() OVER
        (
            PARTITION BY SUBSCRIPTION_ID, UPDATED_AT
            ORDER BY
                SCAN_TIME DESC,
                SOURCE_FILE DESC,
                FILE_ROW_NUMBER DESC
        ) = 1
    ) AS S

    ON T.SUBSCRIPTION_ID = S.SUBSCRIPTION_ID
    AND T.UPDATED_AT = S.UPDATED_AT

    WHEN NOT MATCHED THEN INSERT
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
        SCAN_TIME,
        PROCESSED_AT
    )
    VALUES
    (
        S.SUBSCRIPTION_ID,
        S.CUSTOMER_ID,
        S.PLAN_ID,
        S.START_DATE,
        S.CANCELLATION_DATE,
        S.SUBSCRIPTION_STATUS,
        S.MONTHLY_AMOUNT,
        S.CURRENCY,
        S.UPDATED_AT,
        S.SOURCE_FILE,
        S.SCAN_TIME,
        CURRENT_TIMESTAMP()
    );


    -- STEP 3: Maintain current subscription state.
    --
    -- UPDATED_AT determines business freshness.
    -- SCAN_TIME and file metadata resolve incoming duplicates.
    --
    -- Older versions cannot overwrite newer current records.

    MERGE INTO SILVER.SUBSCRIPTIONS AS T
    USING
    (
        SELECT *
        FROM UTILS.VW_SUBSCRIPTIONS_VALIDATED
        WHERE VALIDATION_STATUS = 'VALID'

        QUALIFY ROW_NUMBER() OVER
        (
            PARTITION BY SUBSCRIPTION_ID
            ORDER BY
                UPDATED_AT DESC,
                SCAN_TIME DESC,
                SOURCE_FILE DESC,
                FILE_ROW_NUMBER DESC
        ) = 1
    ) AS S

    ON T.SUBSCRIPTION_ID = S.SUBSCRIPTION_ID

    WHEN MATCHED
        AND S.UPDATED_AT > T.UPDATED_AT

    THEN UPDATE SET
        T.CUSTOMER_ID = S.CUSTOMER_ID,
        T.PLAN_ID = S.PLAN_ID,
        T.START_DATE = S.START_DATE,
        T.CANCELLATION_DATE = S.CANCELLATION_DATE,
        T.SUBSCRIPTION_STATUS = S.SUBSCRIPTION_STATUS,
        T.MONTHLY_AMOUNT = S.MONTHLY_AMOUNT,
        T.CURRENCY = S.CURRENCY,
        T.UPDATED_AT = S.UPDATED_AT,
        T.SOURCE_FILE = S.SOURCE_FILE,
        T.SCAN_TIME = S.SCAN_TIME,
        T.PROCESSED_AT = CURRENT_TIMESTAMP()

    WHEN NOT MATCHED THEN INSERT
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
        SCAN_TIME,
        PROCESSED_AT
    )
    VALUES
    (
        S.SUBSCRIPTION_ID,
        S.CUSTOMER_ID,
        S.PLAN_ID,
        S.START_DATE,
        S.CANCELLATION_DATE,
        S.SUBSCRIPTION_STATUS,
        S.MONTHLY_AMOUNT,
        S.CURRENCY,
        S.UPDATED_AT,
        S.SOURCE_FILE,
        S.SCAN_TIME,
        CURRENT_TIMESTAMP()
    );


    -- STEP 4: Capture rejected records.

    INSERT INTO AUDIT.REJECTED_SUBSCRIPTIONS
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
        SCAN_TIME,
        REJECTION_REASON
    )
    SELECT
        RAW_SUBSCRIPTION_ID,
        RAW_CUSTOMER_ID,
        RAW_PLAN_ID,
        RAW_START_DATE,
        RAW_CANCELLATION_DATE,
        RAW_SUBSCRIPTION_STATUS,
        RAW_MONTHLY_AMOUNT,
        RAW_CURRENCY,
        RAW_UPDATED_AT,
        SOURCE_FILE,
        FILE_ROW_NUMBER,
        SCAN_TIME,
        VALIDATION_STATUS
    FROM UTILS.VW_SUBSCRIPTIONS_VALIDATED
    WHERE VALIDATION_STATUS <> 'VALID';


    -- STEP 5: Clear staging and commit.

    DELETE FROM UTILS.STG_SUBSCRIPTIONS;

    COMMIT;

    RETURN 'Subscriptions processing completed successfully';


EXCEPTION
    WHEN OTHER THEN
        ROLLBACK;
        RAISE;

END;
$$;


-- ============================================================
-- SECTION 4: INVOICES INCREMENTAL PROCESSING
-- ============================================================

CREATE OR REPLACE PROCEDURE UTILS.SP_PROCESS_INVOICES()
RETURNS VARCHAR
LANGUAGE SQL
EXECUTE AS CALLER
AS
$$
BEGIN

    BEGIN TRANSACTION;


    -- STEP 1: Transfer incremental records into staging.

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
    FROM BRONZE.STREAM_INVOICES;


    -- STEP 2: Validate, deduplicate and merge.
    -- Ingestion metadata determines freshness because the
    -- invoice source does not contain UPDATED_AT.

    MERGE INTO SILVER.INVOICES AS T
    USING
    (
        SELECT *
        FROM UTILS.VW_INVOICES_VALIDATED
        WHERE VALIDATION_STATUS = 'VALID'

        QUALIFY ROW_NUMBER() OVER
        (
            PARTITION BY INVOICE_ID
            ORDER BY
                SCAN_TIME DESC,
                SOURCE_FILE DESC,
                FILE_ROW_NUMBER DESC
        ) = 1
    ) AS S

    ON T.INVOICE_ID = S.INVOICE_ID

    WHEN MATCHED
        AND S.SCAN_TIME >= T.SCAN_TIME

    THEN UPDATE SET
        T.SUBSCRIPTION_ID = S.SUBSCRIPTION_ID,
        T.CUSTOMER_ID = S.CUSTOMER_ID,
        T.PLAN_ID = S.PLAN_ID,
        T.INVOICE_DATE = S.INVOICE_DATE,
        T.DUE_DATE = S.DUE_DATE,
        T.INVOICE_AMOUNT = S.INVOICE_AMOUNT,
        T.CURRENCY = S.CURRENCY,
        T.SOURCE_FILE = S.SOURCE_FILE,
        T.SCAN_TIME = S.SCAN_TIME,
        T.PROCESSED_AT = CURRENT_TIMESTAMP()

    WHEN NOT MATCHED THEN INSERT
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
        SCAN_TIME,
        PROCESSED_AT
    )
    VALUES
    (
        S.INVOICE_ID,
        S.SUBSCRIPTION_ID,
        S.CUSTOMER_ID,
        S.PLAN_ID,
        S.INVOICE_DATE,
        S.DUE_DATE,
        S.INVOICE_AMOUNT,
        S.CURRENCY,
        S.SOURCE_FILE,
        S.SCAN_TIME,
        CURRENT_TIMESTAMP()
    );


    -- STEP 3: Capture rejected records.

    INSERT INTO AUDIT.REJECTED_INVOICES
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
        SCAN_TIME,
        REJECTION_REASON
    )
    SELECT
        RAW_INVOICE_ID,
        RAW_SUBSCRIPTION_ID,
        RAW_CUSTOMER_ID,
        RAW_PLAN_ID,
        RAW_INVOICE_DATE,
        RAW_DUE_DATE,
        RAW_INVOICE_AMOUNT,
        RAW_CURRENCY,
        SOURCE_FILE,
        FILE_ROW_NUMBER,
        SCAN_TIME,
        VALIDATION_STATUS
    FROM UTILS.VW_INVOICES_VALIDATED
    WHERE VALIDATION_STATUS <> 'VALID';


    -- STEP 4: Clear staging and commit.

    DELETE FROM UTILS.STG_INVOICES;

    COMMIT;

    RETURN 'Invoices processing completed successfully';


EXCEPTION
    WHEN OTHER THEN
        ROLLBACK;
        RAISE;

END;
$$;


-- ============================================================
-- SECTION 5: PAYMENTS INCREMENTAL PROCESSING
-- ============================================================

CREATE OR REPLACE PROCEDURE UTILS.SP_PROCESS_PAYMENTS()
RETURNS VARCHAR
LANGUAGE SQL
EXECUTE AS CALLER
AS
$$
BEGIN

    BEGIN TRANSACTION;


    -- STEP 1: Transfer incremental JSON records into staging.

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
        RAW_DATA,
        SOURCE_FILE,
        FILE_ROW_NUMBER,
        FILE_CHECKSUM,
        FILE_MODIFIED_AT,
        SCAN_TIME
    FROM BRONZE.STREAM_PAYMENTS;


    -- STEP 2: Validate, deduplicate and merge.
    --
    -- Deduplicate by PAYMENT_ID rather than INVOICE_ID.
    -- Multiple payment attempts may belong to one invoice.
    -- Payment retries are preserved as separate payment IDs.

    MERGE INTO SILVER.PAYMENTS AS T
    USING
    (
        SELECT *
        FROM UTILS.VW_PAYMENTS_VALIDATED
        WHERE VALIDATION_STATUS = 'VALID'

        QUALIFY ROW_NUMBER() OVER
        (
            PARTITION BY PAYMENT_ID
            ORDER BY
                SCAN_TIME DESC,
                SOURCE_FILE DESC,
                FILE_ROW_NUMBER DESC
        ) = 1
    ) AS S

    ON T.PAYMENT_ID = S.PAYMENT_ID

    WHEN MATCHED
        AND S.SCAN_TIME >= T.SCAN_TIME

    THEN UPDATE SET
        T.INVOICE_ID = S.INVOICE_ID,
        T.CUSTOMER_ID = S.CUSTOMER_ID,
        T.PAYMENT_DATE = S.PAYMENT_DATE,
        T.PAYMENT_AMOUNT = S.PAYMENT_AMOUNT,
        T.PAYMENT_STATUS = S.PAYMENT_STATUS,
        T.PAYMENT_METHOD = S.PAYMENT_METHOD,
        T.FAILURE_REASON = S.FAILURE_REASON,
        T.CURRENCY = S.CURRENCY,
        T.SOURCE_FILE = S.SOURCE_FILE,
        T.SCAN_TIME = S.SCAN_TIME,
        T.PROCESSED_AT = CURRENT_TIMESTAMP()

    WHEN NOT MATCHED THEN INSERT
    (
        PAYMENT_ID,
        INVOICE_ID,
        CUSTOMER_ID,
        PAYMENT_DATE,
        PAYMENT_AMOUNT,
        PAYMENT_STATUS,
        PAYMENT_METHOD,
        FAILURE_REASON,
        CURRENCY,
        SOURCE_FILE,
        SCAN_TIME,
        PROCESSED_AT
    )
    VALUES
    (
        S.PAYMENT_ID,
        S.INVOICE_ID,
        S.CUSTOMER_ID,
        S.PAYMENT_DATE,
        S.PAYMENT_AMOUNT,
        S.PAYMENT_STATUS,
        S.PAYMENT_METHOD,
        S.FAILURE_REASON,
        S.CURRENCY,
        S.SOURCE_FILE,
        S.SCAN_TIME,
        CURRENT_TIMESTAMP()
    );


    -- STEP 3: Preserve rejected JSON payloads for investigation.

    INSERT INTO AUDIT.REJECTED_PAYMENTS
    (
        RAW_DATA,
        SOURCE_FILE,
        FILE_ROW_NUMBER,
        SCAN_TIME,
        REJECTION_REASON
    )
    SELECT
        RAW_DATA,
        SOURCE_FILE,
        FILE_ROW_NUMBER,
        SCAN_TIME,
        VALIDATION_STATUS
    FROM UTILS.VW_PAYMENTS_VALIDATED
    WHERE VALIDATION_STATUS <> 'VALID';


    -- STEP 4: Clear staging and commit.

    DELETE FROM UTILS.STG_PAYMENTS;

    COMMIT;

    RETURN 'Payments processing completed successfully';


EXCEPTION
    WHEN OTHER THEN
        ROLLBACK;
        RAISE;

END;
$$;


-- ============================================================
-- SECTION 6: PRODUCT USAGE INCREMENTAL PROCESSING
-- ============================================================

CREATE OR REPLACE PROCEDURE UTILS.SP_PROCESS_PRODUCT_USAGE()
RETURNS VARCHAR
LANGUAGE SQL
EXECUTE AS CALLER
AS
$$
BEGIN

    BEGIN TRANSACTION;


    -- STEP 1: Transfer incremental Parquet records into staging.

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
        RAW_DATA,
        SOURCE_FILE,
        FILE_ROW_NUMBER,
        FILE_CHECKSUM,
        FILE_MODIFIED_AT,
        SCAN_TIME
    FROM BRONZE.STREAM_PRODUCT_USAGE;


    -- STEP 2: Insert new valid usage events.
    --
    -- Product usage events are treated as immutable.
    --
    -- NOT EXISTS prevents inserting event IDs already in Silver.
    -- ROW_NUMBER removes duplicates within the incoming batch.
    -- Existing usage events are not updated.

    INSERT INTO SILVER.PRODUCT_USAGE
    (
        EVENT_ID,
        CUSTOMER_ID,
        SUBSCRIPTION_ID,
        EVENT_TIMESTAMP,
        EVENT_TYPE,
        SESSION_DURATION_SECONDS,
        DEVICE_TYPE,
        SOURCE_FILE,
        SCAN_TIME,
        PROCESSED_AT
    )
    SELECT
        S.EVENT_ID,
        S.CUSTOMER_ID,
        S.SUBSCRIPTION_ID,
        S.EVENT_TIMESTAMP,
        S.EVENT_TYPE,
        S.SESSION_DURATION_SECONDS,
        S.DEVICE_TYPE,
        S.SOURCE_FILE,
        S.SCAN_TIME,
        CURRENT_TIMESTAMP()

    FROM UTILS.VW_PRODUCT_USAGE_VALIDATED AS S

    WHERE S.VALIDATION_STATUS = 'VALID'

    AND NOT EXISTS
    (
        SELECT 1
        FROM SILVER.PRODUCT_USAGE AS T
        WHERE T.EVENT_ID = S.EVENT_ID
    )

    QUALIFY ROW_NUMBER() OVER
    (
        PARTITION BY S.EVENT_ID
        ORDER BY
            S.SCAN_TIME DESC,
            S.SOURCE_FILE DESC,
            S.FILE_ROW_NUMBER DESC
    ) = 1;


    -- STEP 3: Capture rejected records.

    INSERT INTO AUDIT.REJECTED_PRODUCT_USAGE
    (
        RAW_DATA,
        SOURCE_FILE,
        FILE_ROW_NUMBER,
        SCAN_TIME,
        REJECTION_REASON
    )
    SELECT
        RAW_DATA,
        SOURCE_FILE,
        FILE_ROW_NUMBER,
        SCAN_TIME,
        VALIDATION_STATUS
    FROM UTILS.VW_PRODUCT_USAGE_VALIDATED
    WHERE VALIDATION_STATUS <> 'VALID';


    -- STEP 4: Clear staging and commit.

    DELETE FROM UTILS.STG_PRODUCT_USAGE;

    COMMIT;

    RETURN 'Product usage processing completed successfully';


EXCEPTION
    WHEN OTHER THEN
        ROLLBACK;
        RAISE;

END;
$$;


-- ============================================================
-- SECTION 7: SUPPORT TICKETS INCREMENTAL PROCESSING
-- ============================================================

CREATE OR REPLACE PROCEDURE UTILS.SP_PROCESS_SUPPORT_TICKETS()
RETURNS VARCHAR
LANGUAGE SQL
EXECUTE AS CALLER
AS
$$
BEGIN

    BEGIN TRANSACTION;


    -- STEP 1: Transfer incremental JSON records into staging.

    INSERT INTO UTILS.STG_SUPPORT_TICKETS
    (
        RAW_DATA,
        SOURCE_FILE,
        FILE_ROW_NUMBER,
        FILE_CHECKSUM,
        FILE_MODIFIED_AT,
        SCAN_TIME
    )
    SELECT
        RAW_DATA,
        SOURCE_FILE,
        FILE_ROW_NUMBER,
        FILE_CHECKSUM,
        FILE_MODIFIED_AT,
        SCAN_TIME
    FROM BRONZE.STREAM_SUPPORT_TICKETS;


    -- STEP 2: Validate, deduplicate and merge.
    --
    -- Prioritize resolved tickets over unresolved versions.
    -- Prefer newer resolution timestamps.
    -- Use ingestion metadata when resolution timestamps match.
    --
    -- The synthetic source does not model ticket reopening.

    MERGE INTO SILVER.SUPPORT_TICKETS AS T
    USING
    (
        SELECT *
        FROM UTILS.VW_SUPPORT_TICKETS_VALIDATED
        WHERE VALIDATION_STATUS = 'VALID'

        QUALIFY ROW_NUMBER() OVER
        (
            PARTITION BY TICKET_ID
            ORDER BY
                RESOLVED_AT DESC NULLS LAST,
                SCAN_TIME DESC,
                SOURCE_FILE DESC,
                FILE_ROW_NUMBER DESC
        ) = 1
    ) AS S

    ON T.TICKET_ID = S.TICKET_ID

    WHEN MATCHED AND
    (
        (
            T.RESOLVED_AT IS NULL
            AND S.RESOLVED_AT IS NOT NULL
        )

        OR

        (
            S.RESOLVED_AT > T.RESOLVED_AT
        )

        OR

        (
            S.RESOLVED_AT IS NOT DISTINCT FROM T.RESOLVED_AT
            AND S.SCAN_TIME >= T.SCAN_TIME
        )
    )

    THEN UPDATE SET
        T.CUSTOMER_ID = S.CUSTOMER_ID,
        T.CATEGORY = S.CATEGORY,
        T.PRIORITY = S.PRIORITY,
        T.TICKET_STATUS = S.TICKET_STATUS,
        T.CREATED_AT = S.CREATED_AT,
        T.RESOLVED_AT = S.RESOLVED_AT,
        T.SATISFACTION_SCORE = S.SATISFACTION_SCORE,
        T.SOURCE_FILE = S.SOURCE_FILE,
        T.SCAN_TIME = S.SCAN_TIME,
        T.PROCESSED_AT = CURRENT_TIMESTAMP()

    WHEN NOT MATCHED THEN INSERT
    (
        TICKET_ID,
        CUSTOMER_ID,
        CATEGORY,
        PRIORITY,
        TICKET_STATUS,
        CREATED_AT,
        RESOLVED_AT,
        SATISFACTION_SCORE,
        SOURCE_FILE,
        SCAN_TIME,
        PROCESSED_AT
    )
    VALUES
    (
        S.TICKET_ID,
        S.CUSTOMER_ID,
        S.CATEGORY,
        S.PRIORITY,
        S.TICKET_STATUS,
        S.CREATED_AT,
        S.RESOLVED_AT,
        S.SATISFACTION_SCORE,
        S.SOURCE_FILE,
        S.SCAN_TIME,
        CURRENT_TIMESTAMP()
    );


    -- STEP 3: Capture rejected records.

    INSERT INTO AUDIT.REJECTED_SUPPORT_TICKETS
    (
        RAW_DATA,
        SOURCE_FILE,
        FILE_ROW_NUMBER,
        SCAN_TIME,
        REJECTION_REASON
    )
    SELECT
        RAW_DATA,
        SOURCE_FILE,
        FILE_ROW_NUMBER,
        SCAN_TIME,
        VALIDATION_STATUS
    FROM UTILS.VW_SUPPORT_TICKETS_VALIDATED
    WHERE VALIDATION_STATUS <> 'VALID';


    -- STEP 4: Clear staging and commit.

    DELETE FROM UTILS.STG_SUPPORT_TICKETS;

    COMMIT;

    RETURN 'Support tickets processing completed successfully';


EXCEPTION
    WHEN OTHER THEN
        ROLLBACK;
        RAISE;

END;
$$;


-- ============================================================
-- SECTION 8: OPTIONAL MANUAL PROCEDURE EXECUTION
-- ============================================================

-- Normal processing is handled by the Task Graph.
--
-- Uncomment individual calls only for controlled testing
-- or rejected-record recovery.
--
-- Observe parent-child processing dependencies.
-- Do not execute these calls concurrently with the Task Graph.

-- CALL UTILS.SP_PROCESS_CUSTOMERS();
-- CALL UTILS.SP_PROCESS_PLANS();
-- CALL UTILS.SP_PROCESS_SUBSCRIPTIONS();
-- CALL UTILS.SP_PROCESS_INVOICES();
-- CALL UTILS.SP_PROCESS_PAYMENTS();
-- CALL UTILS.SP_PROCESS_PRODUCT_USAGE();
-- CALL UTILS.SP_PROCESS_SUPPORT_TICKETS();


-- ============================================================
-- SECTION 9: PROCEDURE INVENTORY
-- ============================================================

SHOW PROCEDURES LIKE 'SP_PROCESS_%' IN SCHEMA UTILS;


-- ============================================================
-- SECTION 10: PROCESSING STATE VALIDATION
-- ============================================================

-- Compare record counts across all processing layers.
--
-- After successful processing, staging tables should be empty.
-- Streams should contain no pending records if the pipeline
-- has completed and no additional data has arrived.
--
-- Bronze, Silver and Audit counts are not necessarily equal
-- because Bronze may contain duplicates and older versions.


SELECT
    'CUSTOMERS' AS DATASET,
    (SELECT COUNT(*) FROM BRONZE.RAW_CUSTOMERS) AS BRONZE_COUNT,
    (SELECT COUNT(*) FROM BRONZE.STREAM_CUSTOMERS) AS STREAM_COUNT,
    (SELECT COUNT(*) FROM UTILS.STG_CUSTOMERS) AS STAGING_COUNT,
    (SELECT COUNT(*) FROM SILVER.CUSTOMERS) AS SILVER_COUNT,
    (SELECT COUNT(*) FROM AUDIT.REJECTED_CUSTOMERS) AS AUDIT_COUNT

UNION ALL

SELECT
    'PLANS',
    (SELECT COUNT(*) FROM BRONZE.RAW_PLANS),
    (SELECT COUNT(*) FROM BRONZE.STREAM_PLANS),
    (SELECT COUNT(*) FROM UTILS.STG_PLANS),
    (SELECT COUNT(*) FROM SILVER.PLANS),
    (SELECT COUNT(*) FROM AUDIT.REJECTED_PLANS)

UNION ALL

SELECT
    'SUBSCRIPTIONS',
    (SELECT COUNT(*) FROM BRONZE.RAW_SUBSCRIPTIONS),
    (SELECT COUNT(*) FROM BRONZE.STREAM_SUBSCRIPTIONS),
    (SELECT COUNT(*) FROM UTILS.STG_SUBSCRIPTIONS),
    (SELECT COUNT(*) FROM SILVER.SUBSCRIPTIONS),
    (SELECT COUNT(*) FROM AUDIT.REJECTED_SUBSCRIPTIONS)

UNION ALL

SELECT
    'INVOICES',
    (SELECT COUNT(*) FROM BRONZE.RAW_INVOICES),
    (SELECT COUNT(*) FROM BRONZE.STREAM_INVOICES),
    (SELECT COUNT(*) FROM UTILS.STG_INVOICES),
    (SELECT COUNT(*) FROM SILVER.INVOICES),
    (SELECT COUNT(*) FROM AUDIT.REJECTED_INVOICES)

UNION ALL

SELECT
    'PAYMENTS',
    (SELECT COUNT(*) FROM BRONZE.RAW_PAYMENTS),
    (SELECT COUNT(*) FROM BRONZE.STREAM_PAYMENTS),
    (SELECT COUNT(*) FROM UTILS.STG_PAYMENTS),
    (SELECT COUNT(*) FROM SILVER.PAYMENTS),
    (SELECT COUNT(*) FROM AUDIT.REJECTED_PAYMENTS)

UNION ALL

SELECT
    'PRODUCT_USAGE',
    (SELECT COUNT(*) FROM BRONZE.RAW_PRODUCT_USAGE),
    (SELECT COUNT(*) FROM BRONZE.STREAM_PRODUCT_USAGE),
    (SELECT COUNT(*) FROM UTILS.STG_PRODUCT_USAGE),
    (SELECT COUNT(*) FROM SILVER.PRODUCT_USAGE),
    (SELECT COUNT(*) FROM AUDIT.REJECTED_PRODUCT_USAGE)

UNION ALL

SELECT
    'SUPPORT_TICKETS',
    (SELECT COUNT(*) FROM BRONZE.RAW_SUPPORT_TICKETS),
    (SELECT COUNT(*) FROM BRONZE.STREAM_SUPPORT_TICKETS),
    (SELECT COUNT(*) FROM UTILS.STG_SUPPORT_TICKETS),
    (SELECT COUNT(*) FROM SILVER.SUPPORT_TICKETS),
    (SELECT COUNT(*) FROM AUDIT.REJECTED_SUPPORT_TICKETS);


-- ============================================================
-- SECTION 11: SILVER BUSINESS KEY UNIQUENESS
-- ============================================================

-- Expected result:
-- All duplicate and NULL business key counts should be zero.

SELECT
    'CUSTOMERS' AS DATASET,
    COUNT(*) AS TOTAL_RECORDS,
    COUNT(DISTINCT CUSTOMER_ID) AS UNIQUE_IDS,
    COUNT(CUSTOMER_ID) - COUNT(DISTINCT CUSTOMER_ID)
        AS DUPLICATE_COUNT,
    COUNT(*) - COUNT(CUSTOMER_ID) AS NULL_KEY_COUNT
FROM SILVER.CUSTOMERS

UNION ALL

SELECT
    'PLANS',
    COUNT(*),
    COUNT(DISTINCT PLAN_ID),
    COUNT(PLAN_ID) - COUNT(DISTINCT PLAN_ID),
    COUNT(*) - COUNT(PLAN_ID)
FROM SILVER.PLANS

UNION ALL

SELECT
    'SUBSCRIPTIONS',
    COUNT(*),
    COUNT(DISTINCT SUBSCRIPTION_ID),
    COUNT(SUBSCRIPTION_ID) - COUNT(DISTINCT SUBSCRIPTION_ID),
    COUNT(*) - COUNT(SUBSCRIPTION_ID)
FROM SILVER.SUBSCRIPTIONS

UNION ALL

SELECT
    'INVOICES',
    COUNT(*),
    COUNT(DISTINCT INVOICE_ID),
    COUNT(INVOICE_ID) - COUNT(DISTINCT INVOICE_ID),
    COUNT(*) - COUNT(INVOICE_ID)
FROM SILVER.INVOICES

UNION ALL

SELECT
    'PAYMENTS',
    COUNT(*),
    COUNT(DISTINCT PAYMENT_ID),
    COUNT(PAYMENT_ID) - COUNT(DISTINCT PAYMENT_ID),
    COUNT(*) - COUNT(PAYMENT_ID)
FROM SILVER.PAYMENTS

UNION ALL

SELECT
    'PRODUCT_USAGE',
    COUNT(*),
    COUNT(DISTINCT EVENT_ID),
    COUNT(EVENT_ID) - COUNT(DISTINCT EVENT_ID),
    COUNT(*) - COUNT(EVENT_ID)
FROM SILVER.PRODUCT_USAGE

UNION ALL

SELECT
    'SUPPORT_TICKETS',
    COUNT(*),
    COUNT(DISTINCT TICKET_ID),
    COUNT(TICKET_ID) - COUNT(DISTINCT TICKET_ID),
    COUNT(*) - COUNT(TICKET_ID)
FROM SILVER.SUPPORT_TICKETS;


-- ============================================================
-- SECTION 12: SUBSCRIPTION HISTORY VALIDATION
-- ============================================================

-- 12.1 Compare current and historical subscription counts.

SELECT
    'CURRENT_SUBSCRIPTIONS' AS DATASET,
    COUNT(*) AS TOTAL_RECORDS,
    COUNT(DISTINCT SUBSCRIPTION_ID) AS UNIQUE_SUBSCRIPTIONS
FROM SILVER.SUBSCRIPTIONS

UNION ALL

SELECT
    'SUBSCRIPTION_VERSIONS',
    COUNT(*),
    COUNT(DISTINCT SUBSCRIPTION_ID)
FROM SILVER.SUBSCRIPTION_VERSIONS;


-- 12.2 Identify duplicate or missing version keys.
-- Expected result: Zero rows.

SELECT
    SUBSCRIPTION_ID,
    UPDATED_AT,
    COUNT(*) AS VERSION_COUNT
FROM SILVER.SUBSCRIPTION_VERSIONS
GROUP BY
    SUBSCRIPTION_ID,
    UPDATED_AT
HAVING COUNT(*) > 1
    OR SUBSCRIPTION_ID IS NULL
    OR UPDATED_AT IS NULL;


-- 12.3 Verify that the latest captured historical version
-- matches the current subscription state.
--
-- Expected result: Zero rows.

WITH LATEST_VERSION AS
(
    SELECT *
    FROM SILVER.SUBSCRIPTION_VERSIONS

    QUALIFY ROW_NUMBER() OVER
    (
        PARTITION BY SUBSCRIPTION_ID
        ORDER BY
            UPDATED_AT DESC,
            SCAN_TIME DESC
    ) = 1
)

SELECT
    COALESCE(T.SUBSCRIPTION_ID, S.SUBSCRIPTION_ID)
        AS SUBSCRIPTION_ID,

    T.PLAN_ID AS CURRENT_PLAN,
    S.PLAN_ID AS HISTORY_PLAN,

    T.MONTHLY_AMOUNT AS CURRENT_AMOUNT,
    S.MONTHLY_AMOUNT AS HISTORY_AMOUNT,

    T.SUBSCRIPTION_STATUS AS CURRENT_STATUS,
    S.SUBSCRIPTION_STATUS AS HISTORY_STATUS,

    T.UPDATED_AT AS CURRENT_UPDATED_AT,
    S.UPDATED_AT AS HISTORY_UPDATED_AT

FROM SILVER.SUBSCRIPTIONS T

FULL OUTER JOIN LATEST_VERSION S
    ON T.SUBSCRIPTION_ID = S.SUBSCRIPTION_ID

WHERE T.SUBSCRIPTION_ID IS NULL
   OR S.SUBSCRIPTION_ID IS NULL
   OR T.CUSTOMER_ID IS DISTINCT FROM S.CUSTOMER_ID
   OR T.PLAN_ID IS DISTINCT FROM S.PLAN_ID
   OR T.START_DATE IS DISTINCT FROM S.START_DATE
   OR T.CANCELLATION_DATE IS DISTINCT FROM S.CANCELLATION_DATE
   OR T.SUBSCRIPTION_STATUS IS DISTINCT FROM S.SUBSCRIPTION_STATUS
   OR T.MONTHLY_AMOUNT IS DISTINCT FROM S.MONTHLY_AMOUNT
   OR T.CURRENCY IS DISTINCT FROM S.CURRENCY
   OR T.UPDATED_AT IS DISTINCT FROM S.UPDATED_AT;


-- ============================================================
-- SECTION 13: PAYMENT CONSISTENCY VALIDATION
-- ============================================================

-- Identify invalid payment relationships or business states.
-- Expected result: Zero rows.

SELECT
    P.PAYMENT_ID,
    P.INVOICE_ID,
    P.CUSTOMER_ID,
    P.PAYMENT_STATUS,
    P.PAYMENT_AMOUNT,
    P.FAILURE_REASON,
    P.CURRENCY

FROM SILVER.PAYMENTS P

LEFT JOIN SILVER.INVOICES I
    ON P.INVOICE_ID = I.INVOICE_ID

WHERE I.INVOICE_ID IS NULL
   OR P.CUSTOMER_ID IS DISTINCT FROM I.CUSTOMER_ID
   OR P.CURRENCY IS DISTINCT FROM I.CURRENCY
   OR P.PAYMENT_DATE < I.INVOICE_DATE
   OR P.PAYMENT_AMOUNT < 0
   OR P.PAYMENT_STATUS NOT IN ('SUCCESS', 'FAILED')
   OR (
        P.PAYMENT_STATUS = 'SUCCESS'
        AND P.FAILURE_REASON IS NOT NULL
   )
   OR (
        P.PAYMENT_STATUS = 'FAILED'
        AND (
            NULLIF(TRIM(P.FAILURE_REASON), '') IS NULL
            OR LOWER(TRIM(P.FAILURE_REASON)) = 'null'
        )
   );


-- ============================================================
-- SECTION 14: PRODUCT USAGE CONSISTENCY VALIDATION
-- ============================================================

-- Verify customer and subscription relationships.
-- Expected result: Zero rows.

SELECT
    U.EVENT_ID,
    U.CUSTOMER_ID,
    U.SUBSCRIPTION_ID,
    U.EVENT_TIMESTAMP,
    U.SESSION_DURATION_SECONDS

FROM SILVER.PRODUCT_USAGE U

LEFT JOIN SILVER.CUSTOMERS C
    ON U.CUSTOMER_ID = C.CUSTOMER_ID

LEFT JOIN SILVER.SUBSCRIPTIONS S
    ON U.SUBSCRIPTION_ID = S.SUBSCRIPTION_ID

WHERE C.CUSTOMER_ID IS NULL
   OR S.SUBSCRIPTION_ID IS NULL
   OR U.CUSTOMER_ID IS DISTINCT FROM S.CUSTOMER_ID
   OR U.SESSION_DURATION_SECONDS < 0;


-- ============================================================
-- SECTION 15: SUPPORT TICKET LIFECYCLE VALIDATION
-- ============================================================

-- Identify invalid resolution and satisfaction states.
-- Expected result: Zero rows.

SELECT
    TICKET_ID,
    CUSTOMER_ID,
    TICKET_STATUS,
    CREATED_AT,
    RESOLVED_AT,
    SATISFACTION_SCORE

FROM SILVER.SUPPORT_TICKETS

WHERE TICKET_STATUS NOT IN ('OPEN', 'IN_PROGRESS', 'RESOLVED')

   OR (
        TICKET_STATUS = 'RESOLVED'
        AND RESOLVED_AT IS NULL
   )

   OR (
        TICKET_STATUS IN ('OPEN', 'IN_PROGRESS')
        AND RESOLVED_AT IS NOT NULL
   )

   OR RESOLVED_AT < CREATED_AT

   OR (
        SATISFACTION_SCORE IS NOT NULL
        AND SATISFACTION_SCORE NOT BETWEEN 1 AND 5
   )

   OR (
        TICKET_STATUS IN ('OPEN', 'IN_PROGRESS')
        AND SATISFACTION_SCORE IS NOT NULL
   );


-- ============================================================
-- SECTION 16: PROCESSING ASSUMPTIONS AND LIMITATIONS
-- ============================================================

-- 1. TRANSACTIONAL CONSISTENCY
--
--    Each procedure manages its own transaction.
--    Stream consumption, Silver changes, rejected records
--    and staging cleanup are committed together.
--
--    Transactional consistency applies to an individual
--    procedure, not the entire multi-task pipeline.


-- 2. DATA FRESHNESS
--
--    Subscriptions use source UPDATED_AT timestamps.
--    Plans, invoices and payments use ingestion SCAN_TIME
--    because their source records lack update timestamps.
--
--    Ingestion order is not necessarily business event order.


-- 3. SUBSCRIPTION HISTORY
--
--    SUBSCRIPTION_ID + UPDATED_AT is assumed to uniquely
--    identify a source subscription version.
--
--    Conflicting source records with identical version keys
--    are not treated as separate historical versions.
--
--    Historical coverage is limited to available source states
--    and subsequently captured changes.


-- 4. IMMUTABLE PRODUCT EVENTS
--
--    Product usage follows an insert-only processing strategy.
--    Corrections to existing event IDs are not applied.


-- 5. SUPPORT TICKET LIFECYCLE
--
--    The source models forward ticket progression.
--    Resolved tickets are not reopened by this implementation.


-- 6. REJECTED RECORD RECOVERY
--
--    Invalid records are retained in the Audit schema.
--    Original source values and ingestion metadata are
--    preserved to support investigation and recovery.
--
--    Controlled recovery may populate staging tables manually
--    before invoking the corresponding procedure.
--
--    Recovery is handled separately from normal orchestration.


-- 7. CONCURRENT EXECUTION
--
--    Avoid multiple concurrent executions of the same
--    procedure because staging tables are shared objects.
--
--    Follow Task Graph dependencies to ensure required
--    parent records are available before child validation.


-- ============================================================
-- END OF INCREMENTAL DATA PROCESSING
-- ============================================================