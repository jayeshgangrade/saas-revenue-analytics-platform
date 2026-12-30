# SaaS Revenue & Customer Intelligence Platform

**End-to-End Cloud Data Engineering, Business Intelligence & Analytics**

![Python](https://img.shields.io/badge/Python-3776AB?style=flat-square&logo=python&logoColor=white)
![Azure](https://img.shields.io/badge/Azure-0078D4?style=flat-square&logo=microsoftazure&logoColor=white)
![Snowflake](https://img.shields.io/badge/Snowflake-29B5E8?style=flat-square&logo=snowflake&logoColor=white)
![dbt](https://img.shields.io/badge/dbt-FF694B?style=flat-square&logo=dbt&logoColor=white)
![SQL](https://img.shields.io/badge/SQL-336791?style=flat-square)
![Snowsight](https://img.shields.io/badge/Snowsight-29B5E8?style=flat-square)

## Overview

An end-to-end cloud data engineering and analytics platform that
simulates a subscription-based SaaS business, transforming raw
operational data into reliable, analytics-ready datasets for
revenue intelligence, customer retention, and payment performance.

The platform processes more than 1.81 million synthetic source
records using Python, Azure Data Lake Storage, Snowflake, and
dbt Cloud.

It combines incremental data processing, Medallion Architecture,
dimensional modeling, data quality controls, and business
intelligence reporting to support data-driven decision-making.

## Business Objectives

The platform is designed to answer the following business questions:

- How is recurring revenue changing over time?
- Which subscription plans and geographical regions generate
  the most revenue?
- Is revenue growth driven by new customers, expansion,
  or customer reactivation?
- How much revenue is lost through churn and contraction?
- Are existing customers generating more or less revenue
  over time?
- How frequently do payment attempts fail?
- Can historical and current business metrics be trusted
  across different analytical layers?

## Project at a Glance

| Metric | Result |
|---|---:|
| Total raw records ingested | 1,810,971 |
| Historical source records | 1,758,400 |
| Incremental source records | 52,571 |
| Business entities | 7 |
| CDC streams | 7 |
| Orchestrated tasks | 8 |
| dbt models | 19 |
| Configured dbt data tests | 32 |
| Subscription history versions | 72,122 |
| Reconstructed historical versions | 10,442 |
| Historical subscription-month records | 556,638 |
| Customer-month revenue records | 384,117 |
| Monthly reporting periods | 35 |
| Rejected records previously reprocessed | 1,415 |
| Business dashboards | 3 |
| Dashboard visualizations | 16 |

Record counts reflect the verified project dataset snapshot.
Raw ingestion counts include initial records and incremental
source versions, rather than only unique business entities.

## Executive Revenue Overview

![Executive Revenue Overview](docs/dashboard/Executive%20Revenue%20Overview.png)

### Current Revenue Metrics

| Monthly Recurring Revenue | Annual Recurring Revenue | Active Subscriptions | Active Customers |
|---:|---:|---:|---:|
| $3.20M | $38.39M | 50,310 | 32,431 |

The executive dashboard provides:

- Current MRR and ARR.
- Active customer and subscription counts.
- Historical MRR trends.
- Revenue distribution across subscription plans.
- Revenue distribution across geographical regions.

All business metrics are derived from synthetic data generated
for this portfolio project.

## Customer Retention Analytics

![Customer Retention Analytics](docs/dashboard/Customer%20Retention%20Analytics.png)

### November 2026 Retention Metrics

| Metric | Result |
|---|---:|
| Opening MRR | $2,846,182 |
| Closing MRR | $3,122,960 |
| Net MRR Growth | $276,778 |
| Monthly MRR Growth | 9.72% |
| Net Revenue Retention (NRR) | 101.59% |
| Gross Revenue Retention (GRR) | 96.11% |
| Customer Churn Rate | 2.40% |
| Churned Customers | 700 |
| Churned MRR | $44,822 |
| Contraction MRR | $65,782 |

The retention dashboard provides visibility into:

- Monthly recurring revenue growth.
- New customer revenue.
- Expansion and contraction revenue.
- Customer churn and reactivation.
- Net and gross revenue retention.
- Revenue retention relative to a 100% benchmark.

Historical metrics use completed reporting months from
January 2024 through November 2026.

Current executive revenue metrics represent the latest available
subscription state and therefore may differ from the latest
completed month's closing revenue.

## Payment Performance

![Payment Performance](docs/dashboard/Payment%20Performance.png)

| Metric | Result |
|---|---:|
| Payment Success Rate | 90.57% |
| Payment Failure Rate | 9.43% |

The payment dashboard monitors payment-attempt success rates,
failure rates, and monthly payment performance trends.

Payment metrics include individual payment attempts and retries.
A failed payment attempt does not necessarily represent an
unpaid invoice, because a subsequent retry may succeed.

## Business Insights & Recommendations

### 1. Revenue Growth Is Strong, but Gross Retention Is Declining

November 2026 closed with $3.12M in MRR, representing 9.72%
monthly growth.

However, gross revenue retention declined from 98.87% in
December 2025 to 96.11% in November 2026, a decrease of
2.76 percentage points.

November alone recorded:

- $44,822 in churned MRR.
- $65,782 in contraction MRR.
- $110,604 in combined recurring revenue losses.

NRR remained above 100%, indicating that expansion revenue
from existing customers offset these losses.

**Recommendation:** Investigate cancellations and downgrades
by subscription plan, customer segment, product engagement,
and customer support history.

Prioritize retention improvements rather than relying solely
on new and expansion revenue.

### 2. Revenue Is Concentrated Across Key Plans and Regions

The Professional subscription plan generates approximately
$1.39M in current MRR, accounting for roughly 43% of total
recurring revenue.

North America and Europe together contribute approximately
$2.56M, or 80% of current MRR.

**Recommendation:** Protect revenue from high-value plans
and customer segments while evaluating growth opportunities
in less-represented regions.

Compare retention, acquisition, and expansion performance
across plans and geographical regions before allocating
additional resources.

### 3. Payment Failures Represent an Operational Improvement Opportunity

The overall payment-attempt failure rate is 9.43%, while
monthly failure rates remain relatively stable.

**Recommendation:** Analyze payment failure reasons, payment
methods, and retry outcomes to identify potential opportunities
for improving payment recovery.

Distinguish unsuccessful payment attempts from invoices that
remain unpaid after all retries.

These findings demonstrate analytical and decision-support
capabilities using synthetic business data; they do not
represent observed performance from an actual SaaS company.

## Source Data Inventory

The platform ingests seven operational datasets in CSV, JSON,
and Parquet formats.

| Dataset | Historical | Incremental | Total |
|---|---:|---:|---:|
| Customers | 50,000 | 1,800 | 51,800 |
| Plans | 3 | 0 | 3 |
| Subscriptions | 60,000 | 1,680 | 61,680 |
| Invoices | 316,133 | 4,000 | 320,133 |
| Payments | 307,264 | 4,051 | 311,315 |
| Product Usage | 1,000,000 | 40,000 | 1,040,000 |
| Support Tickets | 25,000 | 1,040 | 26,040 |
| **Total** | **1,758,400** | **52,571** | **1,810,971** |

Source record counts were reconciled directly against the
Snowflake Bronze tables using ingestion filename metadata.

## Technical Highlights

- Designed a cloud-based Medallion Architecture supporting
  CSV, JSON, and Parquet ingestion across seven business
  entities.
- Implemented Change Data Capture using Snowflake Streams,
  Tasks, staging tables, and transactional MERGE operations.
- Implemented entity-specific validation, deduplication,
  referential integrity checks, and rejected-record auditing.
- Built SCD Type 2 subscription history with support for
  late-arriving records and point-in-time revenue analysis.
- Reconstructed 10,442 missing initial active subscription
  versions using known synthetic data generation rules
  and matching invoice evidence.
- Implemented automatically refreshed Snowflake Dynamic Tables
  for company-level and plan-level revenue aggregates.
- Developed modular dbt models, dimensional models, incremental
  transformations, snapshots, reusable macros, and automated
  data quality tests.
- Established separate development and production environments
  with dedicated roles and key-pair authentication.
- Diagnosed a timezone-related validation failure and
  reprocessed 1,415 rejected records while preserving
  original audit history.
- Implemented a transactional Snowflake recovery workflow
  to refresh production analytical models when dbt Cloud
  execution was unavailable.
- Reconciled current and historical revenue, payment metrics,
  and subscription history across analytical layers.

## Architecture

![Platform Architecture](docs/architecture.png)

### End-to-End Data Flow

1. **Generate:** Python produces synthetic historical and
   incremental SaaS datasets.

2. **Store:** Azure Data Lake Storage acts as the cloud
   landing zone.

3. **Ingest:** Snowflake external stages and COPY INTO
   statements load raw source records into Bronze.

4. **Process:** Streams, stored procedures, and Tasks handle
   incremental changes following the initial historical load.

5. **Transform:** Silver tables contain validated,
   deduplicated, and standardized business records.

6. **Model:** Gold and dbt models provide dimensional modeling,
   historical subscription tracking, and business aggregations.

7. **Report:** Snowsight dashboards deliver revenue,
   retention, and payment performance insights.

### Snowflake and dbt Responsibilities

Snowflake Dynamic Tables provide automatically refreshed
current revenue aggregates inside Snowflake.

dbt provides modular transformation definitions, dimensional
and historical models, reusable macros, snapshots, tests,
and separate development and production deployments.

A native Snowflake SQL recovery script supports controlled
refreshes of affected historical revenue models when dbt
Cloud execution is unavailable.

The original dbt architecture and production object names
are preserved.

## Engineering Case Study 1: Timezone Incident and Data Recovery

During incremental processing, a timezone mismatch between
UTC-generated source dates and Snowflake session dates caused
valid records to fail validation.

The issue was resolved by investigating audit records,
identifying the root cause, standardizing date comparisons
to UTC, and reprocessing affected records in dependency order.

### Outcome

- 1,415 rejected records reprocessed through the recovery
  workflow.
- No affected business keys or subscription versions remained
  missing after recovery.
- Original audit records preserved for traceability.
- Business key, relationship, and subscription history
  integrity checks passed.

Transactional rollback behavior was also validated through
controlled failure injection.

## Engineering Case Study 2: Historical Retention Correction

### Problem

The initial historical subscription dataset contained only
the final available state of each subscription.

For initially cancelled subscriptions, the source UPDATED_AT
field represented the cancellation date rather than the
subscription start date.

As a result, 10,442 cancelled subscriptions lacked an earlier
captured active version.

This caused historical MRR and customer churn to be
underrepresented and produced misleading retention metrics,
including 100% gross retention and zero customer churn.

### Root Cause Investigation

The investigation identified:

- Missing initial active subscription versions.
- Differences between subscription start and captured
  validity timestamps.
- Historical source generation rules that explained why
  earlier subscription states were absent.
- Matching historical invoices supporting reconstruction
  of the initial subscription lifecycle.

### Resolution

Reconstruction was applied only to eligible historical
subscriptions with sufficient matching invoice evidence.

The existing SCD Type 2 dimension was corrected to:

- Preserve all captured subscription versions.
- Reconstruct missing initial active versions where supported
  by the project's known source generation rules.
- Distinguish CAPTURED and RECONSTRUCTED records.
- Preserve deterministic surrogate keys for captured versions.
- Maintain valid historical intervals.
- Preserve the current subscription state.
- Support historical revenue and customer retention analysis.

Bronze and Silver source records were not modified.

### Historical Data Recovery Results

| Metric | Result |
|---|---:|
| Captured subscription versions | 61,680 |
| Reconstructed historical versions | 10,442 |
| Total subscription history versions | 72,122 |
| Unique subscriptions | 61,200 |
| Current versions | 61,200 |
| Historical versions | 10,922 |

### November 2026 Metrics Before and After Correction

| Metric | Before | After |
|---|---:|---:|
| Closing MRR | $3,122,960 | $3,122,960 |
| Churned MRR | $0 | $44,822 |
| Contraction MRR | $0 | $65,782 |
| Net Revenue Retention | 105.73% | 101.59% |
| Gross Revenue Retention | 100.00% | 96.11% |
| Customer Churn Rate | 0.00% | 2.40% |
| Churned Customers | 0 | 700 |

The correction improves historical reporting without
changing the current subscription state.

### Historical Data Provenance

Reconstructed versions are evidence-based inferred records,
not original captured source events.

The reconstruction is possible because the synthetic source
generation rules are known and the invoice evidence supports
the original subscription plan, customer, amount, and currency.

The same assumptions would not necessarily be valid for an
arbitrary real-world SaaS dataset.

## Engineering Case Study 3: Production Model Recovery Without dbt Cloud

When dbt Cloud execution became unavailable, the affected
production analytical models were refreshed directly in
Snowflake using their existing transformation logic.

### Recovery Approach

- Corrected the original Gold subscription history dimension.
- Preserved existing production model names and ownership.
- Refreshed three physical reporting tables using
  INSERT OVERWRITE within a transaction.
- Retained existing dependent views.
- Validated subscription grain and revenue reconciliation.
- Verified monthly revenue movement consistency.
- Implemented rollback handling for processing or
  validation failures.
- Compared refreshed production results with independently
  prepared experimental reconstruction models.
- Removed experimental objects after validation.

A secondary percentage precision issue was also identified
during comparison testing.

The reusable dbt percentage macro was corrected to reduce
premature rounding by multiplying the numerator by 100
before division. The native Snowflake recovery logic was
aligned with the corrected macro.

### Implementation References

- [Subscription History SCD Type 2](snowflake/06_gold/subscription_history_scd2.sql)
- [Production Retention Model Recovery](snowflake/08_validation_and_optimization/retention_model_refresh.sql)
- [dbt Project](dbt/)

The recovery workflow is intended for controlled maintenance
and recovery when dbt Cloud execution is unavailable.

It is not a replacement for the original dbt deployment
architecture or a fully automated production pipeline.

## Data Quality & Validation

The platform includes validation across multiple stages.

### Source and Silver Validation

- Required-field validation.
- Data type and timestamp normalization.
- Duplicate business key checks.
- Referential integrity checks.
- Rejected-record auditing.
- Stream and staging cleanup verification.

### Historical Data Validation

- Subscription version uniqueness.
- Surrogate key uniqueness.
- Exactly one current version per subscription.
- Historical validity interval integrity.
- Captured-version preservation.
- Reconstructed-version provenance.
- Current subscription state reconciliation.

### Analytical Model Validation

- Subscription-month grain uniqueness.
- Monthly revenue reconciliation across analytical models.
- Opening and closing MRR continuity.
- Revenue movement reconciliation.
- Retention metric range checks.
- Payment reconciliation.
- Production-versus-validation result comparisons.

The historical recovery workflow validates the following
revenue movement equation:

```text
Closing MRR =
    Opening MRR
    + New MRR
    + Expansion MRR
    + Reactivation MRR
    - Contraction MRR
    - Churned MRR
```

The production recovery was performed and validated in
Snowflake. The complete dbt test suite was not rerun through
dbt Cloud during this recovery.

## Repository Structure

```text
saas-revenue-analytics-platform/
├── data_generator/    # Python generation and upload scripts
├── snowflake/
│   ├── 01_environment/
│   ├── 02_bronze/
│   ├── 03_silver/
│   ├── 04_incremental_processing/
│   ├── 05_orchestration/
│   ├── 06_gold/
│   ├── 07_dbt_integration/
│   └── 08_validation_and_optimization/
├── dbt/               # Exported dbt Cloud project
├── docs/              # Architecture, dashboards and documentation
├── requirements.txt
├── .gitignore
└── README.md
```

## Technical Documentation

| Document | Description |
|---|---|
| [Technical Implementation](docs/technical_implementation.md) | Data ingestion, Medallion Architecture, CDC, orchestration, and SCD2 |
| [dbt Implementation](docs/dbt_implementation.md) | Models, macros, snapshots, testing, and deployment |
| [Data Quality and Recovery](docs/data_quality_and_recovery.md) | Validation framework, error investigation, and recovery |
| [Performance Optimization](docs/performance_optimization.md) | Query profiling, partition pruning, and incremental processing |
| [Setup Guide](docs/setup_guide.md) | Environment configuration and reproduction instructions |

## Quick Start

Prerequisites:

- Python
- Azure CLI
- Azure Storage account
- Snowflake account
- dbt Cloud account for the original dbt deployment workflow

```bash
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt

az login

export AZURE_STORAGE_ACCOUNT="your_storage_account"
export AZURE_CONTAINER_NAME="landing"
```

Review the [Setup Guide](docs/setup_guide.md) to configure
the environment, generate and ingest data, build the
transformation layers, and deploy dbt models.

The exported SQL worksheets contain implementation,
testing, validation, and recovery operations.

They are not an automated deployment package and require
review before execution.

The historical revenue recovery script assumes that the
required Snowflake and dbt production objects already exist.

**A clean-room deployment from this repository has not
been tested.**

## Limitations and Future Enhancements

- Extend the historical data generator to export complete
  subscription lifecycle events rather than relying on
  downstream historical reconstruction.
- Extend initial Silver history loading to preserve all
  valid historical source versions.
- Automate data ingestion and downstream orchestration
  using Snowpipe and scheduled workflows.
- Replace temporary SAS authentication with a configured
  Snowflake storage integration.
- Implement CI/CD, operational monitoring, and
  failure notifications.
- Extend analytics to customer lifetime value, product
  engagement, and customer churn risk.
- Provide interactive dashboard access through an
  externally accessible reporting platform.

The current implementation uses manually triggered ingestion
and task execution, with separate dbt deployment jobs.

Snowflake Dynamic Tables refresh automatically.

## Author

**Jayesh Gangrade**

Data Analytics | Business Intelligence | Data Engineering

[LinkedIn](https://www.linkedin.com/in/jayesh-gangrade/) |
[Tableau Portfolio](https://public.tableau.com/app/profile/jayesh.gangrade/vizzes)

Built as a hands-on portfolio project demonstrating
business analytics, cloud data engineering, incremental
processing, analytical modeling, data quality management,
and business intelligence.