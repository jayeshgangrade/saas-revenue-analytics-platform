
# SaaS Revenue & Customer Intelligence Platform

**End-to-End Cloud Data Engineering & Analytics**

![Python](https://img.shields.io/badge/Python-3776AB?style=flat-square&logo=python&logoColor=white)
![Azure](https://img.shields.io/badge/Azure-0078D4?style=flat-square&logo=microsoftazure&logoColor=white)
![Snowflake](https://img.shields.io/badge/Snowflake-29B5E8?style=flat-square&logo=snowflake&logoColor=white)
![dbt](https://img.shields.io/badge/dbt-FF694B?style=flat-square&logo=dbt&logoColor=white)
![SQL](https://img.shields.io/badge/SQL-336791?style=flat-square)
![Snowsight](https://img.shields.io/badge/Snowsight-29B5E8?style=flat-square)

## Overview

An end-to-end data engineering platform that simulates a subscription-based SaaS business, transforming raw operational data into analytics-ready datasets for revenue intelligence, customer retention, and payment performance.

Built using Python, Azure Data Lake Storage, Snowflake, and dbt Cloud, the platform implements incremental processing, Medallion Architecture, dimensional modeling, data quality controls, and business intelligence reporting.

## Project at a Glance

| Metric | Result |
|---|---:|
| Raw records ingested | 1.81M+ |
| Business entities | 7 |
| CDC streams | 7 |
| Orchestrated tasks | 8 |
| dbt production objects | 19 |
| Historical subscription-month records | 510,128 |
| Rejected records reprocessed | 1,415 |
| Dashboard visualizations | 15 |

## Executive Revenue Dashboard

![Executive Revenue Overview](docs/dashboard/Executive%20Revenue%20Overview.png)

| Monthly Recurring Revenue | Annual Recurring Revenue | Active Subscriptions | Active Customers |
|---:|---:|---:|---:|
| $3.20M | $38.39M | 50,310 | 32,431 |

All business metrics are derived from synthetic data generated for this project.

## Technical Highlights

- Designed a cloud-based Medallion Architecture supporting CSV, JSON, and Parquet ingestion across seven business entities.
- Implemented Change Data Capture using Snowflake Streams, Tasks, and transactional MERGE operations.
- Built SCD Type 2 subscription history with support for late-arriving records and point-in-time analysis.
- Implemented automatically refreshed Dynamic Tables for company-level and plan-level revenue aggregation.
- Developed modular dbt models, incremental transformations, snapshots, reusable macros, and automated data quality tests.
- Established separate development and production environments with dedicated roles and key-pair authentication.
- Diagnosed a timezone-related validation failure, reprocessed 1,415 rejected records, and verified affected business keys and subscription versions while preserving the original audit trail.
- Reconciled revenue and payment metrics across Snowflake and dbt production models.

## Architecture

![Platform Architecture](docs/architecture.png)

### End-to-End Data Flow

1. **Generate:** Python produces historical and incremental SaaS datasets.
2. **Store:** Azure Data Lake Storage acts as the cloud landing zone.
3. **Ingest:** Snowflake external stages and COPY INTO load raw records into Bronze.
4. **Process:** Streams, stored procedures, and Tasks handle incremental changes following the initial historical load.
5. **Transform:** Silver tables contain validated, deduplicated, and standardized business records.
6. **Model:** Gold and dbt models provide historical tracking, dimensional modeling, and revenue aggregations.
7. **Report:** Snowsight dashboards deliver business insights.

### Snowflake and dbt Responsibilities

Dynamic Tables provide automatically refreshed current revenue aggregates inside Snowflake, while dbt builds tested dimensional and historical models for reporting.

## Engineering Case Study: Data Recovery

During incremental processing, a timezone mismatch between UTC-generated source dates and Snowflake session dates caused valid records to fail validation.

The issue was resolved by investigating audit records, identifying the root cause, standardizing date comparisons to UTC, and reprocessing affected records in dependency order.

**Outcome:**

- 1,415 rejected records reprocessed through the recovery workflow.
- No affected business keys or subscription versions remained missing after recovery.
- Original audit records preserved for traceability.
- Business key, relationship, and subscription history integrity checks passed.

Transactional rollback behavior was also validated through controlled failure injection.

## Data Quality

Final validation included:

- Duplicate business key checks
- Referential integrity checks
- SCD Type 2 integrity checks
- Stream health and task configuration checks
- Current and historical revenue reconciliation
- Payment reconciliation

No violations or metric mismatches were reported in the final business key, relationship, SCD Type 2, and reconciliation checks.

## Additional Business Dashboards

### Payment Performance

![Payment Performance](docs/dashboard/Payment%20Performance.png)

The payment dashboard monitors payment-attempt success rates, failure rates, and monthly performance trends, including retries.

### Customer Retention Analytics

**Historical coverage limitation:** Initial history is incomplete for 10,442 cancelled subscriptions. Historical MRR may be understated, and retention metrics may be overstated. The displayed 100% GRR and 0% churn should not be interpreted as actual perfect customer retention.

![Customer Retention Analytics](docs/dashboard/Customer%20Retention%20Analytics.png)

The dashboard demonstrates the implementation of MRR growth, NRR, GRR, customer churn, and revenue movement analysis.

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
├── docs/              # Architecture and documentation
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

Prerequisites: Python, Azure CLI, Azure Storage, Snowflake, and dbt Cloud accounts.

```bash
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt

az login

export AZURE_STORAGE_ACCOUNT="your_storage_account"
export AZURE_CONTAINER_NAME="landing"
```

Review the [Setup Guide](docs/setup_guide.md) to configure the environment, generate and ingest data, build the transformation layers, and deploy dbt models.

The exported SQL worksheets contain implementation, testing, validation, and recovery operations. They are not an automated deployment package and require review before execution.

**A clean-room deployment from this repository has not been tested.**

## Limitations and Future Enhancements

- Complete historical subscription coverage through a historical backfill.
- Automate data ingestion and downstream orchestration using Snowpipe and scheduled workflows.
- Replace temporary SAS authentication with a configured storage integration.
- Implement CI/CD, operational monitoring, and failure notifications.
- Extend analytics to customer lifetime value and product engagement.

The current implementation uses manually triggered ingestion and task execution, with separate dbt deployment jobs. Snowflake Dynamic Tables refresh automatically.

## Author

**Jayesh Gangrade**

Data Engineering | Business Intelligence | Data Analytics

[LinkedIn](https://www.linkedin.com/in/jayesh-gangrade/)

Built as a hands-on portfolio project demonstrating cloud data engineering, incremental processing, analytical modeling, data quality, and business intelligence.
