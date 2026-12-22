-- ============================================================
-- PROJECT: SaaS Revenue & Customer Intelligence Platform
-- MODULE: dbt Cloud Development Integration
--
-- PURPOSE:
--   1. Create a dedicated dbt service user.
--   2. Implement role-based access control.
--   3. Configure key-pair authentication.
--   4. Provide read access to Silver source tables.
--   5. Provide access to historical subscription data.
--   6. Isolate development models and test failure records.
--
-- SECURITY:
--   No passwords, private keys or authentication secrets
--   are stored in this repository.
--
--   ACCOUNTADMIN is used for initial configuration only.
--   dbt connects using its dedicated DBT_ROLE.
--
-- PREREQUISITES:
--   - The project database and warehouses exist.
--   - Silver source tables have been initialized.
--   - GOLD.DIM_SUBSCRIPTION_HISTORY exists.
-- ============================================================


USE ROLE ACCOUNTADMIN;


-- ============================================================
-- SECTION 1: CREATE DEDICATED DEVELOPMENT ROLE
-- ============================================================

-- Dedicated role for dbt development operations.

CREATE ROLE IF NOT EXISTS DBT_ROLE;


-- Include the role in the administrative role hierarchy.

GRANT ROLE DBT_ROLE TO ROLE ACCOUNTADMIN;


-- ============================================================
-- SECTION 2: CREATE DEVELOPMENT SCHEMA
-- ============================================================

-- Isolate development models from source and production data.

CREATE SCHEMA IF NOT EXISTS SAAS_ANALYTICS_DB.DBT_DEV;


-- ============================================================
-- SECTION 3: CREATE DEDICATED SERVICE USER
-- ============================================================

-- TYPE = SERVICE identifies the user as a non-human
-- application or service identity.
--
-- Authentication is configured separately using an RSA key pair.

CREATE USER IF NOT EXISTS DBT_USER
    TYPE = SERVICE
    DEFAULT_ROLE = DBT_ROLE
    DEFAULT_WAREHOUSE = TRANSFORM_WH
    DEFAULT_NAMESPACE = 'SAAS_ANALYTICS_DB.DBT_DEV'
    COMMENT = 'Dedicated service user for dbt Cloud development';


-- Assign only the required project development role.

GRANT ROLE DBT_ROLE TO USER DBT_USER;


-- ============================================================
-- SECTION 4: VERIFY USER AND ROLE CREATION
-- ============================================================

SHOW USERS LIKE 'DBT_USER';

SHOW ROLES LIKE 'DBT_ROLE';

SHOW GRANTS TO USER DBT_USER;


-- ============================================================
-- SECTION 5: GRANT WAREHOUSE AND DATABASE ACCESS
-- ============================================================

-- Allow dbt to execute transformations using TRANSFORM_WH.

GRANT USAGE ON WAREHOUSE TRANSFORM_WH
TO ROLE DBT_ROLE;


-- Allow dbt to access the project database.

GRANT USAGE ON DATABASE SAAS_ANALYTICS_DB
TO ROLE DBT_ROLE;


-- ============================================================
-- SECTION 6: GRANT READ ACCESS TO SILVER
-- ============================================================

-- Silver tables are used as dbt source datasets.
--
-- DBT_ROLE receives read access but is not granted
-- permission here to modify Silver source records.

GRANT USAGE ON SCHEMA SAAS_ANALYTICS_DB.SILVER
TO ROLE DBT_ROLE;


-- Read access to existing Silver tables.

GRANT SELECT ON ALL TABLES
IN SCHEMA SAAS_ANALYTICS_DB.SILVER
TO ROLE DBT_ROLE;


-- Automatically grant read access to future Silver tables.

GRANT SELECT ON FUTURE TABLES
IN SCHEMA SAAS_ANALYTICS_DB.SILVER
TO ROLE DBT_ROLE;


-- ============================================================
-- SECTION 7: GRANT READ ACCESS TO GOLD
-- ============================================================

-- Allow dbt to consume captured subscription history
-- for historical revenue and retention analytics.
--
-- Access is explicitly granted to the required Gold view
-- rather than every Gold object.

GRANT USAGE ON SCHEMA SAAS_ANALYTICS_DB.GOLD
TO ROLE DBT_ROLE;


GRANT SELECT ON VIEW
    SAAS_ANALYTICS_DB.GOLD.DIM_SUBSCRIPTION_HISTORY
TO ROLE DBT_ROLE;


-- ============================================================
-- SECTION 8: GRANT DEVELOPMENT PERMISSIONS
-- ============================================================

-- Allow dbt to create and maintain its development models.
--
-- Materialized tables, incremental models, views, seeds
-- and snapshots are created within the development schema.

GRANT USAGE ON SCHEMA SAAS_ANALYTICS_DB.DBT_DEV
TO ROLE DBT_ROLE;


GRANT CREATE TABLE, CREATE VIEW
ON SCHEMA SAAS_ANALYTICS_DB.DBT_DEV
TO ROLE DBT_ROLE;


-- ============================================================
-- SECTION 9: CREATE TEST FAILURE AUDIT SCHEMA
-- ============================================================

-- Isolate records produced by dbt tests configured
-- to store failing rows.
--
-- The schema name corresponds to the project's dbt
-- development and test failure configuration.

CREATE SCHEMA IF NOT EXISTS
    SAAS_ANALYTICS_DB.DBT_DEV_DBT_TEST__AUDIT;


-- Allow dbt to access the test failure schema.

GRANT USAGE ON SCHEMA
    SAAS_ANALYTICS_DB.DBT_DEV_DBT_TEST__AUDIT
TO ROLE DBT_ROLE;


-- Allow dbt to create tables containing failed test records.

GRANT CREATE TABLE ON SCHEMA
    SAAS_ANALYTICS_DB.DBT_DEV_DBT_TEST__AUDIT
TO ROLE DBT_ROLE;


-- ============================================================
-- SECTION 10: CONFIGURE KEY-PAIR AUTHENTICATION
-- ============================================================

-- Generate an RSA key pair outside this repository.
--
-- Register the public key with the Snowflake service user.
-- Configure the corresponding private key securely
-- within the dbt Cloud connection settings.
--
-- IMPORTANT:
--   1. Never upload the private key to GitHub.
--   2. Never store a private key passphrase in source code.
--   3. Exclude the PEM header and footer when registering
--      the public key in Snowflake.
--   4. Replace the placeholder before executing this command.
--
-- The statement is intentionally commented out.

/*

ALTER USER DBT_USER
SET RSA_PUBLIC_KEY = '<YOUR_DBT_PUBLIC_KEY>';

*/


-- ============================================================
-- SECTION 11: VERIFY KEY REGISTRATION
-- ============================================================

-- Inspect the service user configuration.
--
-- Verify RSA_PUBLIC_KEY_FP after registering the public key.

DESC USER DBT_USER;


-- ============================================================
-- SECTION 12: VERIFY ROLE PERMISSIONS
-- ============================================================

-- Review explicitly granted warehouse, database,
-- schema and object privileges.

SHOW GRANTS TO ROLE DBT_ROLE;


-- Verify future Silver table permissions.

SHOW FUTURE GRANTS TO ROLE DBT_ROLE;


-- Verify the service user's assigned roles.

SHOW GRANTS TO USER DBT_USER;


-- ============================================================
-- SECTION 13: dbt CLOUD CONNECTION CONFIGURATION
-- ============================================================

-- Configure the following settings in dbt Cloud:
--
--   Adapter:        Snowflake
--   Account:        <YOUR_SNOWFLAKE_ACCOUNT_IDENTIFIER>
--   Authentication: Key pair
--   Username:       DBT_USER
--   Role:           DBT_ROLE
--   Database:       SAAS_ANALYTICS_DB
--   Warehouse:      TRANSFORM_WH
--   Schema:         DBT_DEV
--   Private key:    Configured securely outside the repository
--
-- Test the connection before executing dbt models.


-- ============================================================
-- SECTION 14: SECURITY AND ACCESS CONTROL NOTES
-- ============================================================

-- 1. DEDICATED SERVICE IDENTITY
--
--    dbt uses its own Snowflake service user instead of
--    an administrator's personal credentials.


-- 2. SCOPED ACCESS
--
--    DBT_ROLE receives read access to existing and future
--    Silver tables and the required Gold history view.
--
--    Model creation permissions are restricted to the
--    development and test failure schemas.
--
--    This script does not grant source modification privileges.


-- 3. ENVIRONMENT ISOLATION
--
--    Development models are created in DBT_DEV.
--
--    Production access and permissions are configured
--    separately in dbt_production_setup.sql.


-- 4. AUTHENTICATION SECURITY
--
--    Private keys and authentication secrets are managed
--    outside version control.


-- 5. EXISTING DEPLOYMENTS
--
--    IF NOT EXISTS preserves existing users, roles and
--    schemas rather than replacing them.
--
--    Review existing permissions and user properties
--    separately when applying this script to an existing
--    Snowflake environment.
--
--    This script does not revoke previously granted access.


-- ============================================================
-- END OF dbt CLOUD DEVELOPMENT INTEGRATION
-- ============================================================