-- ============================================================
-- PROJECT: SaaS Revenue & Customer Intelligence Platform
-- MODULE: Task Graph Orchestration
--
-- PURPOSE:
--   1. Coordinate incremental processing across seven datasets.
--   2. Enforce parent-child business dependencies.
--   3. Allow independent processing branches.
--   4. Monitor task execution and failures.
--
-- PREREQUISITES:
--   - Bronze Streams and staging tables are initialized.
--   - Silver tables and validation views exist.
--   - All seven incremental processing procedures exist.
--   - Historical subscription versions are initialized.
--
-- EXECUTION MODEL:
--   Manually initiated Task Graph after Bronze ingestion.
--   All child tasks use the TRANSFORM_WH warehouse.
--
-- IMPORTANT:
--   The standalone customer task must remain suspended.
--   Do not initiate processing while another graph run or
--   controlled recovery operation is still executing.
-- ============================================================


USE ROLE ACCOUNTADMIN;
USE DATABASE SAAS_ANALYTICS_DB;
USE SCHEMA UTILS;
USE WAREHOUSE TRANSFORM_WH;


-- ============================================================
-- SECTION 1: SUSPEND STANDALONE CUSTOMER TASK
-- ============================================================

-- Customer processing will now be controlled by the Task Graph.
-- Suspend the standalone task to prevent concurrent consumption
-- of the customer Stream.

ALTER TASK IF EXISTS UTILS.TASK_PROCESS_CUSTOMERS SUSPEND;


-- Verify the standalone task state.

SHOW TASKS LIKE 'TASK_PROCESS_CUSTOMERS'
IN SCHEMA UTILS;


-- ============================================================
-- SECTION 2: CHECK FOR ACTIVE STANDALONE EXECUTIONS
-- ============================================================

-- Suspending a task does not cancel an execution
-- that is already in progress.
--
-- Expected result: Zero rows.
-- Wait for any active execution to complete before proceeding.

SELECT
    NAME,
    STATE,
    QUERY_START_TIME,
    COMPLETED_TIME

FROM TABLE(
    INFORMATION_SCHEMA.TASK_HISTORY(
        TASK_NAME => 'TASK_PROCESS_CUSTOMERS',
        RESULT_LIMIT => 100
    )
)

WHERE STATE = 'EXECUTING';


-- ============================================================
-- SECTION 3: CREATE ROOT TASK
-- ============================================================

-- The root task acts as the entry point for the pipeline.
--
-- No SCHEDULE or WHEN condition is configured.
-- The graph is manually initiated after Bronze ingestion.
--
-- The root task does not perform data transformations.

CREATE TASK IF NOT EXISTS UTILS.TASK_SAAS_PIPELINE_ROOT
    WAREHOUSE = TRANSFORM_WH
AS
    SELECT 'SaaS incremental pipeline started';


-- Keep the root task suspended for manual execution.

ALTER TASK UTILS.TASK_SAAS_PIPELINE_ROOT SUSPEND;


-- Verify root task configuration.

SHOW TASKS LIKE 'TASK_SAAS_PIPELINE_ROOT'
IN SCHEMA UTILS;


-- ============================================================
-- SECTION 4: CREATE CHILD TASKS
-- ============================================================

-- Dependencies are configured using the AFTER keyword.
--
-- Child tasks execute according to their predecessor
-- relationships rather than a fixed sequential schedule.
--
-- Independent branches are eligible to execute in parallel.


-- ============================================================
-- LEVEL 1: CUSTOMERS AND PLANS
-- ============================================================

-- Customers and Plans have no dependencies on each other.
-- Both can execute independently after the root task.


CREATE TASK IF NOT EXISTS UTILS.TASK_SAAS_CUSTOMERS
    WAREHOUSE = TRANSFORM_WH
    AFTER UTILS.TASK_SAAS_PIPELINE_ROOT
AS
    CALL UTILS.SP_PROCESS_CUSTOMERS();


CREATE TASK IF NOT EXISTS UTILS.TASK_SAAS_PLANS
    WAREHOUSE = TRANSFORM_WH
    AFTER UTILS.TASK_SAAS_PIPELINE_ROOT
AS
    CALL UTILS.SP_PROCESS_PLANS();


-- ============================================================
-- LEVEL 2: SUBSCRIPTIONS AND SUPPORT TICKETS
-- ============================================================

-- Subscriptions requires valid customer and plan records.

CREATE TASK IF NOT EXISTS UTILS.TASK_SAAS_SUBSCRIPTIONS
    WAREHOUSE = TRANSFORM_WH
    AFTER UTILS.TASK_SAAS_CUSTOMERS,
          UTILS.TASK_SAAS_PLANS
AS
    CALL UTILS.SP_PROCESS_SUBSCRIPTIONS();


-- Support Tickets only requires valid customer records.

CREATE TASK IF NOT EXISTS UTILS.TASK_SAAS_SUPPORT_TICKETS
    WAREHOUSE = TRANSFORM_WH
    AFTER UTILS.TASK_SAAS_CUSTOMERS
AS
    CALL UTILS.SP_PROCESS_SUPPORT_TICKETS();


-- ============================================================
-- LEVEL 3: INVOICES AND PRODUCT USAGE
-- ============================================================

-- Invoices requires valid subscription, customer and plan
-- records. Customer and plan dependencies are inherited
-- through the subscription task.

CREATE TASK IF NOT EXISTS UTILS.TASK_SAAS_INVOICES
    WAREHOUSE = TRANSFORM_WH
    AFTER UTILS.TASK_SAAS_SUBSCRIPTIONS
AS
    CALL UTILS.SP_PROCESS_INVOICES();


-- Product Usage requires valid customer and subscription
-- records.

CREATE TASK IF NOT EXISTS UTILS.TASK_SAAS_PRODUCT_USAGE
    WAREHOUSE = TRANSFORM_WH
    AFTER UTILS.TASK_SAAS_SUBSCRIPTIONS
AS
    CALL UTILS.SP_PROCESS_PRODUCT_USAGE();


-- ============================================================
-- LEVEL 4: PAYMENTS
-- ============================================================

-- Payments requires valid invoice and customer records.
-- The customer dependency is inherited through the earlier
-- subscription and invoice tasks.

CREATE TASK IF NOT EXISTS UTILS.TASK_SAAS_PAYMENTS
    WAREHOUSE = TRANSFORM_WH
    AFTER UTILS.TASK_SAAS_INVOICES
AS
    CALL UTILS.SP_PROCESS_PAYMENTS();


-- ============================================================
-- SECTION 5: VERIFY TASK GRAPH STRUCTURE
-- ============================================================

-- Expected configuration:
-- One root task and seven child tasks.

SHOW TASKS LIKE 'TASK_SAAS_%'
IN SCHEMA UTILS;


-- Retrieve the complete dependency structure.

SELECT *
FROM TABLE(
    INFORMATION_SCHEMA.TASK_DEPENDENTS(
        TASK_NAME =>
            'SAAS_ANALYTICS_DB.UTILS.TASK_SAAS_PIPELINE_ROOT',
        RECURSIVE => TRUE
    )
);


-- ============================================================
-- SECTION 6: ENABLE CHILD TASKS
-- ============================================================

-- Enable all seven processing tasks.
--
-- All required children must be enabled before manual
-- graph execution.
--
-- A suspended child task may be skipped, which could
-- compromise the intended dependency processing sequence.
--
-- Keep the root task suspended.


ALTER TASK UTILS.TASK_SAAS_CUSTOMERS RESUME;

ALTER TASK UTILS.TASK_SAAS_PLANS RESUME;

ALTER TASK UTILS.TASK_SAAS_SUBSCRIPTIONS RESUME;

ALTER TASK UTILS.TASK_SAAS_SUPPORT_TICKETS RESUME;

ALTER TASK UTILS.TASK_SAAS_INVOICES RESUME;

ALTER TASK UTILS.TASK_SAAS_PRODUCT_USAGE RESUME;

ALTER TASK UTILS.TASK_SAAS_PAYMENTS RESUME;


-- Verify the final task states.
--
-- Expected:
--   Root task: SUSPENDED
--   Seven child tasks: STARTED

SHOW TASKS LIKE 'TASK_SAAS_%'
IN SCHEMA UTILS;


-- ============================================================
-- SECTION 7: VERIFY NO ACTIVE PIPELINE EXECUTIONS
-- ============================================================

-- Expected result: Zero rows before starting another run.
--
-- Review the result before manually executing the root task.
-- This diagnostic does not automatically block execution.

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

WHERE NAME LIKE 'TASK_SAAS_%'
  AND STATE = 'EXECUTING'

ORDER BY QUERY_START_TIME DESC;


-- ============================================================
-- SECTION 8: OPTIONAL MANUAL GRAPH EXECUTION
-- ============================================================

-- Execute only after:
--   1. Bronze ingestion has completed.
--   2. Required child tasks are enabled.
--   3. No conflicting processing or recovery is active.
--
-- EXECUTE TASK initiates asynchronous processing.
-- It does not wait for the complete Task Graph to finish.
--
-- Normal incremental execution is initiated from
-- incremental_ingestion.sql.


-- EXECUTE TASK UTILS.TASK_SAAS_PIPELINE_ROOT;


-- ============================================================
-- SECTION 9: MONITOR TASK EXECUTION HISTORY
-- ============================================================

-- Review individual task execution details, durations
-- and processing errors.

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
        RESULT_LIMIT => 1000
    )
)

WHERE NAME LIKE 'TASK_SAAS_%'

ORDER BY SCHEDULED_TIME DESC;


-- ============================================================
-- SECTION 10: MONITOR FAILED TASK EXECUTIONS
-- ============================================================

-- Investigate failed tasks before retrying or initiating
-- another processing run.

SELECT
    NAME,
    STATE,
    SCHEDULED_TIME,
    QUERY_START_TIME,
    COMPLETED_TIME,
    ERROR_CODE,
    ERROR_MESSAGE,
    QUERY_ID

FROM TABLE(
    INFORMATION_SCHEMA.TASK_HISTORY(
        RESULT_LIMIT => 1000
    )
)

WHERE NAME LIKE 'TASK_SAAS_%'
  AND STATE = 'FAILED'

ORDER BY SCHEDULED_TIME DESC;


-- ============================================================
-- SECTION 11: MONITOR STREAM CONSUMPTION
-- ============================================================

-- Execute after confirming that the complete graph has finished.
--
-- Expected result: Zero pending records for each Stream,
-- assuming no additional Bronze records have arrived.

SELECT
    'CUSTOMERS' AS DATASET,
    COUNT(*) AS PENDING_RECORDS
FROM BRONZE.STREAM_CUSTOMERS

UNION ALL

SELECT
    'PLANS',
    COUNT(*)
FROM BRONZE.STREAM_PLANS

UNION ALL

SELECT
    'SUBSCRIPTIONS',
    COUNT(*)
FROM BRONZE.STREAM_SUBSCRIPTIONS

UNION ALL

SELECT
    'INVOICES',
    COUNT(*)
FROM BRONZE.STREAM_INVOICES

UNION ALL

SELECT
    'PAYMENTS',
    COUNT(*)
FROM BRONZE.STREAM_PAYMENTS

UNION ALL

SELECT
    'PRODUCT_USAGE',
    COUNT(*)
FROM BRONZE.STREAM_PRODUCT_USAGE

UNION ALL

SELECT
    'SUPPORT_TICKETS',
    COUNT(*)
FROM BRONZE.STREAM_SUPPORT_TICKETS;


-- ============================================================
-- SECTION 12: OPTIONAL RETRY OF FAILED GRAPH
-- ============================================================

-- Investigate and resolve the underlying failure before
-- retrying the latest eligible failed graph run.
--
-- Do not retry while another processing run is active.

-- EXECUTE TASK UTILS.TASK_SAAS_PIPELINE_ROOT RETRY LAST;


-- ============================================================
-- SECTION 13: ORCHESTRATION ASSUMPTIONS AND LIMITATIONS
-- ============================================================

-- 1. MANUAL PIPELINE INITIATION
--
--    The complete pipeline is manually initiated after
--    incremental Bronze ingestion.
--
--    No automatic schedule or external event trigger
--    is configured for the root task.


-- 2. DEPENDENCY-BASED EXECUTION
--
--    Parent datasets are processed before dependent datasets.
--    Independent processing branches may execute in parallel,
--    subject to warehouse resources and task scheduling.


-- 3. TRANSACTIONAL CONSISTENCY
--
--    Each processing procedure manages its own transaction.
--
--    The entire Task Graph is not a single transaction.
--    Successfully committed upstream tasks are not rolled
--    back automatically when a downstream task fails.


-- 4. FAILURE HANDLING
--
--    Stored procedures roll back their failed transactions
--    and propagate errors to Snowflake Tasks.
--
--    Task execution history supports investigation and
--    controlled retry of failed processing.


-- 5. CONCURRENT PROCESSING
--
--    The standalone customer task remains suspended.
--
--    Manual procedures and rejected-record recovery should
--    not run concurrently with the normal Task Graph.


-- 6. TASK GRAPH CONFIGURATION
--
--    CREATE TASK IF NOT EXISTS preserves existing tasks.
--    It does not update previously deployed task definitions.
--
--    Existing configurations must be reviewed before
--    applying changes to task definitions or dependencies.


-- ============================================================
-- END OF TASK GRAPH ORCHESTRATION
-- ============================================================