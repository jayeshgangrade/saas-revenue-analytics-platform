-- ============================================================
-- PROJECT: SaaS Revenue & Customer Intelligence Platform
-- MODULE: Query Performance Optimization
--
-- PURPOSE:
--   1. Establish a query performance baseline.
--   2. Investigate micro-partition pruning.
--   3. Evaluate persisted query result reuse.
--   4. Explore metadata-based query optimization.
--   5. Compare query execution statistics.
--
-- IMPORTANT:
--   Execute these experiments in the same Snowflake session.
--
--   Use a consistent warehouse and stable source data
--   to improve comparability.
--
--   These queries may consume warehouse compute credits.
-- ============================================================


USE ROLE ACCOUNTADMIN;
USE WAREHOUSE REPORTING_WH;
USE DATABASE SAAS_ANALYTICS_DB;
USE SCHEMA SILVER;


-- ============================================================
-- SECTION 1: ESTABLISH PERFORMANCE BASELINE
-- ============================================================

-- Disable persisted query result reuse for this session.
--
-- This does not necessarily disable the warehouse's
-- local data cache.

ALTER SESSION SET USE_CACHED_RESULT = FALSE;


-- Analyze the complete product usage dataset.

SELECT
    EVENT_TYPE,

    COUNT(*) AS TOTAL_EVENTS,

    AVG(SESSION_DURATION_SECONDS) AS AVG_DURATION

FROM SAAS_ANALYTICS_DB.SILVER.PRODUCT_USAGE

GROUP BY EVENT_TYPE;


-- Capture the query ID immediately after execution.

SET BASELINE_QUERY_ID = LAST_QUERY_ID();


-- ============================================================
-- SECTION 2: TEST MICRO-PARTITION PRUNING
-- ============================================================

-- Use a selective timestamp range rather than querying
-- the complete historical dataset.
--
-- The same warehouse and aggregation logic are retained.
--
-- Actual pruning effectiveness depends on the physical
-- distribution of records across micro-partitions.

ALTER SESSION SET USE_CACHED_RESULT = FALSE;


SELECT
    EVENT_TYPE,

    COUNT(*) AS TOTAL_EVENTS,

    AVG(SESSION_DURATION_SECONDS) AS AVG_DURATION

FROM SAAS_ANALYTICS_DB.SILVER.PRODUCT_USAGE

WHERE EVENT_TIMESTAMP >= '2026-12-01'::TIMESTAMP_NTZ

  AND EVENT_TIMESTAMP < '2027-01-01'::TIMESTAMP_NTZ

GROUP BY EVENT_TYPE;


SET FILTERED_QUERY_ID = LAST_QUERY_ID();


-- ============================================================
-- SECTION 3: COMPARE BASELINE AND FILTERED QUERY
-- ============================================================

-- Inspect elapsed time, execution time and scanned bytes.
--
-- The filtered query processes a smaller reporting period.
-- Differences therefore reflect both filter selectivity
-- and potential micro-partition pruning.

SELECT
    CASE
        WHEN QUERY_ID = $BASELINE_QUERY_ID
            THEN 'FULL DATASET'

        WHEN QUERY_ID = $FILTERED_QUERY_ID
            THEN 'DATE FILTERED'

    END AS EXPERIMENT,

    QUERY_ID,
    WAREHOUSE_NAME,
    WAREHOUSE_SIZE,
    EXECUTION_STATUS,

    TOTAL_ELAPSED_TIME AS TOTAL_TIME_MS,

    COMPILATION_TIME AS COMPILATION_TIME_MS,

    EXECUTION_TIME AS EXECUTION_TIME_MS,

    BYTES_SCANNED,

    ROUND(
        BYTES_SCANNED / 1048576.0,
        2
    ) AS MEGABYTES_SCANNED

FROM TABLE(
    INFORMATION_SCHEMA.QUERY_HISTORY_BY_SESSION(
        RESULT_LIMIT => 100
    )
)

WHERE QUERY_ID IN (
    $BASELINE_QUERY_ID,
    $FILTERED_QUERY_ID
)

ORDER BY START_TIME;


-- ============================================================
-- SECTION 4: TEST PERSISTED QUERY RESULT REUSE
-- ============================================================

-- Execute an aggregation with result reuse disabled.

ALTER SESSION SET USE_CACHED_RESULT = FALSE;


SELECT
    EVENT_TYPE,

    COUNT(*) AS TOTAL_EVENTS,

    AVG(SESSION_DURATION_SECONDS) AS AVG_DURATION

FROM SAAS_ANALYTICS_DB.SILVER.PRODUCT_USAGE

GROUP BY EVENT_TYPE;


SET CACHE_DISABLED_QUERY_ID = LAST_QUERY_ID();


-- Enable persisted query result reuse.

ALTER SESSION SET USE_CACHED_RESULT = TRUE;


-- Execute exactly the same query.
--
-- Avoid changing source data between these executions.
--
-- Snowflake may reuse the previously persisted result
-- when result reuse conditions are satisfied.

SELECT
    EVENT_TYPE,

    COUNT(*) AS TOTAL_EVENTS,

    AVG(SESSION_DURATION_SECONDS) AS AVG_DURATION

FROM SAAS_ANALYTICS_DB.SILVER.PRODUCT_USAGE

GROUP BY EVENT_TYPE;


SET CACHE_ENABLED_QUERY_ID = LAST_QUERY_ID();


-- ============================================================
-- SECTION 5: COMPARE QUERY RESULT REUSE PERFORMANCE
-- ============================================================

SELECT
    CASE

        WHEN QUERY_ID = $CACHE_DISABLED_QUERY_ID
            THEN 'RESULT REUSE DISABLED'

        WHEN QUERY_ID = $CACHE_ENABLED_QUERY_ID
            THEN 'RESULT REUSE ENABLED'

    END AS EXPERIMENT,

    QUERY_ID,
    WAREHOUSE_NAME,
    EXECUTION_STATUS,

    TOTAL_ELAPSED_TIME AS TOTAL_TIME_MS,

    COMPILATION_TIME AS COMPILATION_TIME_MS,

    EXECUTION_TIME AS EXECUTION_TIME_MS,

    BYTES_SCANNED

FROM TABLE(
    INFORMATION_SCHEMA.QUERY_HISTORY_BY_SESSION(
        RESULT_LIMIT => 100
    )
)

WHERE QUERY_ID IN (
    $CACHE_DISABLED_QUERY_ID,
    $CACHE_ENABLED_QUERY_ID
)

ORDER BY START_TIME;


-- ============================================================
-- SECTION 6: EXPLORE METADATA-BASED QUERY OPTIMIZATION
-- ============================================================

-- Disable persisted query result reuse to isolate
-- the metadata-based query experiment.

ALTER SESSION SET USE_CACHED_RESULT = FALSE;


-- Snowflake may optimize simple COUNT(*) operations
-- using available table metadata.

SELECT
    COUNT(*) AS TOTAL_USAGE_EVENTS

FROM SAAS_ANALYTICS_DB.SILVER.PRODUCT_USAGE;


SET METADATA_QUERY_ID = LAST_QUERY_ID();


-- Inspect query execution statistics.

SELECT
    QUERY_ID,
    QUERY_TEXT,
    EXECUTION_STATUS,

    TOTAL_ELAPSED_TIME AS TOTAL_TIME_MS,

    EXECUTION_TIME AS EXECUTION_TIME_MS,

    BYTES_SCANNED

FROM TABLE(
    INFORMATION_SCHEMA.QUERY_HISTORY_BY_SESSION(
        RESULT_LIMIT => 100
    )
)

WHERE QUERY_ID = $METADATA_QUERY_ID;


-- ============================================================
-- SECTION 7: CONSOLIDATED PERFORMANCE RESULTS
-- ============================================================

-- Retrieve execution statistics for all experiments.

SELECT
    CASE

        WHEN QUERY_ID = $BASELINE_QUERY_ID
            THEN 'BASELINE'

        WHEN QUERY_ID = $FILTERED_QUERY_ID
            THEN 'DATE FILTER'

        WHEN QUERY_ID = $CACHE_DISABLED_QUERY_ID
            THEN 'RESULT REUSE DISABLED'

        WHEN QUERY_ID = $CACHE_ENABLED_QUERY_ID
            THEN 'RESULT REUSE ENABLED'

        WHEN QUERY_ID = $METADATA_QUERY_ID
            THEN 'METADATA COUNT'

    END AS EXPERIMENT,

    QUERY_ID,
    WAREHOUSE_NAME,
    WAREHOUSE_SIZE,
    EXECUTION_STATUS,

    TOTAL_ELAPSED_TIME AS TOTAL_TIME_MS,

    EXECUTION_TIME AS EXECUTION_TIME_MS,

    BYTES_SCANNED,

    ROUND(
        BYTES_SCANNED / 1048576.0,
        2
    ) AS MEGABYTES_SCANNED,

    ROWS_PRODUCED

FROM TABLE(
    INFORMATION_SCHEMA.QUERY_HISTORY_BY_SESSION(
        RESULT_LIMIT => 100
    )
)

WHERE QUERY_ID IN (
    $BASELINE_QUERY_ID,
    $FILTERED_QUERY_ID,
    $CACHE_DISABLED_QUERY_ID,
    $CACHE_ENABLED_QUERY_ID,
    $METADATA_QUERY_ID
)

ORDER BY START_TIME;


-- ============================================================
-- SECTION 8: OPTIONAL MICRO-PARTITION STATISTICS
-- ============================================================

-- ACCOUNT_USAGE.QUERY_HISTORY provides additional
-- micro-partition and warehouse cache statistics.
--
-- Account Usage information may not be immediately
-- available after the queries execute.
--
-- Execute this diagnostic after the metadata becomes
-- available, or inspect the corresponding Query Profiles.

/*

SELECT
    QUERY_ID,
    WAREHOUSE_NAME,

    PARTITIONS_SCANNED,

    PARTITIONS_TOTAL,

    ROUND(
        100.0 * PARTITIONS_SCANNED /
        NULLIF(PARTITIONS_TOTAL, 0),
        2
    ) AS PARTITIONS_SCANNED_PCT,

    PERCENTAGE_SCANNED_FROM_CACHE,

    BYTES_SCANNED,

    TOTAL_ELAPSED_TIME AS TOTAL_TIME_MS

FROM SNOWFLAKE.ACCOUNT_USAGE.QUERY_HISTORY

WHERE QUERY_ID IN (
    $BASELINE_QUERY_ID,
    $FILTERED_QUERY_ID
)

ORDER BY START_TIME;

*/


-- ============================================================
-- SECTION 9: RESTORE SESSION CONFIGURATION
-- ============================================================

-- Restore the project's normal result reuse setting.

ALTER SESSION SET USE_CACHED_RESULT = TRUE;


-- ============================================================
-- SECTION 10: PERFORMANCE TESTING CONSIDERATIONS
-- ============================================================

-- 1. CONSISTENT COMPUTE
--
--    Use REPORTING_WH for all experiments to avoid
--    introducing different warehouse configurations
--    into the comparison.


-- 2. MICRO-PARTITION PRUNING
--
--    Selective timestamp filters may reduce the number
--    of micro-partitions that Snowflake must scan.
--
--    Verify actual partition statistics rather than
--    inferring pruning solely from elapsed time.


-- 3. PERSISTED QUERY RESULTS
--
--    Repeated queries may reuse previously persisted
--    results when the relevant eligibility conditions
--    are satisfied.
--
--    Enabling result reuse does not guarantee that a
--    particular query will use persisted results.


-- 4. WAREHOUSE DATA CACHE
--
--    The warehouse's local data cache is distinct
--    from persisted query result reuse.
--
--    Disabling USE_CACHED_RESULT does not guarantee
--    a completely cold-cache benchmark.


-- 5. METADATA-BASED OPTIMIZATION
--
--    Some simple aggregate operations may be optimized
--    using table metadata.
--
--    Inspect query execution statistics and Query Profile
--    before drawing conclusions about the optimization.


-- 6. BENCHMARK LIMITATIONS
--
--    Query latency may vary because of warehouse startup,
--    compilation time, concurrent workload, caching
--    and source data distribution.
--
--    Repeat experiments before claiming a consistent
--    performance improvement.
--
--    The date-filtered query processes a different data
--    population than the full-dataset query.


-- ============================================================
-- END OF PERFORMANCE OPTIMIZATION
-- ============================================================