-- ============================================================
-- PROJECT: SaaS Revenue & Customer Intelligence Platform
-- MODULE: dbt Cloud Production Integration
--
-- PURPOSE:
--   1. Establish an isolated production analytics schema.
--   2. Create a dedicated production service identity.
--   3. Implement role-based access control.
--   4. Configure key-pair authentication.
--   5. Enable production model deployment.
--   6. Isolate production test failure records.
--
-- SECURITY:
--   Production and development environments use separate
--   service users, roles and model schemas.
--
--   Authentication secrets are maintained outside
--   this repository.
--
-- PREREQUISITES:
--   - Snowflake infrastructure is initialized.
--   - Silver source tables exist.
--   - GOLD.DIM_SUBSCRIPTION_HISTORY exists.
-- ============================================================


USE ROLE ACCOUNTADMIN;


-- ============================================================
-- SECTION 1: CREATE PRODUCTION SCHEMA
-- ============================================================

-- Separate production reporting models from development
-- and experimental transformations.

CREATE SCHEMA IF NOT EXISTS SAAS_ANALYTICS_DB.DBT_PROD;


-- ============================================================
-- SECTION 2: CREATE PRODUCTION ROLE
-- ============================================================

-- Dedicated role for production dbt operations.

CREATE ROLE IF NOT EXISTS DBT_PROD_ROLE;


-- Include the production role in the administrative
-- role hierarchy.

GRANT ROLE DBT_PROD_ROLE TO ROLE ACCOUNTADMIN;


-- ============================================================
-- SECTION 3: CREATE PRODUCTION SERVICE USER
-- ============================================================

-- Dedicated non-human identity for dbt production deployment.
--
-- Authentication is configured separately using an RSA key pair.

CREATE USER IF NOT EXISTS DBT_PROD_USER
    TYPE = SERVICE
    DEFAULT_ROLE = DBT_PROD_ROLE
    DEFAULT_WAREHOUSE = TRANSFORM_WH
    DEFAULT_NAMESPACE = 'SAAS_ANALYTICS_DB.DBT_PROD'
    COMMENT = 'Dedicated service user for dbt production';


-- Assign the required production role.

GRANT ROLE DBT_PROD_ROLE TO USER DBT_PROD_USER;


-- ============================================================
-- SECTION 4: VERIFY SERVICE USER AND ROLE
-- ============================================================

SHOW USERS LIKE 'DBT_PROD_USER';

SHOW ROLES LIKE 'DBT_PROD_ROLE';

SHOW GRANTS TO USER DBT_PROD_USER;


-- ============================================================
-- SECTION 5: GRANT WAREHOUSE AND DATABASE ACCESS
-- ============================================================

-- Allow production dbt transformations to execute using
-- the shared transformation warehouse.

GRANT USAGE ON WAREHOUSE TRANSFORM_WH
TO ROLE DBT_PROD_ROLE;


-- Allow access to the project database.

GRANT USAGE ON DATABASE SAAS_ANALYTICS_DB
TO ROLE DBT_PROD_ROLE;


-- ============================================================
-- SECTION 6: GRANT READ ACCESS TO SILVER
-- ============================================================

-- Production dbt models consume validated Silver datasets.
--
-- This script grants read access without granting permission
-- to modify Silver source records.

GRANT USAGE ON SCHEMA SAAS_ANALYTICS_DB.SILVER
TO ROLE DBT_PROD_ROLE;


-- Read access to existing Silver tables.

GRANT SELECT ON ALL TABLES
IN SCHEMA SAAS_ANALYTICS_DB.SILVER
TO ROLE DBT_PROD_ROLE;


-- Read access to future Silver tables.

GRANT SELECT ON FUTURE TABLES
IN SCHEMA SAAS_ANALYTICS_DB.SILVER
TO ROLE DBT_PROD_ROLE;


-- ============================================================
-- SECTION 7: GRANT READ ACCESS TO GOLD
-- ============================================================

-- Enable historical revenue, retention and subscription
-- lifecycle analytics.
--
-- Grant access only to the required Gold history view.

GRANT USAGE ON SCHEMA SAAS_ANALYTICS_DB.GOLD
TO ROLE DBT_PROD_ROLE;


GRANT SELECT ON VIEW
    SAAS_ANALYTICS_DB.GOLD.DIM_SUBSCRIPTION_HISTORY
TO ROLE DBT_PROD_ROLE;


-- ============================================================
-- SECTION 8: GRANT PRODUCTION MODEL PERMISSIONS
-- ============================================================

-- Allow dbt to create and maintain production tables,
-- incremental models, views, seeds and snapshots.

GRANT USAGE, CREATE TABLE, CREATE VIEW
ON SCHEMA SAAS_ANALYTICS_DB.DBT_PROD
TO ROLE DBT_PROD_ROLE;


-- ============================================================
-- SECTION 9: CREATE PRODUCTION TEST AUDIT SCHEMA
-- ============================================================

-- Isolate failed data quality records from production
-- reporting models.
--
-- Tests configured to store failures can write their
-- diagnostic records into this schema.

CREATE SCHEMA IF NOT EXISTS
    SAAS_ANALYTICS_DB.DBT_PROD_DBT_TEST__AUDIT;


GRANT USAGE, CREATE TABLE
ON SCHEMA SAAS_ANALYTICS_DB.DBT_PROD_DBT_TEST__AUDIT
TO ROLE DBT_PROD_ROLE;


-- ============================================================
-- SECTION 10: CONFIGURE KEY-PAIR AUTHENTICATION
-- ============================================================

-- Generate and manage the production RSA key pair securely
-- outside this repository.
--
-- Register the public key with the production service user.
-- Configure the corresponding private key in the dbt Cloud
-- production deployment credentials.
--
-- IMPORTANT:
--   1. Never commit the private key to GitHub.
--   2. Never store private key passphrases in source code.
--   3. Prefer separate development and production key pairs.
--   4. Exclude PEM headers and footers from the public key.
--   5. Replace the placeholder before execution.
--
-- The statement is intentionally commented out.

/*

ALTER USER DBT_PROD_USER
SET RSA_PUBLIC_KEY = '<YOUR_DBT_PROD_PUBLIC_KEY>';

*/


-- ============================================================
-- SECTION 11: VERIFY KEY REGISTRATION
-- ============================================================

-- Verify the RSA_PUBLIC_KEY_FP property after registering
-- the production public key.

DESC USER DBT_PROD_USER;


-- ============================================================
-- SECTION 12: VERIFY PRODUCTION ROLE PERMISSIONS
-- ============================================================

-- Inspect explicitly granted privileges.

SHOW GRANTS TO ROLE DBT_PROD_ROLE;


-- Inspect future Silver table privileges.

SHOW FUTURE GRANTS TO ROLE DBT_PROD_ROLE;


-- Verify roles assigned to the production service user.

SHOW GRANTS TO USER DBT_PROD_USER;


-- ============================================================
-- SECTION 13: dbt CLOUD PRODUCTION CONFIGURATION
-- ============================================================

-- Configure the production deployment environment
-- using the following connection settings:
--
--   Adapter:        Snowflake
--   Account:        <YOUR_SNOWFLAKE_ACCOUNT_IDENTIFIER>
--   Authentication: Key pair
--   Username:       DBT_PROD_USER
--   Role:           DBT_PROD_ROLE
--   Database:       SAAS_ANALYTICS_DB
--   Warehouse:      TRANSFORM_WH
--   Schema:         DBT_PROD
--   Private key:    Configured securely outside the repository
--
-- Test the production connection before running
-- deployment jobs.


-- ============================================================
-- SECTION 14: VERIFY ENVIRONMENT SEPARATION
-- ============================================================

-- Development and production service users should have
-- their respective project roles.

SHOW GRANTS TO USER DBT_USER;

SHOW GRANTS TO USER DBT_PROD_USER;


-- Compare development and production access permissions.

SHOW GRANTS TO ROLE DBT_ROLE;

SHOW GRANTS TO ROLE DBT_PROD_ROLE;


-- Verify that both model schemas exist.

SHOW SCHEMAS LIKE 'DBT_DEV'
IN DATABASE SAAS_ANALYTICS_DB;

SHOW SCHEMAS LIKE 'DBT_PROD'
IN DATABASE SAAS_ANALYTICS_DB;


-- ============================================================
-- SECTION 15: SECURITY AND DEPLOYMENT ASSUMPTIONS
-- ============================================================

-- 1. ENVIRONMENT ISOLATION
--
--    Development and production use separate service users,
--    roles, model schemas and test failure schemas.
--
--    Both environments use the same project database
--    and transformation warehouse.
--
--    Isolation is therefore logical and permission-based
--    rather than separate physical infrastructure.


-- 2. SCOPED ACCESS
--
--    The production role receives read access to existing
--    and future Silver tables and the required Gold view.
--
--    Model creation permissions are granted in production
--    and production test failure schemas.
--
--    This script does not grant production access to
--    development models.


-- 3. CREDENTIAL MANAGEMENT
--
--    Private keys, passphrases and authentication secrets
--    are maintained outside source control.


-- 4. ADMINISTRATIVE ACCESS
--
--    ACCOUNTADMIN is used for initial configuration.
--
--    Production dbt jobs connect using DBT_PROD_ROLE
--    rather than ACCOUNTADMIN.


-- 5. DEPLOYMENT EXECUTION
--
--    This script prepares Snowflake infrastructure
--    and access permissions.
--
--    dbt model deployment and testing are executed
--    separately through the configured dbt environment.


-- 6. EXISTING DEPLOYMENTS
--
--    IF NOT EXISTS preserves existing users, roles
--    and schemas.
--
--    The script does not revoke previous privileges
--    or automatically modify existing user properties.
--
--    Review existing access before applying changes.


-- ============================================================
-- END OF dbt CLOUD PRODUCTION INTEGRATION
-- ============================================================