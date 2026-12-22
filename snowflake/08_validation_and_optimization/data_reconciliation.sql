-- ============================================================
-- PROJECT: SaaS Revenue & Customer Intelligence Platform
-- MODULE: Reusable Data Reconciliation
--
-- PURPOSE:
--   1. Reconcile initial Bronze-to-Silver data loads.
--   2. Account for rejected and duplicate source records.
--   3. Provide reusable reconciliation across datasets.
--   4. Return structured reconciliation results.
--
-- RECONCILIATION FORMULA:
--
--   Bronze Count =
--       Silver Count + Rejected Count + Duplicate Count
--
-- IMPORTANT:
--   This procedure is intended for initial historical
--   reconciliation, before incremental processing begins.
--
--   The validation view must represent the same complete
--   source population as the Bronze table.
--
--   After validation views are converted to reference
--   incremental staging tables, this formula is no longer
--   suitable for cumulative pipeline reconciliation.
--
-- DEPLOYMENT ORDER:
--   Create this procedure before executing any historical
--   Silver load script that calls SP_RECONCILE_TABLE.
-- ============================================================


USE ROLE ACCOUNTADMIN;
USE WAREHOUSE TRANSFORM_WH;
USE DATABASE SAAS_ANALYTICS_DB;
USE SCHEMA UTILS;


-- ============================================================
-- SECTION 1: CREATE REUSABLE RECONCILIATION PROCEDURE
-- ============================================================

-- Accept source table, destination table, rejection table,
-- validation view and business key as procedure parameters.
--
-- IDENTIFIER() dynamically references database objects
-- and column identifiers.
--
-- EXECUTE AS CALLER uses the privileges of the executing role.
--
-- The procedure performs read-only queries and returns
-- its results as a table.


CREATE OR REPLACE PROCEDURE UTILS.SP_RECONCILE_TABLE
(
    P_BRONZE_TABLE VARCHAR,

    P_SILVER_TABLE VARCHAR,

    P_REJECTED_TABLE VARCHAR,

    P_VALIDATION_VIEW VARCHAR,

    P_BUSINESS_KEY VARCHAR
)

RETURNS TABLE
(
    BRONZE_COUNT NUMBER,

    SILVER_COUNT NUMBER,

    REJECTED_COUNT NUMBER,

    DUPLICATE_COUNT NUMBER,

    DIFFERENCE NUMBER,

    RECONCILIATION_STATUS VARCHAR
)

LANGUAGE SQL
EXECUTE AS CALLER

AS
$$

DECLARE

    RES RESULTSET;

BEGIN

    RES := (

        -- ====================================================
        -- STEP 1: COUNT RAW BRONZE RECORDS
        -- ====================================================

        WITH BRONZE_COUNTS AS
        (
            SELECT
                COUNT(*) AS BRONZE_COUNT

            FROM IDENTIFIER(:P_BRONZE_TABLE)
        ),


        -- ====================================================
        -- STEP 2: COUNT VALID SILVER RECORDS
        -- ====================================================

        SILVER_COUNTS AS
        (
            SELECT
                COUNT(*) AS SILVER_COUNT

            FROM IDENTIFIER(:P_SILVER_TABLE)
        ),


        -- ====================================================
        -- STEP 3: COUNT REJECTED RECORDS
        -- ====================================================

        REJECTED_COUNTS AS
        (
            SELECT
                COUNT(*) AS REJECTED_COUNT

            FROM IDENTIFIER(:P_REJECTED_TABLE)
        ),


        -- ====================================================
        -- STEP 4: CALCULATE ADDITIONAL VALID DUPLICATES
        -- ====================================================

        -- Duplicate count =
        -- Total valid records - Distinct valid business keys
        --
        -- Invalid records are excluded because they are
        -- already represented by the rejection count.
        --
        -- Assumes records classified as VALID have a
        -- non-null business key.

        DUPLICATE_COUNTS AS
        (
            SELECT

                COUNT(*) -
                COUNT(
                    DISTINCT IDENTIFIER(:P_BUSINESS_KEY)
                ) AS DUPLICATE_COUNT

            FROM IDENTIFIER(:P_VALIDATION_VIEW)

            WHERE VALIDATION_STATUS = 'VALID'
        )


        -- ====================================================
        -- STEP 5: CALCULATE RECONCILIATION DIFFERENCE
        -- ====================================================

        SELECT
            BRONZE_COUNT,

            SILVER_COUNT,

            REJECTED_COUNT,

            DUPLICATE_COUNT,

            BRONZE_COUNT - (
                SILVER_COUNT +
                REJECTED_COUNT +
                DUPLICATE_COUNT
            ) AS DIFFERENCE,


            -- Zero difference indicates balanced counts.

            CASE
                WHEN DIFFERENCE = 0 THEN 'PASS'
                ELSE 'FAIL'
            END AS RECONCILIATION_STATUS


        -- Each CTE produces one aggregate row.
        -- CROSS JOIN combines the counts into one result.

        FROM BRONZE_COUNTS

        CROSS JOIN SILVER_COUNTS

        CROSS JOIN REJECTED_COUNTS

        CROSS JOIN DUPLICATE_COUNTS

    );


    -- ========================================================
    -- STEP 6: RETURN THE RECONCILIATION RESULT
    -- ========================================================

    RETURN TABLE(RES);

END;
$$;


-- ============================================================
-- SECTION 2: VERIFY PROCEDURE CREATION
-- ============================================================

SHOW PROCEDURES LIKE 'SP_RECONCILE_TABLE'
IN SCHEMA UTILS;


-- ============================================================
-- SECTION 3: HISTORICAL CUSTOMER RECONCILIATION
-- ============================================================

-- Example initial historical result:
--
--   Bronze     : 50,000
--   Silver     : 50,000
--   Rejected   : 0
--   Duplicates : 0
--   Difference : 0
--   Status     : PASS
--
-- These figures refer to the initial historical load,
-- not the current incremental dataset.
--
-- Execute only when the validation view represents
-- the complete historical source population.

/*

CALL UTILS.SP_RECONCILE_TABLE(
    'BRONZE.RAW_CUSTOMERS',
    'SILVER.CUSTOMERS',
    'AUDIT.REJECTED_CUSTOMERS',
    'UTILS.VW_CUSTOMERS_VALIDATED',
    'CUSTOMER_ID'
);

*/


-- ============================================================
-- SECTION 4: HISTORICAL PLAN RECONCILIATION
-- ============================================================

-- Example initial historical result:
--
--   Bronze     : 3
--   Silver     : 3
--   Rejected   : 0
--   Duplicates : 0
--   Difference : 0
--   Status     : PASS

/*

CALL UTILS.SP_RECONCILE_TABLE(
    'BRONZE.RAW_PLANS',
    'SILVER.PLANS',
    'AUDIT.REJECTED_PLANS',
    'UTILS.VW_PLANS_VALIDATED',
    'PLAN_ID'
);

*/


-- ============================================================
-- SECTION 5: HISTORICAL SUBSCRIPTION RECONCILIATION
-- ============================================================

/*

CALL UTILS.SP_RECONCILE_TABLE(
    'BRONZE.RAW_SUBSCRIPTIONS',
    'SILVER.SUBSCRIPTIONS',
    'AUDIT.REJECTED_SUBSCRIPTIONS',
    'UTILS.VW_SUBSCRIPTIONS_VALIDATED',
    'SUBSCRIPTION_ID'
);

*/


-- ============================================================
-- SECTION 6: HISTORICAL INVOICE RECONCILIATION
-- ============================================================

/*

CALL UTILS.SP_RECONCILE_TABLE(
    'BRONZE.RAW_INVOICES',
    'SILVER.INVOICES',
    'AUDIT.REJECTED_INVOICES',
    'UTILS.VW_INVOICES_VALIDATED',
    'INVOICE_ID'
);

*/


-- ============================================================
-- SECTION 7: HISTORICAL PAYMENT RECONCILIATION
-- ============================================================

/*

CALL UTILS.SP_RECONCILE_TABLE(
    'BRONZE.RAW_PAYMENTS',
    'SILVER.PAYMENTS',
    'AUDIT.REJECTED_PAYMENTS',
    'UTILS.VW_PAYMENTS_VALIDATED',
    'PAYMENT_ID'
);

*/


-- ============================================================
-- SECTION 8: HISTORICAL PRODUCT USAGE RECONCILIATION
-- ============================================================

/*

CALL UTILS.SP_RECONCILE_TABLE(
    'BRONZE.RAW_PRODUCT_USAGE',
    'SILVER.PRODUCT_USAGE',
    'AUDIT.REJECTED_PRODUCT_USAGE',
    'UTILS.VW_PRODUCT_USAGE_VALIDATED',
    'EVENT_ID'
);

*/


-- ============================================================
-- SECTION 9: HISTORICAL SUPPORT TICKET RECONCILIATION
-- ============================================================

/*

CALL UTILS.SP_RECONCILE_TABLE(
    'BRONZE.RAW_SUPPORT_TICKETS',
    'SILVER.SUPPORT_TICKETS',
    'AUDIT.REJECTED_SUPPORT_TICKETS',
    'UTILS.VW_SUPPORT_TICKETS_VALIDATED',
    'TICKET_ID'
);

*/


-- ============================================================
-- SECTION 10: INTERPRETING RECONCILIATION RESULTS
-- ============================================================

-- DIFFERENCE = 0
--
--   The historical record counts balance.
--
--
-- DIFFERENCE > 0
--
--   Fewer records are accounted for than expected.
--   Investigate missing or unprocessed records.
--
--
-- DIFFERENCE < 0
--
--   More records are accounted for than expected.
--   Investigate repeated processing, duplicate records,
--   overlapping counts or mismatched source populations.
--
--
-- A PASS confirms count consistency under the procedure's
-- assumptions. It does not independently establish
-- record-level or business metric correctness.


-- ============================================================
-- SECTION 11: DESIGN ASSUMPTIONS AND LIMITATIONS
-- ============================================================

-- 1. REUSABLE PROCEDURE
--
--    The same reconciliation logic can be applied to
--    multiple datasets by changing its input parameters.


-- 2. BUSINESS KEY REQUIREMENTS
--
--    The procedure supports a single business key.
--
--    Records classified as VALID must have non-null keys.


-- 3. HISTORICAL LOAD ASSUMPTIONS
--
--    The Bronze table, Silver table, rejection table
--    and validation view must represent the same
--    historical source population.
--
--    Silver contains one record per valid business key.
--
--    Rejected records and valid duplicates must belong
--    to mutually exclusive record classifications.


-- 4. READ-ONLY EXECUTION
--
--    The procedure performs read-only reconciliation.
--
--    Results are returned to the caller and are not
--    permanently stored in an audit table.


-- 5. INCREMENTAL PROCESSING LIMITATION
--
--    Incremental processing introduces multiple source
--    versions, MERGE operations and late-arriving records.
--
--    Bronze retains cumulative raw source records.
--
--    Silver generally retains current-state business records.
--
--    Subscription history is maintained separately in
--    SILVER.SUBSCRIPTION_VERSIONS.
--
--    Incremental validation views use staging tables
--    rather than the complete Bronze population.
--
--    Therefore, the original historical count equation
--    must not be interpreted as a general reconciliation
--    rule for the incremental pipeline.


-- 6. REJECTED RECORD RECOVERY
--
--    Audit tables preserve historical rejection records.
--
--    A previously rejected record may subsequently be
--    recovered into Silver.
--
--    Cumulative rejection counts may overlap with records
--    that are now successfully represented in Silver.


-- 7. COMPLEMENTARY DATA QUALITY CHECKS
--
--    Incremental processing and final project validation
--    include separate diagnostics for:
--
--      - Business key uniqueness
--      - Stream consumption
--      - Staging cleanup
--      - Referential integrity
--      - Subscription history consistency
--      - Cross-environment reconciliation
--      - Historical revenue validation


-- ============================================================
-- END OF REUSABLE DATA RECONCILIATION
-- ============================================================