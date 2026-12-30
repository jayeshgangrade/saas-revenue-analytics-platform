
# Setup and Reproduction Guide

[Back to Project Overview](../README.md)

## 1. Overview

This guide describes the environment configuration and implementation sequence for the SaaS Revenue & Customer Intelligence Platform.

The repository contains Python scripts, Snowflake SQL worksheets, an exported dbt Cloud project, architecture documentation, and dashboard screenshots.

**Important:** A clean-room deployment from this repository has not been tested. The exported SQL worksheets contain development, implementation, testing, validation, and recovery operations. Review individual statements before execution rather than running every worksheet sequentially.

---

## 2. Prerequisites

| Requirement | Purpose |
|---|---|
| Python 3 | Synthetic data generation and Azure uploads |
| Git | Version control |
| Azure CLI | Azure authentication |
| Azure subscription | Cloud storage resources |
| Azure Data Lake Storage Gen2 | Source data landing zone |
| Snowflake account | Data ingestion and processing |
| dbt Cloud account | Analytical transformation and deployment |
| VS Code or another editor | Local development |

Cloud services may incur charges depending on account configuration, usage, and available trial credits.

---

## 3. Repository Structure

```text
saas-revenue-analytics-platform/
├── data_generator/
├── snowflake/
├── dbt/
├── docs/
├── requirements.txt
├── .gitignore
└── README.md
```

Open a terminal in the repository root before executing local commands.

---

## 4. Python Environment

Create an isolated Python virtual environment.

### macOS and Linux

```bash
python3 -m venv .venv
source .venv/bin/activate
```

### Windows PowerShell

```powershell
python -m venv .venv
.venv\Scripts\Activate.ps1
```

Install the project dependencies.

```bash
python -m pip install --upgrade pip
pip install -r requirements.txt
```

The Python dependencies support synthetic data generation, data manipulation, Parquet processing, Azure authentication, and file uploads.

---

## 5. Azure Storage Configuration

### Storage Resources

Create or configure the following Azure resources:

- Resource group.
- Storage account with hierarchical namespace enabled.
- Private landing container named landing.
- Secure transfer enabled.

The landing container stores historical and incremental source files.

### Azure Authentication

Authenticate using Azure CLI.

```bash
az login
```

Confirm the selected Azure subscription.

```bash
az account show
```

The authenticated identity requires appropriate Azure Storage data permissions, such as Storage Blob Data Contributor, to upload source files.

### Environment Variables

Configure the storage account and container names locally.

For macOS and Linux:

```bash
export AZURE_STORAGE_ACCOUNT="your_storage_account"
export AZURE_CONTAINER_NAME="landing"
```

For Windows PowerShell:

```powershell
$env:AZURE_STORAGE_ACCOUNT="your_storage_account"
$env:AZURE_CONTAINER_NAME="landing"
```

The Python upload utility uses Azure CLI credentials instead of hardcoded storage account keys.

The exported environment-variable-based upload configuration should be validated against the target Azure environment before executing the full generation workflow.

---

## 6. Snowflake Environment Configuration

Review the environment setup worksheet.

[Environment Setup SQL](../snowflake/01_environment/environment_setup.sql)

### Database

SAAS_ANALYTICS_DB

### Core Schemas

- UTILS
- BRONZE
- SILVER
- GOLD
- AUDIT

The dbt development, production, and associated audit schemas are configured during the dbt integration phase.

### Primary Warehouses

| Warehouse | Purpose |
|---|---|
| INGESTION_WH | Raw data ingestion |
| TRANSFORM_WH | Transformation workloads |
| REPORTING_WH | Analytical queries and dashboards |

The primary warehouses use X-Small sizing, automatic suspension, and automatic resumption.

Review the resource monitor configuration and adjust credit limits according to the available Snowflake budget.

---

## 7. Azure External Stage

Snowflake accesses Azure source files through an external stage.

### Stage

UTILS.AZURE_LANDING_STAGE

### Authentication

The implemented project uses temporary Azure SAS credentials with read and list permissions.

Generate an appropriate SAS credential for the landing container and configure the external stage using the placeholders in the environment setup worksheet.

Never commit actual SAS credentials to Git.

### File Formats

The platform uses three named file formats:

| File Format | Source Format |
|---|---|
| FF_CSV | CSV |
| FF_JSON | JSON |
| FF_PARQUET | Parquet |

Review the Bronze ingestion worksheet for the complete file format and ingestion configuration.

### Stage Verification

After configuring the external stage and uploading a test file, verify connectivity.

```sql
USE DATABASE SAAS_ANALYTICS_DB;

LIST @UTILS.AZURE_LANDING_STAGE;
```

A successful LIST operation confirms that Snowflake can access the available staged files.

Temporary SAS credentials require renewal when they expire.

A fully configured Snowflake storage integration is a future enhancement.

---

## 8. Historical Data Generation

The Python data generation scripts are located in:

```text
data_generator/
├── generate_customers.py
├── generate_saas_data.py
├── generate_incremental_data.py
└── upload_to_azure.py
```

### Historical Generation Sequence

1. Review the customer generation script and its output configuration.
2. Generate the historical customer dataset.
3. Review the operational SaaS data generation script.
4. Generate plans, subscriptions, invoices, payments, product usage, and support tickets.
5. Confirm that the expected files were generated.
6. Upload the files to the Azure landing container.

The original historical dataset contained 1,758,400 source records across seven business entities. Subsequent incremental batches added 52,571 records, bringing the verified Bronze ingestion inventory to 1,810,971 source records.

Generated files and local generator state are excluded from version control.

Review script-specific paths and parameters before execution. Do not assume that every script is a standalone command-line utility or that every execution automatically uploads files.

---

## 9. Bronze Data Ingestion

Review the following worksheet:

[Bronze Ingestion SQL](../snowflake/02_bronze/bronze_ingestion.sql)

### Implementation Sequence

1. Configure the required file formats.
2. Create the seven Bronze raw tables.
3. Verify source files in the external stage.
4. Execute the relevant historical COPY INTO statements.
5. Review ingestion results and record counts.
6. Inspect source metadata and raw payloads.

### Example Validation

```sql
SELECT COUNT(*)
FROM BRONZE.RAW_CUSTOMERS;
```

Snowflake load history helps prevent repeated ingestion of previously loaded files under normal conditions.

Avoid using FORCE = TRUE unless a controlled reload is explicitly required and its duplicate-record implications have been evaluated.

---

## 10. Initial Silver Transformation

Review the entity-specific SQL files in:

[Silver Layer SQL](../snowflake/03_silver/)

### Recommended Dependency Order

1. Customers and plans.
2. Subscriptions.
3. Invoices, product usage, and support tickets.
4. Payments.

The Silver implementation includes:

- Typed business tables.
- Validation views.
- Business key deduplication.
- Referential integrity checks.
- Rejected-record auditing.
- Initial subscription version history.

Validate each entity before processing dependent datasets.

The initial historical transformation should be completed before establishing the incremental CDC baseline.

---

## 11. Incremental Processing Configuration

### Recommended Execution Order

1. [Bronze Streams](../snowflake/02_bronze/bronze_streams.sql)
2. [Incremental Setup](../snowflake/04_incremental_processing/incremental_setup.sql)
3. [Incremental Validation](../snowflake/04_incremental_processing/incremental_validation.sql)
4. [Incremental Customers](../snowflake/04_incremental_processing/incremental_customers.sql)
5. [Incremental Processing](../snowflake/04_incremental_processing/incremental_processing.sql)

### Required Components

- Seven append-only Bronze Streams.
- Transient staging tables.
- Entity-specific validation views.
- UTC timestamp normalization.
- Transactional processing procedures.
- MERGE-based Silver processing.
- Subscription version preservation.

### Execution Considerations

- Complete historical Silver processing before establishing the incremental CDC baseline.
- Create Streams before ingesting incremental source files.
- Configure staging-based validation views before executing incremental processing procedures.
- Initialize subscription version history before processing incremental subscription updates.
- Avoid replacing existing Streams because their processing offsets may be affected.
- Keep standalone customer processing disabled when using the Task Graph.

Review the final object definitions across the implementation worksheets before executing them.

---

## 12. Task Graph Configuration

Review:

[Task Graph SQL](../snowflake/05_orchestration/task_graph.sql)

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

Configure the dependent tasks according to their required execution order.

The root task is manually triggered in the current implementation.

### Manual Execution

After confirming that the task graph is configured correctly and incremental files have been ingested:

```sql
USE DATABASE SAAS_ANALYTICS_DB;

EXECUTE TASK UTILS.TASK_SAAS_PIPELINE_ROOT;
```

Review task execution results before initiating another batch.

Do not assume that successful submission of the root task means every downstream task has completed successfully.

---

## 13. Incremental Data Workflow

Review the incremental generation script and local generator state.

### Execution Sequence

1. Generate a new incremental dataset.
2. Confirm the generated business identifiers and timestamps.
3. Upload the files to Azure Storage.
4. Execute the incremental Bronze ingestion statements.
5. Verify pending Stream changes.
6. Trigger the root task.
7. Review task execution results.
8. Validate Silver records and subscription versions.
9. Review rejected records.
10. Refresh downstream dbt models when appropriate.

### Implementation References

- [Incremental Ingestion](../snowflake/04_incremental_processing/incremental_ingestion.sql)
- [Incremental Validation](../snowflake/04_incremental_processing/incremental_validation.sql)

### Generator State Considerations

The local generator state maintains business identifier continuity.

Preserve the state file when generating additional batches for an existing dataset.

Resetting the generator state without coordinating the existing source files and database records can introduce overlapping identifiers.

---

## 14. Gold Layer Configuration

### Subscription History

Review:

[Subscription History SCD2](../snowflake/06_gold/subscription_history_scd2.sql)

The Gold subscription history view combines captured subscription versions with evidence-based reconstructed initial active versions and derives SCD Type 2 validity intervals.

### Subscription History Prerequisites

Before creating or updating the subscription history view:

- Complete initial Silver subscription and invoice processing.
- Initialize SILVER.SUBSCRIPTION_VERSIONS.
- Ensure SILVER.INVOICES contains the validated historical invoice records.
- Verify subscription version uniqueness.
- Confirm source timestamp normalization and source filename metadata.

The historical reconstruction depends on known synthetic source generation rules and matching invoice evidence.

### Subscription History Validation

Validate:

- Unique historical surrogate keys.
- Unique subscription-version timestamps.
- Exactly one current version per subscription.
- Valid and continuous historical interval boundaries.
- Consistency of current-record indicators.
- Captured and reconstructed version provenance.
- Preservation of original captured subscription versions.
- Consistency with current Silver subscription records.
- Current recurring revenue reconciliation.

The verified project dataset contains 61,680 captured versions and 10,442 reconstructed initial active versions, resulting in 72,122 historical dimension records across 61,200 distinct subscriptions.

Record counts may differ when generating a new dataset.

Reconstructed versions are inferred historical states, not originally captured source events. Bronze and Silver source records are preserved.

### Dynamic Tables

Review:

[Dynamic Tables SQL](../snowflake/06_gold/dynamic_tables.sql)

The implementation contains:

| Dynamic Table | Target Lag |
|---|---|
| DT_PLAN_REVENUE | DOWNSTREAM |
| DT_COMPANY_REVENUE | 5 minutes |

Both Dynamic Tables use TRANSFORM_WH.

Dynamic Tables refresh automatically according to their configured refresh behavior.

Monitor refresh history and compute consumption during testing.

---

## 15. dbt Cloud Configuration

The dbt directory contains an exported copy of the original dbt Cloud project.

Locate the directory containing:

```text
dbt_project.yml
```

This is the dbt project root.

### Snowflake Integration

Review:

- [Development Setup](../snowflake/07_dbt_integration/dbt_setup.sql)
- [Production Setup](../snowflake/07_dbt_integration/dbt_production_setup.sql)

### Environment Configuration

| Component | Development | Production |
|---|---|---|
| Database | SAAS_ANALYTICS_DB | SAAS_ANALYTICS_DB |
| Schema | DBT_DEV | DBT_PROD |
| Role | DBT_ROLE | DBT_PROD_ROLE |
| Service user | DBT_USER | DBT_PROD_USER |
| Warehouse | TRANSFORM_WH | TRANSFORM_WH |

Configure RSA key-pair authentication for the service users.

Keep private keys outside the repository.

Ensure both environments have the required source access, warehouse permissions, and object creation privileges in their designated schemas.

### Project Import

Configure a dbt Cloud project connected to the exported dbt code.

The exported project is separate from the original dbt Cloud managed repository.

A local dbt Core profile is not included or configured as part of this repository.

---

## 16. dbt Model Execution

Once the dbt project and Snowflake connection are configured, execute the relevant commands through the dbt environment.

### Source Freshness

```bash
dbt source freshness
```

Review freshness results before production deployment.

### Build Analytical Models

```bash
dbt build
```

The build workflow executes applicable models, seeds, snapshots, and tests according to their dependencies.

### Generate Documentation

```bash
dbt docs generate
```

### Deployment Considerations

The original project used separate development and production environments.

The final one-time production deployment was executed without freshness gating because upstream sources were intentionally static and the standard production job reported stale sources.

For a recurring production workflow, upstream freshness failures should be investigated and resolved rather than routinely bypassed.

Scheduled dbt execution is disabled in the current implementation.

Further details are available in the [dbt Implementation](dbt_implementation.md) document.

### Controlled Recovery When dbt Cloud Is Unavailable

The repository provides a native Snowflake SQL recovery workflow for refreshing the affected historical revenue models when the original dbt Cloud execution environment is unavailable.

Review:

- [Subscription History SCD Type 2](../snowflake/06_gold/subscription_history_scd2.sql)
- [Retention Model Recovery](../snowflake/08_validation_and_optimization/retention_model_refresh.sql)

#### Recovery Prerequisites

- The original dbt production models must already exist in DBT_PROD.
- The corrected Gold subscription history view must be deployed and validated.
- DBT_PROD_ROLE must retain the required source access, warehouse permissions, and production table privileges.
- Ingestion, task processing, and dbt execution must be idle.
- Existing production table structures must match the recovery script's target column definitions.

#### Recovery Execution Sequence

1. Verify corrected Gold subscription history and current-state consistency.
2. Review the recovery script before execution.
3. Execute Section 1 to configure and verify the production session.
4. Confirm the existing staging view reflects the corrected subscription history.
5. Execute the complete transactional block in Section 2.
6. Confirm successful completion of the transactional refresh.
7. Execute Sections 3 through 6 to review model counts, revenue movements, retention metrics, and object ownership.
8. Validate analytical results and refresh the existing dashboards.

The recovery script refreshes FCT_MONTHLY_SUBSCRIPTION, FCT_MONTHLY_REVENUE, and FCT_MONTHLY_REVENUE_RETENTION using INSERT OVERWRITE within a single transaction.

Processing and validation failures trigger rollback.

The recovery script does not create missing dbt production objects or replace the original dbt deployment architecture. It is not a standalone installation package or a general replacement for dbt build.

The original dbt models and reusable macros remain the canonical analytical transformation definitions.

---

## 17. Snowsight Dashboard Configuration

The dashboard uses analytical models in the DBT_PROD schema.

### Executive Revenue Overview

Primary models:

- FCT_CUSTOMER_REVENUE
- FCT_MONTHLY_REVENUE
- FCT_REVENUE_BY_PLAN
- FCT_REGIONAL_REVENUE

### Customer Retention Analytics

Primary model:

- FCT_MONTHLY_REVENUE_RETENTION

### Payment Performance

Primary models:

- FCT_PAYMENTS
- FCT_PAYMENT_PERFORMANCE

Use REPORTING_WH for dashboard queries.

Dashboard screenshots are available in the dashboard directory.

- [Executive Revenue Overview](dashboard/Executive%20Revenue%20Overview.png)
- [Customer Retention Analytics](dashboard/Customer%20Retention%20Analytics.png)
- [Payment Performance](dashboard/Payment%20Performance.png)

The repository provides screenshots of the implemented dashboard rather than an automated dashboard deployment package.

Historical retention metrics incorporate captured subscription versions and evidence-based reconstructed initial active states.

The dashboard distinguishes current revenue metrics from completed-month historical metrics and includes revenue movement analysis and retention performance relative to a 100% benchmark.

Reconstruction assumptions and remaining limitations are documented in [Data Quality and Recovery](data_quality_and_recovery.md).

---

## 18. Final Validation

Review the following validation worksheets.

| Reference | Purpose |
|---|---|
| [Data Reconciliation](../snowflake/08_validation_and_optimization/data_reconciliation.sql) | Cross-layer consistency |
| [Final Project Validation](../snowflake/08_validation_and_optimization/final_project_validation.sql) | Final integrity checks |
| [Historical Revenue Validation](../snowflake/08_validation_and_optimization/historical_revenue_validation.sql) | Historical revenue consistency |
| [Project Inventory](../snowflake/08_validation_and_optimization/project_inventory.sql) | Database object and record inventory |
| [dbt Production Validation](../snowflake/07_dbt_integration/dbt_production_validation.sql) | Production model verification |
| [Subscription History SCD Type 2](../snowflake/06_gold/subscription_history_scd2.sql) | Historical reconstruction and subscription history integrity |
| [Retention Model Recovery](../snowflake/08_validation_and_optimization/retention_model_refresh.sql) | Controlled production refresh and historical revenue reconciliation |

### Validation Checklist

- [ ] Historical source files are available.
- [ ] Bronze ingestion completed successfully.
- [ ] Silver business keys are unique.
- [ ] Required relationships are valid.
- [ ] Rejected records have been reviewed.
- [ ] Incremental processing completed successfully.
- [ ] Streams are healthy and not stale.
- [ ] Subscription history integrity checks pass.
- [ ] Dynamic Table refresh results are valid.
- [ ] dbt models and applicable tests execute successfully.
- [ ] Revenue metrics reconcile across analytical layers.
- [ ] Payment counts and statuses reconcile.
- [ ] Dashboard metrics reflect the intended reporting scope.
- [ ] Captured and reconstructed historical version provenance is validated.
- [ ] Historical revenue recovery checks pass if the native Snowflake recovery workflow is used.

Record counts may differ from the original project if generation parameters, execution dates, or incremental batch counts differ.

---

## 19. Troubleshooting

| Issue | Recommended Investigation |
|---|---|
| Azure authentication failure | Verify Azure CLI login, subscription, and storage permissions |
| External stage access failure | Check SAS expiration, permissions, and stage configuration |
| COPY INTO loads zero records | Review file patterns and Snowflake load history |
| Invalid source values | Inspect validation views and rejected-record audit tables |
| Missing parent records | Verify entity processing dependencies |
| Stream is stale | Review retention settings and determine an appropriate recovery strategy |
| Task execution failure | Inspect task execution history and failed procedure errors |
| dbt permission error | Verify service user roles, source grants, and schema privileges |
| Source freshness failure | Review upstream processing timestamps and ingestion status |
| Historical revenue discrepancies | Inspect subscription version coverage and month-end validity logic |
| dbt Cloud execution unavailable | Review the controlled retention model recovery workflow if existing production models need a historical refresh |
| Percentage calculation discrepancy | Review intermediate numeric precision and the reusable percentage macro |
| Historical reconstruction discrepancy | Verify source filename eligibility, subscription timestamps, matching invoice evidence, and version provenance |

The timezone recovery worksheet documents a specific historical incident.

It should not be executed as a routine setup operation.

See [Data Quality and Recovery](data_quality_and_recovery.md) for the detailed investigation and recovery approach.

---

## 20. Security and Credential Management

Never commit:

- Azure SAS tokens.
- Azure storage account keys.
- Snowflake passwords.
- RSA private keys.
- Local environment files containing credentials.
- dbt authentication profiles containing secrets.
- Generated datasets or local generator state.

Use environment variables and appropriate credential management mechanisms.

The repository includes a .gitignore file to exclude common sensitive and generated files.

A .gitignore file does not remove sensitive information that has already been committed. Review staged files and repository history before publishing.

---

## 21. Resource and Cost Management

To avoid unnecessary cloud resource consumption:

- Review Snowflake warehouse usage.
- Configure appropriate automatic suspension settings.
- Disable unnecessary scheduled tasks.
- Disable unnecessary dbt job schedules.
- Monitor Dynamic Table refresh activity.
- Review Azure Storage usage.
- Revoke or allow temporary credentials to expire when no longer needed.

Dynamic Tables can consume compute resources through automatic refresh activity even when dashboards are not actively being viewed.

Suspend unnecessary refresh activity when the demonstration environment is no longer required.

Do not delete cloud resources until any required exports, documentation, and backups have been verified.

---

## 22. Reproduction Limitations

The repository documents the implemented portfolio project but is not a one-command installation package.

Important considerations:

- A fresh deployment from the exported repository has not been tested.
- Some SQL worksheets contain development experiments and earlier object definitions.
- The environment-variable-based Azure upload configuration requires local validation.
- Historical subscription reconstruction depends on known synthetic source generation rules and supporting invoice evidence.
- Reconstructed historical states are not equivalent to originally captured source events.
- The native Snowflake retention recovery workflow requires existing production analytical objects and does not provide a complete dbt deployment replacement.
- The complete dbt test suite was not rerun after the native Snowflake historical revenue recovery.
- Source generation and ingestion are manually initiated.
- The dbt Cloud connection must be configured separately.
- Dashboard deployment is not automated.
- CI/CD and end-to-end scheduled orchestration are not implemented.

These limitations define the current implementation boundary and provide opportunities for future engineering improvements.

---

## 23. Additional Documentation

- [Technical Implementation](technical_implementation.md)
- [dbt Implementation](dbt_implementation.md)
- [Data Quality and Recovery](data_quality_and_recovery.md)
- [Performance Optimization](performance_optimization.md)

---

[Back to Project Overview](../README.md)
