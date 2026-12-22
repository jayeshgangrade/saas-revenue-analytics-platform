-- ============================================================
-- PROJECT: SaaS Revenue & Customer Intelligence Platform
-- MODULE: Standalone Customer Task
--
-- PURPOSE:
--   1. Demonstrate scheduled task execution.
--   2. Demonstrate event-driven processing using Streams.
--   3. Monitor task execution history and failures.
--
-- IMPORTANT:
--   This task was used during initial pipeline development.
--   The complete Task Graph handles normal orchestration.
--
--   Keep this standalone task suspended when the Task Graph
--   is responsible for processing customer records.
-- ============================================================


USE ROLE ACCOUNTADMIN;
USE DATABASE SAAS_ANALYTICS_DB;
USE SCHEMA UTILS;


-- ============================================================
-- SECTION 1: ORIGINAL SCHEDULED TASK
-- ============================================================

-- During initial development, the customer task was scheduled
-- every five minutes.
--
-- SYSTEM$STREAM_HAS_DATA avoided unnecessary processing
-- when no changes were detected in the Bronze customer Stream.
--
-- Retained below for reference and demonstration.

/*

CREATE TASK IF NOT EXISTS UTILS.TASK_PROCESS_CUSTOMERS
    WAREHOUSE = TRANSFORM_WH
    SCHEDULE = '5 MINUTE'
    WHEN SYSTEM$STREAM_HAS_DATA(
        'SAAS_ANALYTICS_DB.BRONZE.STREAM_CUSTOMERS'
    )
AS
    CALL UTILS.SP_PROCESS_CUSTOMERS();

*/


-- ============================================================
-- SECTION 2: EVENT-DRIVEN CUSTOMER TASK
-- ============================================================

-- A triggered task does not require a fixed schedule.
-- Snowflake monitors the Stream condition and initiates
-- processing when changes are detected.
--
-- TRANSFORM_WH is the user-managed processing warehouse.
--
-- New tasks are created in a suspended state.

CREATE TASK IF NOT EXISTS UTILS.TASK_PROCESS_CUSTOMERS
    WAREHOUSE = TRANSFORM_WH
    WHEN SYSTEM$STREAM_HAS_DATA(
        'SAAS_ANALYTICS_DB.BRONZE.STREAM_CUSTOMERS'
    )
AS
    CALL UTILS.SP_PROCESS_CUSTOMERS();


-- ============================================================
-- SECTION 3: MIGRATE AN EXISTING SCHEDULED TASK
-- ============================================================

-- If the original scheduled task already exists, use the
-- following commands to convert it into a triggered task.
--
-- IF NOT EXISTS in Section 2 does not modify existing tasks.
--
-- Execute only when migration is required.

/*

ALTER TASK UTILS.TASK_PROCESS_CUSTOMERS SUSPEND;

ALTER TASK UTILS.TASK_PROCESS_CUSTOMERS UNSET SCHEDULE;

*/


-- ============================================================
-- SECTION 4: VERIFY TASK CONFIGURATION
-- ============================================================

SHOW TASKS LIKE 'TASK_PROCESS_CUSTOMERS'
IN SCHEMA UTILS;

DESCRIBE TASK UTILS.TASK_PROCESS_CUSTOMERS;


-- ============================================================
-- SECTION 5: OPTIONAL STANDALONE TASK ACTIVATION
-- ============================================================

-- Activate only for isolated development or testing.
--
-- Ensure that the main Task Graph is not independently
-- processing the same customer Stream.

-- ALTER TASK UTILS.TASK_PROCESS_CUSTOMERS RESUME;


-- ============================================================
-- SECTION 6: MONITOR TASK EXECUTION HISTORY
-- ============================================================

SELECT
    NAME,
    STATE,
    SCHEDULED_TIME,
    QUERY_START_TIME,
    COMPLETED_TIME,

    DATEDIFF(
        'SECOND',
        QUERY_START_TIME,
        COMPLETED_TIME
    ) AS DURATION_SECONDS,

    ERROR_CODE,
    ERROR_MESSAGE,
    QUERY_ID

FROM TABLE(
    INFORMATION_SCHEMA.TASK_HISTORY(
        TASK_NAME => 'TASK_PROCESS_CUSTOMERS',
        RESULT_LIMIT => 100
    )
)

ORDER BY SCHEDULED_TIME DESC;


-- ============================================================
-- SECTION 7: MONITOR FAILED TASK EXECUTIONS
-- ============================================================

SELECT
    NAME,
    STATE,
    SCHEDULED_TIME,
    ERROR_CODE,
    ERROR_MESSAGE,
    QUERY_ID

FROM TABLE(
    INFORMATION_SCHEMA.TASK_HISTORY(
        TASK_NAME => 'TASK_PROCESS_CUSTOMERS',
        RESULT_LIMIT => 100
    )
)

WHERE STATE = 'FAILED'

ORDER BY SCHEDULED_TIME DESC;


-- ============================================================
-- SECTION 8: SUSPEND STANDALONE TASK
-- ============================================================

-- Prevent independent customer Stream consumption when
-- the centralized Task Graph is used.

ALTER TASK UTILS.TASK_PROCESS_CUSTOMERS SUSPEND;


-- ============================================================
-- SECTION 9: VERIFY FINAL TASK STATE
-- ============================================================

-- Expected state: SUSPENDED.

SHOW TASKS LIKE 'TASK_PROCESS_CUSTOMERS'
IN SCHEMA UTILS;


-- ============================================================
-- END OF STANDALONE CUSTOMER TASK
-- ============================================================