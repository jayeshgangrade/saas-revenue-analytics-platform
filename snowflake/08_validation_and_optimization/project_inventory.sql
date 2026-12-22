-- ============================================================
-- PROJECT: SaaS Revenue & Customer Intelligence Platform
-- MODULE: Project Infrastructure Inventory
--
-- PURPOSE:
--   1. Inspect deployed Snowflake infrastructure.
--   2. Verify database objects across architectural layers.
--   3. Inventory incremental processing resources.
--   4. Verify reporting and transformation warehouses.
--
-- IMPORTANT:
--   These are inspection queries.
--   No persistent database objects are modified.
-- ============================================================


USE ROLE ACCOUNTADMIN;
USE DATABASE SAAS_ANALYTICS_DB;


-- ============================================================
-- SECTION 1: DATABASE SCHEMAS
-- ============================================================

SHOW SCHEMAS IN DATABASE SAAS_ANALYTICS_DB;


-- ============================================================
-- SECTION 2: TABLES
-- ============================================================

SHOW TABLES IN DATABASE SAAS_ANALYTICS_DB;


-- ============================================================
-- SECTION 3: VIEWS
-- ============================================================

SHOW VIEWS IN DATABASE SAAS_ANALYTICS_DB;


-- ============================================================
-- SECTION 4: CHANGE DATA CAPTURE STREAMS
-- ============================================================

SHOW STREAMS IN DATABASE SAAS_ANALYTICS_DB;


-- ============================================================
-- SECTION 5: ORCHESTRATION TASKS
-- ============================================================

SHOW TASKS IN DATABASE SAAS_ANALYTICS_DB;


-- ============================================================
-- SECTION 6: STORED PROCEDURES
-- ============================================================

SHOW USER PROCEDURES IN DATABASE SAAS_ANALYTICS_DB;


-- ============================================================
-- SECTION 7: USER-DEFINED FUNCTIONS
-- ============================================================

SHOW USER FUNCTIONS IN DATABASE SAAS_ANALYTICS_DB;


-- ============================================================
-- SECTION 8: DYNAMIC TABLES
-- ============================================================

SHOW DYNAMIC TABLES IN DATABASE SAAS_ANALYTICS_DB;


-- ============================================================
-- SECTION 9: EXTERNAL STAGES
-- ============================================================

SHOW STAGES IN DATABASE SAAS_ANALYTICS_DB;


-- ============================================================
-- SECTION 10: FILE FORMATS
-- ============================================================

SHOW FILE FORMATS IN DATABASE SAAS_ANALYTICS_DB;


-- ============================================================
-- SECTION 11: PROJECT WAREHOUSES
-- ============================================================

-- Ingestion warehouse.

SHOW WAREHOUSES LIKE 'INGESTION_WH';


-- Transformation warehouse.

SHOW WAREHOUSES LIKE 'TRANSFORM_WH';


-- Reporting warehouse.

SHOW WAREHOUSES LIKE 'REPORTING_WH';


-- ============================================================
-- SECTION 12: RESOURCE MONITOR
-- ============================================================

SHOW RESOURCE MONITORS LIKE 'SAAS_DEV_MONITOR';


-- ============================================================
-- SECTION 13: OBJECT INVENTORY SUMMARY
-- ============================================================

-- Summarize relations by schema and Snowflake metadata type.
--
-- Dynamic Tables and other objects may have additional
-- metadata classifications. Use the individual SHOW
-- statements for detailed object inventories.

USE WAREHOUSE REPORTING_WH;


SELECT
    TABLE_SCHEMA AS SCHEMA_NAME,

    TABLE_TYPE AS OBJECT_TYPE,

    COUNT(*) AS OBJECT_COUNT

FROM SAAS_ANALYTICS_DB.INFORMATION_SCHEMA.TABLES

WHERE TABLE_SCHEMA <> 'INFORMATION_SCHEMA'

GROUP BY
    TABLE_SCHEMA,
    TABLE_TYPE

ORDER BY
    TABLE_SCHEMA,
    TABLE_TYPE;


-- ============================================================
-- END OF PROJECT INFRASTRUCTURE INVENTORY
-- ============================================================