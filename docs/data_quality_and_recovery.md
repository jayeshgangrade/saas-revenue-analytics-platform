
# Data Quality and Recovery

[Back to Project Overview](../README.md)

## 1. Overview

Data quality is enforced throughout the SaaS Revenue & Customer Intelligence Platform, from raw data ingestion to analytical reporting.

The validation framework is designed to prevent invalid records from entering analytical datasets, preserve rejected records for investigation, and support controlled recovery without compromising data integrity.

### Key Achievements

- Implemented entity-specific validation across seven business entities.
- Preserved rejected records with source metadata and rejection reasons.
- Validated transactional rollback through controlled failure injection.
- Diagnosed a timezone-related validation failure affecting 1,415 records.
- Reprocessed affected records and verified business key and subscription version completeness for the recovery scope.
- Reconciled revenue and payment metrics across Snowflake and dbt.

---

## 2. Data Quality Framework

Data quality controls operate at multiple stages of the pipeline.

```mermaid
flowchart TD
    A[Source Files] --> B[Bronze Raw Tables]
    B --> C[Validation Views]
    C --> D{Record Valid?}
    D -->|Yes| E[Deduplication]
    E --> F[Silver Tables]
    D -->|No| G[Audit Tables]
    G --> H[Root Cause Investigation]
    H --> I[Controlled Recovery]
    I --> C
    F --> J[Gold and dbt Models]
    J --> K[Data Quality Tests]
    K --> L[Reconciliation]
    L --> M[Business Dashboards]
```

### Validation Layers

| Layer | Quality Controls |
|---|---|
| Source | Identifier continuity and structured file generation |
| Bronze | File load tracking and ingestion metadata |
| Silver | Type conversion, business validation, deduplication, and relationship checks |
| Audit | Rejected-record preservation and rejection reasons |
| Gold | Subscription history integrity and revenue reconciliation |
| dbt | Generic tests, custom tests, singular tests, and source freshness |
| Reporting | Cross-layer business metric reconciliation |

---

## 3. Record-Level Validation

Dedicated validation views in the UTILS schema evaluate incoming records before Silver processing.

### Validation Categories

| Category | Purpose |
|---|---|
| Mandatory fields | Identify missing required attributes |
| Data types | Detect invalid numeric, date, and timestamp values |
| Identifier formats | Validate business identifier patterns |
| Business rules | Detect values that violate defined business conditions |
| Referential integrity | Verify required parent records exist |
| Duplicate handling | Prevent repeated business identifiers in current-state tables |
| Temporal consistency | Validate relevant dates and timestamps |

Safe conversion functions are used to identify invalid values without unnecessarily terminating the entire transformation.

Validation rules classify records as valid or assign a rejection reason.

The framework records the first applicable validation failure rather than necessarily identifying every issue in a single pass.

---

## 4. Entity-Level Quality Controls

| Entity | Representative Validation Focus |
|---|---|
| Customers | Customer identifiers, required attributes, signup dates |
| Plans | Plan identifiers and pricing attributes |
| Subscriptions | Customer and plan relationships, subscription dates, status, and version timestamps |
| Invoices | Subscription relationships, invoice dates, and amounts |
| Payments | Invoice relationships, payment dates, amounts, and statuses |
| Product Usage | Event identifiers, subscription relationships, and event timestamps |
| Support Tickets | Customer relationships, ticket status, and resolution timestamps |

Validation logic is implemented according to each entity's business requirements.

Snowflake primary and foreign key declarations on standard tables are informational. Explicit validation logic is therefore required to enforce business relationships.

---

## 5. Duplicate Record Management

The platform distinguishes between file-level duplication and business-level duplication.

### File-Level Duplication

Snowflake COPY INTO load history helps prevent previously loaded files from being ingested repeatedly under normal loading conditions.

However, different source files can contain the same business identifiers.

### Business-Level Duplication

Business-level duplicate handling uses window functions and entity-specific ordering rules.

ROW_NUMBER identifies the appropriate record before MERGE processing.

Ordering attributes include:

- Business update timestamps.
- Ingestion scan timestamps.
- Source filenames.
- Source file row numbers.

Subscription history uses a combination of SUBSCRIPTION_ID and UPDATED_AT to preserve distinct historical versions.

Product usage events use insert-only processing based on unique event identifiers.

---

## 6. Rejected-Record Auditing

Invalid records are preserved in audit tables rather than silently discarded.

### Audit Information

Rejected records retain relevant information such as:

- Original source attributes or raw payload.
- Business identifiers.
- Source filename.
- File row number.
- Ingestion metadata.
- Validation failure reason.
- Rejection timestamp.

### Benefits

- Supports root cause analysis.
- Identifies affected source files and business records.
- Enables controlled data recovery.
- Preserves evidence of historical processing failures.
- Helps distinguish source data issues from transformation defects.

Original audit records are retained after recovery to preserve traceability.

---

## 7. Transactional Processing and Failure Handling

Incremental stored procedures use transactions to protect the consistency of individual entity-processing operations.

### Transaction Boundary

Each entity transaction includes:

1. Consuming records from the corresponding Stream into staging.
2. Validating and deduplicating staged records.
3. Merging valid records into Silver.
4. Writing rejected records into audit tables.
5. Removing processed staging records.
6. Committing the transaction.

If processing fails, exception handling rolls back the transaction and raises the error.

### Stream Offset Protection

A Stream's offset advances when its consuming transaction commits successfully.

A failed transaction that rolls back does not permanently consume the affected Stream records.

This supports retrying failed entity processing.

### Controlled Failure Injection

A dedicated customer-processing test procedure was used to introduce a controlled failure.

The test validated that transactional rollback prevented the failed processing operation from leaving partially committed changes.

### Transaction Boundary Limitation

Each entity procedure has its own transaction.

The entire task graph is not a single atomic transaction. If a downstream task fails, previously committed upstream entity changes remain committed.

---

## 8. Engineering Case Study: Timezone-Related Data Failure

### Incident Summary

During incremental processing, valid source records were rejected because of inconsistent date comparisons between UTC-generated source data and the Snowflake session timezone.

The issue affected multiple related business entities.

### Affected Records

| Entity | Rejected Records |
|---|---:|
| Customers | 200 |
| Subscriptions | 171 |
| Invoices | 500 |
| Payments | 503 |
| Product Usage | 41 |
| **Total** | **1,415** |

The counts represent rejected records associated with the incident, not necessarily distinct business identifiers or individual target-table inserts.

### Business Impact

The rejected records prevented affected business activity from being fully represented in downstream datasets.

Potential analytical impacts included:

- Missing customer records.
- Incomplete subscription activity.
- Missing invoice and payment records.
- Incomplete product usage reporting.
- Inaccurate downstream revenue and operational metrics.

---

## 9. Root Cause Analysis

The source generation process used UTC-based dates.

Some Snowflake validation rules compared source dates against CURRENT_DATE(), which depends on the session timezone.

Around a UTC date boundary, the source date could already represent the next calendar day while the Snowflake session remained on the previous calendar day.

### Illustrative Example

| Attribute | Value |
|---|---|
| UTC timestamp | December 16, 02:00 |
| Pacific local timestamp | December 15, 18:00 |
| Source business date | December 16 |
| Session CURRENT_DATE | December 15 |
| Validation result | Incorrect future-date rejection |

The example illustrates the timezone boundary condition rather than reproducing an exact incident record.

### Dependency Impact

Rejected customer records also affected dependent entities.

For example, a valid subscription could fail referential validation if its associated customer had already been rejected.

```mermaid
flowchart TD
    A[UTC and Session Date Mismatch] --> B[Customer Validation Failure]
    B --> C[Missing Customer in Silver]
    C --> D[Subscription Validation Failure]
    D --> E[Missing Subscription in Silver]
    E --> F[Invoice Validation Failure]
    E --> G[Product Usage Validation Failure]
    F --> H[Payment Validation Failure]
```

This diagram illustrates how upstream validation failures can propagate through dependent datasets.

Not every rejected record necessarily failed for the same immediate validation reason.

---

## 10. Corrective Action

A reusable UTC date function was introduced in the UTILS schema.

### UTC Date Standardization

```sql
CREATE OR REPLACE FUNCTION UTILS.FN_CURRENT_UTC_DATE()
RETURNS DATE
AS
$$
    TO_DATE(CONVERT_TIMEZONE('UTC', CURRENT_TIMESTAMP()))
$$;
```

The function provides a consistent UTC calendar date for relevant validation rules.

The affected validation views were updated to use the standardized UTC date instead of session-dependent date comparisons.

### Updated Validation Areas

- Customers.
- Subscriptions.
- Invoices.
- Payments.

The product usage recovery was included because affected records also depended on upstream subscription availability.

Existing validation view grants were preserved during the corrective changes.

### Timestamp Normalization

A separate timestamp parsing function supports the normalization of incoming timestamp values.

The function handles timezone-aware source timestamps and converts them into UTC-based timestamp representations.

Together, timestamp normalization and UTC date standardization reduce inconsistent temporal comparisons across the pipeline.

---

## 11. Controlled Data Recovery

The recovery workflow reused original Bronze records rather than generating replacement business data.

### Recovery Strategy

1. Identify the rejected records associated with the incident.
2. Locate their original Bronze records using source metadata.
3. Populate the relevant staging tables.
4. Execute the corrected entity-processing procedures.
5. Recover parent entities before dependent entities.
6. Verify affected business identifiers and subscription versions.
7. Reconcile downstream analytical metrics.

### Recovery Dependency Order

```mermaid
flowchart TD
    A[Recover Customers] --> B[Recover Subscriptions]
    B --> C[Recover Invoices]
    B --> D[Recover Product Usage]
    C --> E[Recover Payments]
    D --> F[Final Validation]
    E --> F
```

Existing MERGE logic and business key handling were reused during recovery.

This reduced the need for separate manual insertion logic and helped maintain consistency with the normal processing workflow.

### Why Preserve the Original Audit Records?

Removing historical rejection records would eliminate evidence of the incident.

The original audit records were retained so that the initial failure remained traceable after the corrective action.

The audit tables therefore contain historical rejection events, not exclusively records that are currently missing from Silver.

---

## 12. Recovery Results

| Metric | Result |
|---|---:|
| Incident-related rejected records reprocessed | 1,415 |
| Affected business keys still missing | 0 |
| Affected subscription versions still missing | 0 |
| Post-recovery health checks | 14 |
| Violations reported by those health checks | 0 |
| Original audit records | Preserved |

The recovery validation confirmed that affected business identifiers and subscription versions were represented in the corrected datasets.

The result does not imply that every rejected source row generated a separate insert or update.

Duplicate handling and existing target records can influence the number of physical database changes.

A new incremental batch specifically generated at another UTC date boundary was not tested after the correction.

---

## 13. Final Data Quality Validation

Final project validation was performed after the incremental processing and analytical implementation.

### Business Key Validation

Seven business entities were checked for duplicate business identifiers.

| Validation | Result |
|---|---|
| Customers | No duplicates detected |
| Plans | No duplicates detected |
| Subscriptions | No duplicates detected |
| Invoices | No duplicates detected |
| Payments | No duplicates detected |
| Product Usage | No duplicates detected |
| Support Tickets | No duplicates detected |

### Referential Integrity

Nine relationship checks were performed across the business datasets.

No relationship violations were reported in the final validation.

### Subscription History Integrity

Five integrity checks evaluated the SCD Type 2 subscription history.

The checks covered:

- One current version per subscription.
- Unique historical surrogate keys.
- Valid historical interval boundaries.
- Consistency between current-record indicators and validity dates.
- Presence of current subscription history records.

No violations were reported.

These checks validate the structure of the available history, not whether every historical business event was originally captured.

---

## 14. Stream and Task Health

### Stream Validation

| Validation | Final Observed Result |
|---|---|
| Pending Stream changes | None reported |
| Stale Streams | None reported |

### Task Configuration

The pipeline root task was suspended to prevent scheduled execution.

Dependent processing tasks were configured for execution through the task graph when manually triggered.

The final review checked task configuration and Stream health.

A comprehensive review of the complete task execution history was not performed during final validation.

---

## 15. Cross-Layer Revenue Reconciliation

Current recurring revenue metrics were compared across:

- Snowflake Silver subscription records.
- Gold company revenue Dynamic Table.
- dbt production customer revenue fact model.

### Final Current Revenue Metrics

| Metric | Value |
|---|---:|
| Active subscriptions | 50,310 |
| Monthly Recurring Revenue | $3,198,940 |
| Annual Recurring Revenue | $38,387,280 |

The available current revenue outputs reconciled across the analytical layers.

### Historical Revenue Reconciliation

Historical monthly recurring revenue was compared across:

- Monthly subscription fact model.
- Monthly revenue fact model.
- Monthly revenue retention fact model.

No mismatched reporting months were returned by the reconciliation query.

Reconciliation establishes consistency between the models, but does not independently establish historical source completeness.

---

## 16. Payment Reconciliation

Payment metrics were reconciled across:

- SILVER.PAYMENTS
- DBT_PROD.FCT_PAYMENTS
- DBT_PROD.FCT_PAYMENT_PERFORMANCE

### Validation Scope

- Total payment-attempt records.
- Successful payment-attempt counts.
- Failed payment-attempt counts.
- Consistency of aggregated payment metrics.

The final payment record inventory contained 311,315 payment attempts.

The compared payment counts and status aggregates matched across the validated models.

Payment retries are represented as separate payment attempts.

---

## 17. dbt Data Quality Controls

dbt provides an additional validation layer for analytical models.

### Implemented Controls

- Unique identifier tests.
- Mandatory field tests.
- Relationship tests.
- Accepted-value tests.
- Custom non-negative numerical tests.
- Historical revenue retention reconciliation tests.
- Source freshness monitoring.

Selected failed test records can be persisted in audit schemas for investigation.

The final one-time production deployment was executed without freshness gating after the standard job reported stale upstream sources.

This was a controlled deployment decision for the static project dataset, not a resolution of source staleness.

Further implementation details are available in the [dbt Implementation](dbt_implementation.md) document.

---

## 18. Known Historical Data Limitation

Although structural and reconciliation checks passed, initial subscription history remains incomplete for 10,442 cancelled subscriptions.

These subscriptions lack some historical active-state versions preceding their first available cancelled-state version.

### Analytical Impact

- Historical MRR may be understated.
- Historical churn may be underrepresented.
- Revenue contraction may be underrepresented.
- Retention metrics may be overstated.

This limitation is separate from the timezone-related recovery incident.

The timezone recovery restored affected records already available in Bronze. It did not reconstruct historical versions that were absent from the original source dataset.

Completing historical subscription coverage requires a separate backfill process.

---

## 19. Engineering Lessons

### Standardize Timezone Semantics

Source generation, timestamp normalization, and date validation should use consistent timezone definitions.

### Validate Parent Entities First

Upstream validation failures can propagate through dependent datasets.

Dependency-aware orchestration is important during both normal processing and recovery.

### Preserve Raw Data

Retaining original Bronze records enables controlled reprocessing without requiring replacement source files.

### Preserve Audit History

Historical rejection records provide valuable evidence for troubleshooting and operational analysis.

### Design for Reprocessing

Business key deduplication and MERGE-based processing support controlled recovery while reducing duplicate-record risk.

### Distinguish Consistency from Completeness

Successful reconciliation demonstrates agreement between datasets.

It does not prove that every historical business event was captured.

---

## 20. Implementation References

| SQL Reference | Responsibility |
|---|---|
| [Silver Validation](../snowflake/03_silver/) | Entity-level validation and transformation |
| [Incremental Processing](../snowflake/04_incremental_processing/) | Transactional processing and deduplication |
| [Task Graph](../snowflake/05_orchestration/task_graph.sql) | Dependency-based orchestration |
| [Data Reconciliation](../snowflake/08_validation_and_optimization/data_reconciliation.sql) | Data consistency validation |
| [Timezone Testing](../snowflake/08_validation_and_optimization/time_zone_testing.sql) | Timezone behavior investigation |
| [Timezone Fix and Data Recovery](../snowflake/08_validation_and_optimization/timezone_fix_and_data_recovery.sql) | Corrective changes and recovery |
| [Final Project Validation](../snowflake/08_validation_and_optimization/final_project_validation.sql) | Final integrity and reconciliation checks |
| [Historical Revenue Validation](../snowflake/08_validation_and_optimization/historical_revenue_validation.sql) | Historical analytical validation |

---

## 21. Future Enhancements

- Automated data quality monitoring and notifications.
- Rejection-rate thresholds by business entity.
- Automated recovery status tracking.
- Dedicated replay and backfill workflows.
- Automated timezone boundary regression tests.
- Comprehensive task execution monitoring.
- Historical subscription coverage validation.
- CI/CD integration for data quality checks.

---

[Back to Project Overview](../README.md)
