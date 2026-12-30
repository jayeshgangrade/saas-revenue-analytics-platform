-- ============================================================
-- PROJECT: SaaS Revenue & Customer Intelligence Platform
-- MODULE: Historical Revenue Model Recovery
--
-- PURPOSE:
--   Refresh existing production revenue and retention models
--   following the correction of subscription lifecycle history.
--
-- APPROACH:
--   1. Reuse existing dbt transformation logic.
--   2. Refresh existing physical production tables.
--   3. Preserve table ownership and access permissions.
--   4. Validate revenue and retention metrics.
--   5. Commit only after successful validation.
--
-- IMPORTANT:
--   This is a controlled recovery script for use when
--   dbt Cloud execution is unavailable.
--
--   It does not replace the original dbt architecture.
--
--   Complete the Gold subscription history correction first.
--   Ensure ingestion, task processing and dbt jobs are idle
--   before running this recovery script.
-- ============================================================


-- ============================================================
-- SECTION 1: SESSION CONFIGURATION
-- ============================================================

-- Use the existing production owner role.

USE ROLE DBT_PROD_ROLE;
USE WAREHOUSE TRANSFORM_WH;
USE DATABASE SAAS_ANALYTICS_DB;
USE SCHEMA DBT_PROD;


-- Verify the execution environment.

SELECT
    CURRENT_ROLE() AS EXECUTION_ROLE,
    CURRENT_DATABASE() AS DATABASE_NAME,
    CURRENT_SCHEMA() AS SCHEMA_NAME,
    CURRENT_WAREHOUSE() AS WAREHOUSE_NAME;


-- Verify that the existing staging view reflects corrected
-- subscription history from Gold.

SELECT
    COUNT(*) AS TOTAL_VERSIONS,

    COUNT(DISTINCT SUBSCRIPTION_ID)
        AS UNIQUE_SUBSCRIPTIONS,

    COUNT_IF(IS_CURRENT)
        AS CURRENT_VERSIONS

FROM DBT_PROD.STG_SUBSCRIPTION_HISTORY;


-- ============================================================
-- SECTION 2: TRANSACTIONAL PRODUCTION MODEL REFRESH
-- ============================================================

-- INSERT OVERWRITE refreshes table contents without
-- dropping or recreating the existing production objects.
--
-- All three physical tables are refreshed within a single
-- transaction.
--
-- Validation failures trigger a rollback.

EXECUTE IMMEDIATE $$
DECLARE

    V_ROWS NUMBER;
    V_ISSUES NUMBER;
    V_TRANSACTION_STARTED BOOLEAN DEFAULT FALSE;

    INVALID_ROLE EXCEPTION
        (-20001, 'Incorrect execution role');

    INVALID_FACT EXCEPTION
        (-20002, 'Monthly subscription fact validation failed');

    INVALID_REVENUE EXCEPTION
        (-20003, 'Monthly revenue reconciliation failed');

    INVALID_RETENTION EXCEPTION
        (-20004, 'Revenue retention validation failed');

BEGIN

    -- Confirm that processing uses the production owner role.

    IF (CURRENT_ROLE() <> 'DBT_PROD_ROLE') THEN

        RAISE INVALID_ROLE;

    END IF;


    BEGIN TRANSACTION;

    V_TRANSACTION_STARTED := TRUE;


    -- ========================================================
    -- STEP 1: REFRESH MONTHLY SUBSCRIPTION FACT
    -- ========================================================

    -- Original dbt model:
    -- models/marts/fct_monthly_subscription.sql
    --
    -- Grain:
    -- One row per subscription per completed reporting month.

    INSERT OVERWRITE INTO DBT_PROD.FCT_MONTHLY_SUBSCRIPTION
    (
        DATE_KEY,
        MONTH_END_DATE,
        SUBSCRIPTION_SK,
        SUBSCRIPTION_ID,
        CUSTOMER_ID,
        PLAN_ID,
        CURRENCY,
        SUBSCRIPTION_STATUS,
        MRR,
        IS_ACTIVE
    )

    WITH MONTH_ENDS AS
    (
        SELECT
            DATE_KEY,

            CALENDAR_DATE AS MONTH_END_DATE,

            DATEADD(
                DAY, 1, CALENDAR_DATE
            )::TIMESTAMP_NTZ AS NEXT_MONTH_START

        FROM DBT_PROD.DIM_DATE

        WHERE IS_MONTH_END = TRUE

          AND CALENDAR_DATE <
              TO_DATE(
                  CONVERT_TIMEZONE(
                      'UTC',
                      CURRENT_TIMESTAMP()
                  )
              )
    ),

    SUBSCRIPTION_HISTORY AS
    (
        SELECT *

        FROM DBT_PROD.STG_SUBSCRIPTION_HISTORY
    )

    SELECT
        M.DATE_KEY,
        M.MONTH_END_DATE,
        S.SUBSCRIPTION_SK,
        S.SUBSCRIPTION_ID,
        S.CUSTOMER_ID,
        S.PLAN_ID,
        S.CURRENCY,
        S.SUBSCRIPTION_STATUS,

        -- Active subscriptions contribute recurring revenue.

        CASE
            WHEN S.SUBSCRIPTION_STATUS = 'ACTIVE'
            THEN S.MONTHLY_AMOUNT
            ELSE 0
        END AS MRR,

        CASE
            WHEN S.SUBSCRIPTION_STATUS = 'ACTIVE'
            THEN 1
            ELSE 0
        END AS IS_ACTIVE

    FROM MONTH_ENDS M

    INNER JOIN SUBSCRIPTION_HISTORY S

        -- Select the version effective immediately before
        -- the beginning of the following month.

        ON S.VALID_FROM < M.NEXT_MONTH_START

       AND (
            S.VALID_TO >= M.NEXT_MONTH_START
            OR S.VALID_TO IS NULL
       )

       AND S.START_DATE <= M.MONTH_END_DATE;


    -- ========================================================
    -- STEP 2: VALIDATE MONTHLY SUBSCRIPTION FACT
    -- ========================================================

    -- Confirm that the refreshed fact is not empty.

    SELECT COUNT(*)
    INTO :V_ROWS

    FROM DBT_PROD.FCT_MONTHLY_SUBSCRIPTION;


    IF (V_ROWS = 0) THEN

        RAISE INVALID_FACT;

    END IF;


    -- Verify the subscription-month grain.

    SELECT
        COUNT(*) -
        COUNT(DISTINCT SUBSCRIPTION_ID, MONTH_END_DATE)

    INTO :V_ISSUES

    FROM DBT_PROD.FCT_MONTHLY_SUBSCRIPTION;


    IF (V_ISSUES <> 0) THEN

        RAISE INVALID_FACT;

    END IF;


    -- Verify recurring revenue business rules.

    SELECT COUNT(*)
    INTO :V_ISSUES

    FROM DBT_PROD.FCT_MONTHLY_SUBSCRIPTION

    WHERE MRR IS NULL

       OR MRR < 0

       OR IS_ACTIVE IS NULL

       OR IS_ACTIVE NOT IN (0, 1)

       OR (
           IS_ACTIVE = 0
           AND MRR <> 0
       );


    IF (V_ISSUES <> 0) THEN

        RAISE INVALID_FACT;

    END IF;


    -- ========================================================
    -- STEP 3: REFRESH MONTHLY REVENUE FACT
    -- ========================================================

    -- Original dbt model:
    -- models/marts/fct_monthly_revenue.sql
    --
    -- Grain:
    -- One row per reporting month per currency.

    INSERT OVERWRITE INTO DBT_PROD.FCT_MONTHLY_REVENUE
    (
        MONTH_END_DATE,
        CURRENCY,
        ACTIVE_SUBSCRIPTIONS,
        ACTIVE_CUSTOMERS,
        MRR,
        ARR,
        ARPA
    )

    SELECT
        MONTH_END_DATE,
        CURRENCY,

        SUM(IS_ACTIVE) AS ACTIVE_SUBSCRIPTIONS,

        COUNT(
            DISTINCT CASE
                WHEN IS_ACTIVE = 1
                THEN CUSTOMER_ID
            END
        ) AS ACTIVE_CUSTOMERS,

        SUM(MRR) AS MRR,

        SUM(MRR) * 12 AS ARR,

        ROUND(
            SUM(MRR) / NULLIF(
                COUNT(
                    DISTINCT CASE
                        WHEN IS_ACTIVE = 1
                        THEN CUSTOMER_ID
                    END
                ),
                0
            ),
            2
        ) AS ARPA

    FROM DBT_PROD.FCT_MONTHLY_SUBSCRIPTION

    GROUP BY
        MONTH_END_DATE,
        CURRENCY;


    -- ========================================================
    -- STEP 4: VALIDATE CUSTOMER REVENUE MOVEMENT
    -- ========================================================

    -- INT_CUSTOMER_MONTHLY_REVENUE and
    -- INT_CUSTOMER_REVENUE_MOVEMENT are existing views.
    --
    -- These views automatically reflect changes to
    -- FCT_MONTHLY_SUBSCRIPTION.
    --
    -- Verify that their baseline classification corresponds
    -- to the first available reporting month.

    SELECT COUNT(*)
    INTO :V_ISSUES

    FROM
    (
        SELECT
            MONTH_END_DATE,
            MOVEMENT_TYPE,

            MIN(MONTH_END_DATE) OVER ()
                AS FIRST_REPORTING_MONTH

        FROM DBT_PROD.INT_CUSTOMER_REVENUE_MOVEMENT
    )

    WHERE (
            MONTH_END_DATE = FIRST_REPORTING_MONTH
            AND MOVEMENT_TYPE IS DISTINCT FROM 'BASELINE'
          )

       OR (
            MONTH_END_DATE <> FIRST_REPORTING_MONTH
            AND MOVEMENT_TYPE = 'BASELINE'
          );


    IF (V_ISSUES <> 0) THEN

        RAISE INVALID_RETENTION;

    END IF;


    -- ========================================================
    -- STEP 5: REFRESH MONTHLY REVENUE RETENTION FACT
    -- ========================================================

    -- Original dbt model:
    -- models/marts/fct_monthly_revenue_retention.sql
    --
    -- Grain:
    -- One row per reporting month per currency.
    --
    -- The dbt calculate_percentage macro is expanded into
    -- its equivalent native Snowflake SQL expression.

    INSERT OVERWRITE INTO DBT_PROD.FCT_MONTHLY_REVENUE_RETENTION
    (
        MONTH_END_DATE,
        CURRENCY,
        OPENING_MRR,
        CLOSING_MRR,
        NEW_MRR,
        EXPANSION_MRR,
        CONTRACTION_MRR,
        CHURNED_MRR,
        REACTIVATION_MRR,
        OPENING_PAYING_CUSTOMERS,
        CHURNED_CUSTOMERS,
        UNKNOWN_GAP_RECORDS,
        NET_MRR_CHANGE,
        MRR_GROWTH_PCT,
        NRR_PCT,
        GRR_PCT,
        CUSTOMER_CHURN_PCT
    )

    WITH MONTHLY_MOVEMENTS AS
    (
        SELECT
            MONTH_END_DATE,
            CURRENCY,

            SUM(PREVIOUS_MRR) AS OPENING_MRR,

            SUM(CURRENT_MRR) AS CLOSING_MRR,

            SUM(
                CASE
                    WHEN MOVEMENT_TYPE = 'NEW'
                    THEN MRR_CHANGE
                    ELSE 0
                END
            ) AS NEW_MRR,

            SUM(
                CASE
                    WHEN MOVEMENT_TYPE = 'EXPANSION'
                    THEN MRR_CHANGE
                    ELSE 0
                END
            ) AS EXPANSION_MRR,

            SUM(
                CASE
                    WHEN MOVEMENT_TYPE = 'CONTRACTION'
                    THEN ABS(MRR_CHANGE)
                    ELSE 0
                END
            ) AS CONTRACTION_MRR,

            SUM(
                CASE
                    WHEN MOVEMENT_TYPE = 'CHURN'
                    THEN ABS(MRR_CHANGE)
                    ELSE 0
                END
            ) AS CHURNED_MRR,

            SUM(
                CASE
                    WHEN MOVEMENT_TYPE = 'REACTIVATION'
                    THEN MRR_CHANGE
                    ELSE 0
                END
            ) AS REACTIVATION_MRR,

            SUM(
                CASE
                    WHEN PREVIOUS_MRR > 0
                    THEN 1
                    ELSE 0
                END
            ) AS OPENING_PAYING_CUSTOMERS,

            SUM(
                CASE
                    WHEN MOVEMENT_TYPE = 'CHURN'
                    THEN 1
                    ELSE 0
                END
            ) AS CHURNED_CUSTOMERS,

            SUM(
                CASE
                    WHEN MOVEMENT_TYPE = 'UNKNOWN_GAP'
                    THEN 1
                    ELSE 0
                END
            ) AS UNKNOWN_GAP_RECORDS

        FROM DBT_PROD.INT_CUSTOMER_REVENUE_MOVEMENT

        GROUP BY
            MONTH_END_DATE,
            CURRENCY
    )

    SELECT
        MONTH_END_DATE,
        CURRENCY,
        OPENING_MRR,
        CLOSING_MRR,
        NEW_MRR,
        EXPANSION_MRR,
        CONTRACTION_MRR,
        CHURNED_MRR,
        REACTIVATION_MRR,
        OPENING_PAYING_CUSTOMERS,
        CHURNED_CUSTOMERS,
        UNKNOWN_GAP_RECORDS,

                -- Net change in recurring revenue.

        CLOSING_MRR - OPENING_MRR
            AS NET_MRR_CHANGE,

        -- Monthly MRR growth percentage.

        CASE WHEN UNKNOWN_GAP_RECORDS = 0 THEN

            ROUND(
                100.0 * (CLOSING_MRR - OPENING_MRR)
                / NULLIF(OPENING_MRR, 0),
                2
            )

        END AS MRR_GROWTH_PCT,

        -- Net Revenue Retention.

        CASE WHEN UNKNOWN_GAP_RECORDS = 0 THEN

            ROUND(
                100.0 *
                (
                    OPENING_MRR
                    + EXPANSION_MRR
                    - CONTRACTION_MRR
                    - CHURNED_MRR
                )
                / NULLIF(OPENING_MRR, 0),
                2
            )

        END AS NRR_PCT,

        -- Gross Revenue Retention.

        CASE WHEN UNKNOWN_GAP_RECORDS = 0 THEN

            ROUND(
                100.0 *
                (
                    OPENING_MRR
                    - CONTRACTION_MRR
                    - CHURNED_MRR
                )
                / NULLIF(OPENING_MRR, 0),
                2
            )

        END AS GRR_PCT,

        -- Paying customer churn percentage.

        CASE WHEN UNKNOWN_GAP_RECORDS = 0 THEN

            ROUND(
                100.0 * CHURNED_CUSTOMERS
                / NULLIF(OPENING_PAYING_CUSTOMERS, 0),
                2
            )

        END AS CUSTOMER_CHURN_PCT

    FROM MONTHLY_MOVEMENTS;


    -- ========================================================
    -- STEP 6: RECONCILE MONTHLY REVENUE
    -- ========================================================

    -- Monthly subscription MRR must match monthly
    -- company-level MRR and retention closing MRR.

    SELECT COUNT(*)
    INTO :V_ISSUES

    FROM
    (
        SELECT
            MONTH_END_DATE,
            CURRENCY,
            SUM(MRR) AS MRR

        FROM DBT_PROD.FCT_MONTHLY_SUBSCRIPTION

        GROUP BY
            MONTH_END_DATE,
            CURRENCY
    ) S

    FULL OUTER JOIN DBT_PROD.FCT_MONTHLY_REVENUE M

        ON S.MONTH_END_DATE = M.MONTH_END_DATE

       AND S.CURRENCY = M.CURRENCY

    FULL OUTER JOIN DBT_PROD.FCT_MONTHLY_REVENUE_RETENTION R

        ON COALESCE(
            S.MONTH_END_DATE,
            M.MONTH_END_DATE
        ) = R.MONTH_END_DATE

       AND COALESCE(
            S.CURRENCY,
            M.CURRENCY
        ) = R.CURRENCY

    WHERE S.MONTH_END_DATE IS NULL

       OR M.MONTH_END_DATE IS NULL

       OR R.MONTH_END_DATE IS NULL

       OR S.MRR IS DISTINCT FROM M.MRR

       OR M.MRR IS DISTINCT FROM R.CLOSING_MRR;


    IF (V_ISSUES <> 0) THEN

        RAISE INVALID_REVENUE;

    END IF;


    -- ========================================================
    -- STEP 7: VALIDATE REVENUE MOVEMENT RECONCILIATION
    -- ========================================================

    -- Closing MRR must equal:
    --
    -- Opening MRR
    -- + New MRR
    -- + Expansion MRR
    -- + Reactivation MRR
    -- - Contraction MRR
    -- - Churned MRR
    --
    -- Exclude the first reporting month because it represents
    -- the initial reporting baseline.

    SELECT COUNT(*)
    INTO :V_ISSUES

    FROM
    (
        SELECT
            *,

            LAG(CLOSING_MRR) OVER
            (
                PARTITION BY CURRENCY
                ORDER BY MONTH_END_DATE
            ) AS PREVIOUS_CLOSING_MRR

        FROM DBT_PROD.FCT_MONTHLY_REVENUE_RETENTION
    )

    WHERE PREVIOUS_CLOSING_MRR IS NOT NULL

      AND (

          OPENING_MRR IS DISTINCT FROM
              PREVIOUS_CLOSING_MRR

          OR CLOSING_MRR IS DISTINCT FROM
          (
              OPENING_MRR
              + NEW_MRR
              + EXPANSION_MRR
              + REACTIVATION_MRR
              - CONTRACTION_MRR
              - CHURNED_MRR
          )
      );


    IF (V_ISSUES <> 0) THEN

        RAISE INVALID_RETENTION;

    END IF;


    -- ========================================================
    -- STEP 8: VALIDATE RETENTION METRICS
    -- ========================================================

    -- The reconstructed dataset was previously validated
    -- to contain no unknown historical movement gaps.
    --
    -- Require this condition during the recovery operation.

    SELECT COUNT(*)
    INTO :V_ISSUES

    FROM DBT_PROD.FCT_MONTHLY_REVENUE_RETENTION

    WHERE UNKNOWN_GAP_RECORDS IS DISTINCT FROM 0

       OR GRR_PCT < 0

       OR GRR_PCT > 100

       OR CUSTOMER_CHURN_PCT < 0

       OR CUSTOMER_CHURN_PCT > 100

       OR CHURNED_CUSTOMERS > OPENING_PAYING_CUSTOMERS;


    IF (V_ISSUES <> 0) THEN

        RAISE INVALID_RETENTION;

    END IF;


    -- Confirm that the historical churn correction
    -- is reflected in production reporting.

    SELECT COUNT(*)
    INTO :V_ROWS

    FROM DBT_PROD.FCT_MONTHLY_REVENUE_RETENTION

    WHERE CHURNED_MRR > 0

      AND CHURNED_CUSTOMERS > 0;


    IF (V_ROWS = 0) THEN

        RAISE INVALID_RETENTION;

    END IF;


    -- ========================================================
    -- STEP 9: COMMIT VALIDATED PRODUCTION CHANGES
    -- ========================================================

    COMMIT;

    V_TRANSACTION_STARTED := FALSE;

    RETURN 'Production revenue models refreshed successfully';


-- ============================================================
-- ERROR HANDLING
-- ============================================================

-- Roll back all table refresh operations if any processing
-- or validation step fails.

EXCEPTION

    WHEN OTHER THEN

        IF (V_TRANSACTION_STARTED) THEN

            ROLLBACK;

        END IF;

        RAISE;

END;
$$;


-- ============================================================
-- SECTION 3: VERIFY PRODUCTION MODEL COUNTS
-- ============================================================

SELECT
    'STG_SUBSCRIPTION_HISTORY' AS MODEL_NAME,
    COUNT(*) AS RECORD_COUNT

FROM DBT_PROD.STG_SUBSCRIPTION_HISTORY

UNION ALL

SELECT
    'FCT_MONTHLY_SUBSCRIPTION',
    COUNT(*)

FROM DBT_PROD.FCT_MONTHLY_SUBSCRIPTION

UNION ALL

SELECT
    'INT_CUSTOMER_MONTHLY_REVENUE',
    COUNT(*)

FROM DBT_PROD.INT_CUSTOMER_MONTHLY_REVENUE

UNION ALL

SELECT
    'INT_CUSTOMER_REVENUE_MOVEMENT',
    COUNT(*)

FROM DBT_PROD.INT_CUSTOMER_REVENUE_MOVEMENT

UNION ALL

SELECT
    'FCT_MONTHLY_REVENUE',
    COUNT(*)

FROM DBT_PROD.FCT_MONTHLY_REVENUE

UNION ALL

SELECT
    'FCT_MONTHLY_REVENUE_RETENTION',
    COUNT(*)

FROM DBT_PROD.FCT_MONTHLY_REVENUE_RETENTION;


-- ============================================================
-- SECTION 4: VERIFY CUSTOMER REVENUE MOVEMENTS
-- ============================================================

SELECT
    MOVEMENT_TYPE,

    COUNT(*) AS TOTAL_RECORDS,

    SUM(MRR_CHANGE) AS NET_MRR_CHANGE

FROM DBT_PROD.INT_CUSTOMER_REVENUE_MOVEMENT

GROUP BY MOVEMENT_TYPE

ORDER BY TOTAL_RECORDS DESC;


-- ============================================================
-- SECTION 5: REVIEW CORRECTED RETENTION METRICS
-- ============================================================

SELECT
    MONTH_END_DATE,
    CURRENCY,
    OPENING_MRR,
    CLOSING_MRR,
    NEW_MRR,
    EXPANSION_MRR,
    CONTRACTION_MRR,
    CHURNED_MRR,
    REACTIVATION_MRR,
    CHURNED_CUSTOMERS,
    NRR_PCT,
    GRR_PCT,
    CUSTOMER_CHURN_PCT

FROM DBT_PROD.FCT_MONTHLY_REVENUE_RETENTION

ORDER BY
    MONTH_END_DATE DESC,
    CURRENCY

LIMIT 12;


-- ============================================================
-- SECTION 6: VERIFY PRODUCTION OBJECT OWNERSHIP
-- ============================================================

SELECT
    TABLE_NAME,
    TABLE_TYPE,
    TABLE_OWNER

FROM SAAS_ANALYTICS_DB.INFORMATION_SCHEMA.TABLES

WHERE TABLE_SCHEMA = 'DBT_PROD'

  AND TABLE_NAME IN
  (
      'FCT_MONTHLY_SUBSCRIPTION',
      'FCT_MONTHLY_REVENUE',
      'FCT_MONTHLY_REVENUE_RETENTION'
  )

ORDER BY TABLE_NAME;


-- ============================================================
-- END OF HISTORICAL REVENUE MODEL RECOVERY
-- ============================================================