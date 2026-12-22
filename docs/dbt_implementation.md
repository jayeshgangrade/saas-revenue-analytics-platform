
# dbt Cloud Implementation

[Back to Project Overview](../README.md)

## 1. Overview

dbt Cloud provides the analytical transformation layer of the SaaS Revenue & Customer Intelligence Platform.

While Snowflake handles raw data ingestion, incremental processing, business record validation, and subscription version management, dbt transforms validated datasets into tested, reusable analytical models.

The production dbt models serve as the primary data source for Snowsight dashboards.

### Implementation Highlights

- Modular staging and intermediate models.
- Dimensional modeling with fact and dimension tables.
- Incremental MERGE materialization.
- Ephemeral models.
- Jinja-based dynamic SQL generation.
- Reusable calculation macros.
- Timestamp-based snapshots.
- Seed-based reference data.
- Generic and singular data tests.
- Source freshness monitoring.
- Separate development and production environments.
- Git-based development and dbt Cloud deployment.

---

## 2. Project Architecture

```mermaid
flowchart TD
    A[Snowflake Silver Tables] --> C[dbt Sources]
    B[Gold Subscription History] --> C
    C --> D[Staging Models]
    D --> E[Intermediate Models]
    E --> F[Dimension and Fact Models]
    G[Reference Seeds] --> F
    D --> H[Subscription Snapshot]
    F --> I[Snowsight Dashboards]
    J[Macros and Tests] -.-> D
    J -.-> E
    J -.-> F
```

The diagram illustrates the logical transformation layers rather than the exact dependency graph of every dbt model.

### Layer Responsibilities

| Layer | Responsibility |
|---|---|
| Sources | Reference existing Snowflake datasets |
| Staging | Standardize source attributes |
| Intermediate | Implement reusable business logic |
| Dimensions | Provide descriptive business attributes |
| Facts | Store measurable business activity |
| Seeds | Maintain static reference mappings |
| Snapshots | Track observed changes to mutable records |
| Macros | Centralize reusable transformation logic |
| Tests | Validate data quality and business rules |

---

## 3. Source Configuration

The dbt project references validated Snowflake datasets rather than directly processing raw Bronze records.

### Silver Sources

- Customers
- Plans
- Subscriptions
- Subscription versions
- Invoices
- Payments
- Product usage
- Support tickets

### Gold Sources

- DIM_SUBSCRIPTION_HISTORY

The Gold subscription history view provides historical subscription versions and validity intervals for point-in-time revenue analysis.

### Source Freshness

Source freshness monitoring uses the PROCESSED_AT timestamp for configured Silver sources.

| Threshold | Configuration |
|---|---|
| Warning | 24 hours |
| Error | 48 hours |

Freshness monitoring identifies datasets that have not been processed recently.

A successful freshness check does not independently guarantee source completeness or business accuracy.

---

## 4. Staging Models

Staging models provide a consistent interface between Snowflake source tables and downstream analytical transformations.

| Model | Responsibility |
|---|---|
| stg_customers | Standardized customer attributes |
| stg_subscriptions | Current subscription attributes |
| stg_payments | Standardized payment-attempt records |
| stg_subscription_history | Historical subscription versions |

Staging models are primarily materialized as views.

This avoids unnecessary duplication of source data while maintaining a reusable transformation layer.

---

## 5. Intermediate Models

Intermediate models isolate reusable business logic from final reporting models.

| Model | Responsibility |
|---|---|
| int_customer_subscriptions | Customer and subscription relationships |
| int_active_subscriptions | Active subscription filtering |
| int_customer_monthly_revenue | Customer-level historical monthly revenue |
| int_customer_revenue_movement | Classification of monthly revenue changes |

Ephemeral materialization is used for selected intermediate transformations that do not require independently persisted database objects.

dbt incorporates ephemeral model logic into downstream compiled SQL.

This reduces unnecessary database objects but can increase the complexity of downstream compiled queries.

---

## 6. Dimensional Modeling

The analytical layer uses dimensions and fact models with explicitly defined business grains.

### Dimension Models

| Model | Grain | Responsibility |
|---|---|---|
| dim_customer | One row per customer | Customer and regional attributes |
| dim_plan | One row per subscription plan | Plan attributes and pricing |
| dim_date | One row per calendar date | Calendar and reporting attributes |

The date dimension contains 3,653 calendar dates covering January 2024 through December 2033.

The customer dimension represents current customer attributes rather than historical customer geography.

### Fact Models

| Model | Grain |
|---|---|
| fct_customer_revenue | Customer and currency |
| fct_payments | Payment attempt |
| fct_payment_performance | Month and currency |
| fct_revenue_by_plan | Plan-based revenue aggregation |
| fct_regional_revenue | Region-based revenue aggregation |
| fct_monthly_subscription | Subscription and reporting month |
| fct_monthly_revenue | Reporting month and currency |
| fct_monthly_revenue_retention | Reporting month and currency |

Each fact model addresses a specific analytical requirement.

Currency is retained in relevant models to avoid incorrectly aggregating monetary values across different currencies.

---

## 7. Incremental Payment Processing

The payment fact model uses dbt incremental materialization with a MERGE strategy.

### Configuration

| Property | Value |
|---|---|
| Model | fct_payments |
| Materialization | Incremental |
| Strategy | MERGE |
| Unique key | PAYMENT_ID |
| Incremental timestamp | PROCESSED_AT |
| Default lookback window | 1 day |

### Processing Strategy

During the initial execution, the model processes the available source dataset.

During subsequent executions, the model selects records based on the latest processed timestamp in the target table, adjusted by a configurable lookback window.

The following SQL illustrates the incremental filtering pattern.

```sql
{% if is_incremental() %}

WHERE processed_at >= (
    SELECT DATEADD(
        day,
        -{{ var('incremental_lookback_days', 1) }},
        MAX(processed_at)
    )
    FROM {{ this }}
)

{% endif %}
```

This is an illustrative excerpt of the implemented approach.

### Why Use a Lookback Window?

A strict maximum-timestamp filter can miss records that become available around processing boundaries.

The lookback window deliberately reprocesses a recent portion of the source dataset.

The unique payment identifier allows MERGE to update existing records or insert new records without intentionally creating duplicate payment identifiers.

The lookback window does not guarantee recovery of arbitrarily late records with older processing timestamps. Such scenarios may require a controlled backfill or full refresh.

### Observed Incremental Processing Scope

| Execution Scenario | Source Records Selected |
|---|---:|
| Initial full dataset | 309,801 |
| Subsequent unchanged-source execution | 507 |

The incremental selection contained approximately 99.84% fewer records in this test scenario.

This represents reduced source processing scope rather than a measured reduction in execution time or warehouse cost.

---

## 8. Jinja and Dynamic SQL Generation

Jinja is used to make selected transformations reusable and adaptable.

### Dynamic Revenue by Plan

The revenue-by-plan model retrieves available subscription plans and dynamically generates plan-specific revenue expressions.

This avoids manually maintaining a fixed SQL expression for every subscription plan.

### Benefits

- Reduces repetitive SQL.
- Supports changes to available subscription plans.
- Centralizes transformation logic.
- Improves model maintainability.

### Trade-off

Dynamically generated columns can change the output schema when new subscription plans are introduced.

Downstream dashboards and models may require corresponding updates.

---

## 9. Reusable Macros

Macros centralize calculations used across multiple analytical models.

A reusable percentage calculation macro supports metrics such as:

- Payment success rate.
- Payment failure rate.
- Monthly revenue growth.
- Net Revenue Retention.
- Gross Revenue Retention.
- Customer churn rate.

The macro handles denominator protection to avoid division-by-zero errors.

Arithmetic expressions are grouped explicitly to preserve the intended calculation order.

Centralizing these calculations reduces inconsistent metric definitions across models.

---

## 10. Reference Data Using Seeds

A dbt seed provides country-to-region mappings.

| Country | Region |
|---|---|
| USA | North America |
| CANADA | North America |
| UK | Europe |
| GERMANY | Europe |
| INDIA | Asia |

The reference dataset supports customer geography and regional revenue analysis.

Seeds are suitable for small, relatively stable reference datasets that can be maintained through version control.

Larger or frequently changing reference datasets would be better managed through dedicated source tables.

---

## 11. Subscription Snapshots

A timestamp-based dbt snapshot tracks observed changes to subscription records.

### Snapshot Configuration

| Property | Value |
|---|---|
| Strategy | Timestamp |
| Unique key | SUBSCRIPTION_ID |
| Update timestamp | UPDATED_AT |

Snapshots preserve previous observed subscription states when changes are detected during execution.

### Snowflake SCD Type 2 vs. dbt Snapshots

| Snowflake Subscription History | dbt Snapshot |
|---|---|
| Preserves received subscription versions | Captures states observed during snapshot runs |
| Supports late-arriving historical versions | Depends on snapshot execution frequency |
| Derives historical validity intervals | Maintains snapshot validity metadata |
| Primary source for historical revenue analysis | Demonstrates analytical change tracking |

The Snowflake subscription version history is the primary source for historical revenue modeling.

A dbt snapshot can miss intermediate subscription changes that occur between snapshot executions.

The two implementations demonstrate complementary historical tracking approaches rather than interchangeable sources of complete history.

---

## 12. Historical Revenue Modeling

Historical revenue analysis reconstructs subscription states at reporting month-end boundaries.

### Processing Flow

```mermaid
flowchart TD
    A[Gold Subscription History] --> B[stg_subscription_history]
    C[dim_date] --> D[fct_monthly_subscription]
    B --> D
    D --> E[fct_monthly_revenue]
    D --> F[int_customer_monthly_revenue]
    F --> G[int_customer_revenue_movement]
    G --> H[fct_monthly_revenue_retention]
```

### Monthly Subscription Model

The monthly subscription model combines subscription validity intervals with reporting month boundaries.

For each reporting month, it identifies the subscription version valid immediately before the beginning of the following month.

Active subscriptions contribute their monthly recurring revenue.

Cancelled subscriptions contribute zero recurring revenue for periods in which they are inactive.

### Historical Dataset

| Metric | Result |
|---|---:|
| First reporting month | January 2024 |
| Last completed reporting month | November 2026 |
| Subscription-month records | 510,128 |
| Customer-month-currency records | 358,170 |

Only completed reporting months are included in the historical reporting output captured during final validation.

---

## 13. Revenue Movement and Retention

Customer-level monthly revenue is compared with previous reporting periods to identify changes in recurring revenue.

### Revenue Movement Categories

| Category | Definition |
|---|---|
| BASELINE | Revenue present at the beginning of the available reporting history |
| NEW | First observed positive revenue after the baseline |
| EXPANSION | Increase in recurring revenue from an existing active customer |
| CONTRACTION | Decrease in revenue while the customer remains active |
| CHURN | Previously active customer transitions to zero recurring revenue |
| REACTIVATION | Previously inactive customer returns to positive revenue |
| NO_CHANGE | Recurring revenue remains unchanged |
| UNKNOWN_GAP | Missing consecutive reporting history prevents reliable classification |

Window functions are used to compare monthly customer revenue and identify previous observed revenue states.

### Revenue Bridge

The revenue movement model supports reconciliation between opening and closing MRR.

```text
Closing MRR =
    Opening MRR
    + New Revenue
    + Expansion Revenue
    + Reactivation Revenue
    - Contraction Revenue
    - Churned Revenue
```

The formula applies to reporting periods with sufficient consecutive history.

### Retention Metrics

| Metric | Calculation |
|---|---|
| MRR Growth | (Closing MRR - Opening MRR) / Opening MRR |
| NRR | (Opening MRR + Expansion - Contraction - Churn) / Opening MRR |
| GRR | (Opening MRR - Contraction - Churn) / Opening MRR |
| Customer Churn | Churned customers / Opening active customers |

Percentage calculations multiply the resulting ratios by 100.

New customer revenue is excluded from retention calculations because retention measures the performance of the existing customer base.

### Historical Coverage Limitation

The initial subscription history is incomplete for 10,442 cancelled subscriptions, approximately 17.06% of the final distinct subscription population.

For these subscriptions, the earliest available version begins after the original subscription start date.

Consequently:

- Historical active subscription periods may be missing.
- Historical MRR may be understated.
- Churn and contraction events may be underrepresented.
- Retention metrics may be overstated.

The absence of detected consecutive-month gaps does not establish complete initial subscription history.

Historical backfill remains a future enhancement.

---

## 14. Data Quality Testing

dbt tests validate analytical models and business assumptions.

### Generic Tests

| Test | Responsibility |
|---|---|
| unique | Detect duplicate identifiers |
| not_null | Validate required attributes |
| relationships | Validate parent-child relationships |
| accepted_values | Validate permitted categorical values |

### Custom Generic Tests

A reusable non-negative test validates applicable numerical measures.

Failed test records can be persisted in configured audit schemas for investigation.

### Singular Tests

A dedicated historical revenue retention test validates business-level consistency, including:

- Revenue movement reconciliation.
- Retention metric boundaries.
- Consistency between opening and closing revenue.

Testing is integrated into the dbt build workflow.

Passing tests establish compliance with implemented rules, not proof that every possible business scenario has been validated.

---

## 15. Development and Production Environments

Separate dbt environments isolate development transformations from production reporting models.

| Component | Development | Production |
|---|---|---|
| Database | SAAS_ANALYTICS_DB | SAAS_ANALYTICS_DB |
| Schema | DBT_DEV | DBT_PROD |
| Role | DBT_ROLE | DBT_PROD_ROLE |
| Service user | DBT_USER | DBT_PROD_USER |
| Warehouse | TRANSFORM_WH | TRANSFORM_WH |
| Authentication | RSA key pair | RSA key pair |

Both environments have access to the required Silver datasets and Gold subscription history.

Each environment has object creation permissions within its designated analytical schema.

Private keys and actual authentication credentials are excluded from the exported repository.

### Implementation References

- [Development Setup](../snowflake/07_dbt_integration/dbt_setup.sql)
- [Production Setup](../snowflake/07_dbt_integration/dbt_production_setup.sql)
- [Production Validation](../snowflake/07_dbt_integration/dbt_production_validation.sql)

---

## 16. Git-Based Development Workflow

The dbt Cloud managed repository supports version-controlled analytical development.

### Development Workflow

1. Create a feature branch.
2. Develop or modify analytical models.
3. Execute models in the development environment.
4. Run relevant data quality tests.
5. Validate business metrics.
6. Commit changes.
7. Merge changes into the main branch.
8. Execute a production deployment job.
9. Validate production outputs.

The historical revenue analytics implementation followed this feature-branch development workflow.

The project does not implement an automated CI/CD pipeline or independent pull request approval process.

---

## 17. Production Deployment

Two dbt Cloud job configurations were used during implementation.

### Standard Production Pipeline

The standard production job includes:

```bash
dbt source freshness
dbt build
```

Documentation generation is also enabled.

The freshness check provides an upstream data availability gate before analytical model execution.

### One-Time Deployment

A separate production deployment job was configured to execute:

```bash
dbt build
```

This job was used to deploy the final analytical changes after the standard production job reported stale upstream sources.

Freshness gating was disabled for this one-time deployment because the source dataset was intentionally static during final project validation.

This does not resolve source staleness and should not be treated as a recommended permanent production configuration.

Scheduled dbt execution is disabled in the current implementation.

---

## 18. Production Inventory

The final production inventory contains 19 persisted database relations.

| Relation Type | Count |
|---|---:|
| Tables | 12 |
| Views | 7 |
| Total | 19 |

Ephemeral models are not counted as independently persisted database relations.

The production models support the executive revenue, customer retention, and payment performance dashboards.

---

## 19. Production Validation

Production validation includes comparisons across Snowflake and dbt analytical outputs.

| Validation | Result |
|---|---|
| Current MRR reconciliation | Matched |
| Current ARR reconciliation | Matched |
| Active subscription reconciliation | Matched |
| Payment record reconciliation | Matched |
| Payment status reconciliation | Matched |
| Historical monthly revenue reconciliation | No mismatched months |
| Selected development and production historical metrics | Matched |

These checks establish consistency between the available datasets and implemented analytical models.

They do not eliminate the documented historical coverage limitation.

---

## 20. Repository and Reproduction Notes

The dbt directory contains an exported copy of the dbt Cloud managed project.

It includes the project configuration, models, macros, tests, seeds, and snapshots.

The exported project does not contain active Snowflake credentials or a configured local dbt Core profile.

To reproduce the implementation, a new dbt execution environment and valid Snowflake connection must be configured.

The local export is separate from the original dbt Cloud managed repository.

A clean-room deployment of the exported project has not been tested.

---

## 21. Future Enhancements

- Implement automated CI/CD validation.
- Schedule production jobs after successful upstream ingestion.
- Restore freshness gating within an automated pipeline.
- Introduce automated source freshness notifications.
- Complete missing historical subscription coverage.
- Add unit tests for complex revenue movement scenarios.
- Implement controlled historical backfill workflows.
- Expand product engagement and customer lifetime value analytics.

---

[Back to Project Overview](../README.md)
