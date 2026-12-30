
# Technical Implementation

[Back to Project Overview](../README.md)

## 1. Architecture Overview

The platform implements a Medallion Architecture using Azure Data Lake Storage and Snowflake, with dbt Cloud providing downstream analytical transformations.

![Platform Architecture](architecture.png)

### Design Principles

- Preserve raw source records for traceability.
- Separate ingestion, validation, transformation, and reporting.
- Process incremental changes instead of rebuilding entire datasets.
- Maintain historical subscription versions.
- Enforce data quality before analytical consumption.
- Support transactional processing and error recovery.
- Separate compute resources by workload.

---

## 2. Synthetic Data Generation

Python and Faker are used to simulate the operational data of a subscription-based SaaS business.

### Business Entities

| Entity | Format | Historical Records | Final Bronze Records |
|---|---|---:|---:|
| Customers | CSV | 50,000 | 51,800 |
| Plans | CSV | 3 | 3 |
| Subscriptions | CSV | 60,000 | 61,680 |
| Invoices | CSV | 316,133 | 320,133 |
| Payments | JSON | 307,264 | 311,315 |
| Product Usage | Parquet | 1,000,000 | 1,040,000 |
| Support Tickets | JSON | 25,000 | 26,040 |
| **Total** | | **1,758,400** | **1,810,971** |

The historical dataset contained 1,758,400 source records. Subsequent incremental batches added 52,571 records, resulting in a verified Bronze inventory of 1,810,971 records.

Bronze record counts include incremental updates and historical versions, rather than only distinct business entities.

### Subscription Plans

| Plan | Monthly Price |
|---|---:|
| Basic | $29 |
| Professional | $79 |
| Enterprise | $199 |

### Python Components

| Script | Responsibility |
|---|---|
| generate_customers.py | Historical and incremental customer generation |
| generate_saas_data.py | Historical operational dataset generation |
| generate_incremental_data.py | Simulation of incremental business activity |
| upload_to_azure.py | Upload generated files to Azure Storage |

### Incremental Business Events

The incremental generator simulates:

- New customer registrations
- New subscriptions
- Subscription upgrades and downgrades
- Subscription cancellations
- Invoice generation
- Payment attempts and retries
- Product usage events
- Support ticket creation and resolution

Local generator state maintains identifier continuity across incremental batches.

Generated datasets and generator state are excluded from version control.

---

## 3. Azure Data Lake Storage

Azure Data Lake Storage Gen2 acts as the landing zone between source data generation and Snowflake ingestion.

### Storage Configuration

- Hierarchical namespace enabled.
- Private storage containers.
- Secure transfer required.
- Azure CLI authentication for Python uploads.
- Azure Blob Storage SDK for programmatic file transfers.

### Authentication

Python uploads use AzureCliCredential, avoiding hardcoded storage account keys.

Snowflake accesses the landing container through an external stage using temporary SAS credentials with read and list permissions.

A Snowflake storage integration was explored, but the required Azure administrative consent was unavailable. Temporary SAS authentication was used as an alternative.

A fully configured storage integration remains a future enhancement.

---

## 4. Snowflake Environment

### Database

SAAS_ANALYTICS_DB

### Schema Responsibilities

| Schema | Responsibility |
|---|---|
| UTILS | External stages, file formats, validation views, staging tables, procedures, and tasks |
| BRONZE | Raw source records and CDC streams |
| SILVER | Validated business entities and subscription versions |
| GOLD | Revenue aggregates and subscription history |
| AUDIT | Rejected-record auditing |
| DBT_DEV | Development analytical models |
| DBT_PROD | Production analytical models |

Additional dbt audit schemas support the storage of failed test results.

### Compute Separation

| Warehouse | Responsibility |
|---|---|
| INGESTION_WH | Source data ingestion |
| TRANSFORM_WH | Data transformation and dbt processing |
| REPORTING_WH | Dashboard and analytical queries |

The primary warehouses use X-Small configurations with automatic suspension and resumption.

A separate compute warehouse was also used during performance testing.

The environment setup includes a resource monitor configuration for credit usage management.

**Implementation reference:** [Environment Setup](../snowflake/01_environment/environment_setup.sql)

---

## 5. Bronze Layer

The Bronze layer preserves source records before applying business transformations.

### External Stage

UTILS.AZURE_LANDING_STAGE

### File Formats

| File Format | Purpose |
|---|---|
| FF_CSV | Structured CSV datasets |
| FF_JSON | Semi-structured JSON datasets |
| FF_PARQUET | Columnar product usage datasets |

### Raw Tables

| Table | Source Entity |
|---|---|
| RAW_CUSTOMERS | Customers |
| RAW_PLANS | Plans |
| RAW_SUBSCRIPTIONS | Subscriptions |
| RAW_INVOICES | Invoices |
| RAW_PAYMENTS | Payments |
| RAW_PRODUCT_USAGE | Product usage |
| RAW_SUPPORT_TICKETS | Support tickets |

CSV source attributes are initially stored as VARCHAR to defer business-level type conversion until the Silver layer.

JSON and Parquet records are preserved using VARIANT columns.

### Ingestion Metadata

Each raw record includes ingestion metadata for traceability.

| Metadata | Purpose |
|---|---|
| SOURCE_FILE | Original source filename |
| FILE_ROW_NUMBER | Record position within the source file |
| FILE_CHECKSUM | Source file content identifier |
| FILE_MODIFIED_AT | Source file modification timestamp |
| SCAN_TIME | Ingestion scan timestamp |

### Ingestion Strategy

Data is loaded using Snowflake COPY INTO commands.

Snowflake file load history helps prevent previously loaded files from being ingested repeatedly under normal loading conditions.

Business-level duplicate handling is implemented separately in the Silver layer because file-level load tracking does not guarantee unique business records.

The ingestion workflow uses explicit file formats and filename patterns to distinguish historical and incremental datasets.

**Implementation reference:** [Bronze Ingestion](../snowflake/02_bronze/bronze_ingestion.sql)

---

## 6. Silver Layer

The Silver layer contains validated, typed, and deduplicated business records.

### Core Transformations

- VARCHAR and VARIANT extraction.
- Numeric and date conversion using safe conversion functions.
- Mandatory field validation.
- Business identifier format validation.
- Referential integrity checks.
- Duplicate record handling.
- Timestamp normalization.
- Latest-record selection.
- Rejected-record auditing.

### Validation Framework

Validation views are defined in the UTILS schema.

Each entity has dedicated validation rules that classify records as valid or invalid.

Valid records are eligible for insertion or updates in Silver.

Invalid records are written to audit tables with rejection reasons and source metadata.

### Entity-Specific Processing

| Entity | Processing Strategy |
|---|---|
| Customers | Business key deduplication and latest-record updates |
| Plans | Reference data validation and upsert |
| Subscriptions | Latest-state upsert and historical version preservation |
| Invoices | Invoice validation and upsert |
| Payments | Payment-attempt validation and upsert |
| Product Usage | Insert-only processing by event identifier |
| Support Tickets | Updates based on resolution timestamps and ingestion metadata |

Snowflake primary and foreign key declarations on standard tables are informational. Referential integrity is therefore validated explicitly through SQL logic and data quality tests.

**Implementation reference:** [Silver Layer SQL](../snowflake/03_silver/)

---

## 7. Change Data Capture

Incremental processing is implemented using seven append-only Snowflake Streams.

Streams capture newly inserted Bronze records after the initial historical load.

### CDC Workflow

1. Generate an incremental business dataset.
2. Upload the files to Azure Storage.
3. Execute COPY INTO to ingest the files into Bronze.
4. Capture newly inserted records through Streams.
5. Transfer stream records into staging tables.
6. Validate and deduplicate the staged records.
7. Merge valid records into Silver.
8. Write invalid records to audit tables.
9. Clear the processed staging records.
10. Commit the transaction.

### Stream Behavior

A SELECT operation against a Stream does not advance its offset.

The offset advances when a consuming DML transaction commits successfully.

If the transaction fails and rolls back, its changes are not committed and the stream offset is preserved.

This allows failed processing to be retried without intentionally discarding unprocessed stream records.

### Business Key Deduplication

ROW_NUMBER is used to select the appropriate record for each business identifier before MERGE operations.

Ordering criteria depend on the entity and include:

- Business update timestamp
- Ingestion scan timestamp
- Source filename
- Source file row number

Subscription processing uses business update timestamps to distinguish historical versions from the latest subscription state.

**Implementation references:**

- [Bronze Streams](../snowflake/02_bronze/bronze_streams.sql)
- [Incremental Processing](../snowflake/04_incremental_processing/)

---

## 8. Transactional Stored Procedures

Seven SQL stored procedures implement entity-specific incremental processing.

| Procedure | Responsibility |
|---|---|
| SP_PROCESS_CUSTOMERS | Customer changes |
| SP_PROCESS_PLANS | Plan changes |
| SP_PROCESS_SUBSCRIPTIONS | Subscription changes and versions |
| SP_PROCESS_INVOICES | Invoice changes |
| SP_PROCESS_PAYMENTS | Payment changes |
| SP_PROCESS_PRODUCT_USAGE | Product usage events |
| SP_PROCESS_SUPPORT_TICKETS | Support ticket changes |

### Transaction Design

Each entity procedure follows a transactional processing pattern.

```sql
BEGIN TRANSACTION;

-- Consume stream records into staging.

-- Validate and deduplicate records.

-- Merge valid records into Silver.

-- Insert invalid records into audit tables.

-- Remove processed staging records.

COMMIT;
```

The actual procedures include exception handling that rolls back the transaction and raises the error when processing fails.

The example above illustrates the processing pattern rather than executable implementation code.

### Failure Handling

Controlled failure injection was used to validate transactional rollback behavior in the customer processing workflow.

The transaction design protects against partially committed changes within an individual entity procedure.

The entire multi-entity task graph is not a single transaction. Previously successful entity transactions remain committed if a downstream task fails.

---

## 9. Task Orchestration

Snowflake Tasks coordinate the execution of incremental processing procedures.

The task graph contains one root task and seven entity-processing tasks.

```mermaid
flowchart TD
    A[Pipeline Root] --> B[Customers]
    A --> C[Plans]
    B --> D[Subscriptions]
    C --> D
    B --> E[Support Tickets]
    D --> F[Invoices]
    D --> G[Product Usage]
    F --> H[Payments]
```

### Dependency Management

| Entity | Required Parent Processing |
|---|---|
| Customers | Pipeline root |
| Plans | Pipeline root |
| Subscriptions | Customers and plans |
| Invoices | Subscriptions |
| Payments | Invoices |
| Product Usage | Subscriptions |
| Support Tickets | Customers |

The graph ensures that required parent entities are processed before their dependent datasets.

Independent branches can execute without waiting for unrelated branches to complete.

### Execution Strategy

The root task is manually triggered after incremental Bronze ingestion.

Child tasks execute according to their configured dependencies.

Scheduled root execution is disabled in the current implementation.

If a parent task fails, its dependent tasks do not proceed through the normal successful execution path.

**Implementation reference:** [Task Graph](../snowflake/05_orchestration/task_graph.sql)

---

## 10. Slowly Changing Dimension Type 2

Subscription attributes change throughout the customer lifecycle.

Maintaining only the latest subscription record would remove information required for historical revenue analysis.

The platform separates current subscription state from captured and reconstructed historical subscription versions.

### Current and Historical Storage

| Object | Responsibility |
|---|---|
| SILVER.SUBSCRIPTIONS | Latest subscription state |
| SILVER.SUBSCRIPTION_VERSIONS | Original captured subscription versions |
| SILVER.INVOICES | Validated invoice evidence supporting historical reconstruction |
| GOLD.DIM_SUBSCRIPTION_HISTORY | Derived SCD Type 2 history containing captured and reconstructed versions |

### Version Management

Captured subscription versions are identified using:

- SUBSCRIPTION_ID
- UPDATED_AT

The current Silver subscription record is updated only when the incoming version is newer.

An older, late-arriving version can still be inserted into the historical version table without replacing the latest subscription state.

### Historical Subscription Reconstruction

The original synthetic historical dataset represented initially cancelled subscriptions using their cancellation dates as version timestamps, leaving their earlier active states unavailable in the captured subscription history.

This affected historical MRR, churn, contraction, and retention calculations.

The original Gold subscription history view was corrected using known synthetic source generation rules and matching historical invoice evidence.

The reconstruction process:

- Identifies eligible initially cancelled subscriptions.
- Validates subscription start and cancellation dates.
- Verifies historical source filename metadata.
- Matches initial invoice evidence against subscription business attributes.
- Excludes subscriptions with conflicting invoice evidence.
- Excludes same-day cancellations without positive-length active intervals.
- Reconstructs eligible initial active subscription versions.
- Combines reconstructed versions with the original captured versions.

The correction preserves the original Bronze and Silver records.

### SCD Type 2 Attributes

| Attribute | Purpose |
|---|---|
| SUBSCRIPTION_SK | Deterministic surrogate key identifying an individual historical version |
| VALID_FROM | Beginning of version validity |
| VALID_TO | Exclusive end of version validity |
| IS_CURRENT | Indicates the latest known subscription version |
| VERSION_ORIGIN | Distinguishes CAPTURED and RECONSTRUCTED versions |

The history view uses LEAD() to derive validity intervals from chronologically ordered subscription versions.

A NULL VALID_TO identifies the latest version.

IS_CURRENT identifies the latest subscription version rather than whether the subscription is commercially active. A cancelled subscription can therefore have IS_CURRENT = TRUE.

### Version Provenance

| Origin | Description |
|---|---|
| CAPTURED | Original subscription version received from the source |
| RECONSTRUCTED | Initial active subscription state inferred from supporting evidence |

Reconstructed versions are evidence-based historical states rather than original captured source events.

### Illustrative Example

| Subscription | Plan | Monthly Amount | Valid From | Valid To | Current |
|---|---|---:|---|---|---|
| SUB10001 | Basic | $29 | Jan 1 | Mar 15 | No |
| SUB10001 | Professional | $79 | Mar 15 | Jun 10 | No |
| SUB10001 | Enterprise | $199 | Jun 10 | NULL | Yes |

This example illustrates the SCD Type 2 design and is not an extracted project record.

### Late-Arriving Versions

When an intermediate historical version arrives late, the history view recalculates validity intervals using the available subscription versions.

Late-arriving versions and corrected invoice evidence may also change historical reconstruction eligibility.

This supports historical correction without replacing the latest subscription state with an older version.

### Final History Inventory

| Metric | Records |
|---|---:|
| Captured subscription versions | 61,680 |
| Reconstructed initial active versions | 10,442 |
| Total subscription history versions | 72,122 |
| Distinct subscriptions | 61,200 |
| Unique surrogate keys | 72,122 |
| Historical non-current versions | 10,922 |
| Current versions | 61,200 |

### Historical Integrity Validation

The corrected subscription history was validated for:

- Subscription version uniqueness.
- Surrogate key uniqueness.
- Exactly one current version per subscription.
- Valid and continuous validity intervals.
- Current flag consistency.
- Version provenance.
- Preservation of original captured versions.
- Consistency with current Silver subscription records.
- Current revenue reconciliation.

The correction improves historical analytical coverage while preserving the current subscription state.

Historical reconstruction depends on the documented synthetic source generation rules and supporting invoice evidence. It does not guarantee complete knowledge of every historical subscription event.

**Implementation reference:** [Subscription History SCD2](../snowflake/06_gold/subscription_history_scd2.sql)

Further reconstruction details and validation results are available in [Data Quality and Recovery](data_quality_and_recovery.md).

---

## 11. Snowflake Dynamic Tables

Dynamic Tables maintain automatically refreshed revenue aggregations.

### Revenue Aggregation Chain

```mermaid
flowchart TD
    A[SILVER.SUBSCRIPTIONS] --> B[GOLD.DT_PLAN_REVENUE]
    B --> C[GOLD.DT_COMPANY_REVENUE]
```

### DT_PLAN_REVENUE

Aggregates active subscription metrics by subscription plan.

The model provides plan-level subscription counts and recurring revenue.

### DT_COMPANY_REVENUE

Aggregates company-level metrics from the upstream plan revenue Dynamic Table.

Metrics include:

- Total active subscriptions
- Total Monthly Recurring Revenue
- Total Annual Recurring Revenue
- Average revenue per active subscription

### Refresh Configuration

| Dynamic Table | Target Lag | Refresh Mode |
|---|---|---|
| DT_PLAN_REVENUE | DOWNSTREAM | INCREMENTAL |
| DT_COMPANY_REVENUE | 5 minutes | INCREMENTAL |

Both Dynamic Tables use TRANSFORM_WH.

The upstream table refreshes according to downstream requirements.

The five-minute target lag represents a freshness objective rather than a guaranteed refresh SLA.

Automatic refresh behavior was validated after incremental subscription processing.

**Implementation reference:** [Dynamic Tables](../snowflake/06_gold/dynamic_tables.sql)

---

## 12. Snowflake and dbt Integration

Snowflake and dbt perform complementary responsibilities.

| Snowflake | dbt |
|---|---|
| Raw data ingestion | Analytical transformations |
| Incremental CDC processing | Modular staging and intermediate models |
| Transactional business record updates | Dimensional and fact models |
| Subscription version preservation | Historical revenue analytics |
| Automatically refreshed revenue aggregates | Incremental analytical models |
| Rejected-record auditing | Automated model tests and documentation |

Dynamic Tables provide automatically refreshed current revenue aggregates.

dbt consumes Silver datasets and Gold subscription history to build tested analytical models for reporting.

Snowsight dashboards use the production dbt models.

### Controlled Historical Revenue Recovery

Following the historical subscription correction, dbt Cloud execution was unavailable.

Three existing production fact tables were refreshed directly in Snowflake using the existing dbt transformation logic:

- FCT_MONTHLY_SUBSCRIPTION
- FCT_MONTHLY_REVENUE
- FCT_MONTHLY_REVENUE_RETENTION

The recovery used INSERT OVERWRITE statements within a single transaction under DBT_PROD_ROLE, preserving existing table objects, ownership, access permissions, and dashboard dependencies.

Revenue reconciliation and historical retention validation were performed before committing the transaction.

The reusable dbt percentage calculation macro was also corrected to reduce intermediate numeric rounding errors.

The original dbt models remain the canonical analytical transformation definitions. The native Snowflake recovery workflow is a controlled maintenance procedure rather than a replacement for dbt deployment.

The complete dbt test suite was not rerun through dbt Cloud after this recovery.

**Implementation reference:** [Retention Model Recovery](../snowflake/08_validation_and_optimization/retention_model_refresh.sql)

Detailed dbt implementation is documented separately.

---

## 13. Engineering Decisions and Trade-offs

| Decision | Rationale | Trade-off |
|---|---|---|
| Medallion Architecture | Separate raw, validated, and analytical data | Additional storage and processing layers |
| VARCHAR and VARIANT in Bronze | Preserve raw records before business validation | Requires downstream type conversion |
| Append-only Streams | Capture newly ingested source records | Stream retention and staleness require monitoring |
| Transactional MERGE | Support incremental inserts and updates | More complex processing logic |
| Task dependency graph | Maintain parent-child processing order | Requires failure monitoring and dependency management |
| SCD Type 2 history | Support point-in-time subscription analysis | Historical version management and validity interval complexity |
| Evidence-based historical reconstruction | Recover eligible missing initial subscription states without modifying source records | Depends on synthetic source assumptions and supporting invoice evidence |
| Transactional production recovery | Refresh existing analytical tables when dbt execution is unavailable | Requires existing production objects and consistency with canonical dbt logic |
| Dynamic Tables | Automatically maintain current revenue aggregates | Refresh compute usage |
| Separate dbt environments | Isolate development from production models | Additional roles and environment configuration |
| Temporary SAS credentials | Enable Azure stage access without administrative consent | Requires credential renewal |
| Manual batch execution | Simplify controlled portfolio testing | Not a fully automated production pipeline |

---

## 14. Current Implementation Boundaries

The platform demonstrates an end-to-end batch and incremental data engineering workflow.

The following capabilities remain future enhancements:

- Automated file ingestion using Snowpipe.
- Fully configured Azure storage integration.
- Scheduled end-to-end pipeline execution.
- Automated orchestration between Snowflake and dbt.
- CI/CD deployment workflows.
- Operational alerting and monitoring.
- Complete historical subscription lifecycle event generation at the source.
- Preservation of all valid historical versions during initial Silver processing.
- Automated regression tests for historical reconstruction and percentage calculation precision.
- Reproducible dbt execution independent of the original dbt Cloud account.

The exported Snowflake worksheets contain development, implementation, testing, validation, and recovery operations. They require review before execution and are not a fully automated deployment framework.

---

[Back to Project Overview](../README.md)
