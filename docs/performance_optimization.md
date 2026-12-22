
# Performance Optimization

[Back to Project Overview](../README.md)

## 1. Overview

The SaaS Revenue & Customer Intelligence Platform incorporates several techniques to reduce unnecessary data processing, improve query efficiency, and manage compute resource usage.

The optimization strategy focuses on:

- Snowflake micro-partition pruning.
- Incremental data processing.
- Efficient analytical materialization.
- Automatically refreshed revenue aggregations.
- Workload-specific compute resources.
- Warehouse resource management.

---

## 2. Optimization Results

| Optimization | Observed Result |
|---|---|
| Micro-partition pruning | 75% fewer partitions scanned |
| Date-filtered aggregation | 94.6% fewer bytes scanned |
| dbt incremental payment processing | 99.84% fewer source records selected |

These measurements represent specific project experiments. They do not establish equivalent-workload execution speed improvements or production cost savings.

---

## 3. Snowflake Micro-Partition Pruning

Snowflake automatically organizes table data into micro-partitions and maintains metadata about their contents.

Query predicates can allow Snowflake to exclude micro-partitions that do not contain relevant records.

### Experiment

A product usage aggregation was executed against the Silver product usage table.

The objective was to compare the scanning behavior of an unrestricted aggregation with a date-filtered aggregation.

### Query 1: Unfiltered Aggregation

```sql
SELECT
    EVENT_TYPE,
    COUNT(*) AS TOTAL_EVENTS,
    AVG(SESSION_DURATION_SECONDS) AS AVG_DURATION
FROM SILVER.PRODUCT_USAGE
GROUP BY EVENT_TYPE;
```

### Query 2: Date-Filtered Aggregation

```sql
SELECT
    EVENT_TYPE,
    COUNT(*) AS TOTAL_EVENTS,
    AVG(SESSION_DURATION_SECONDS) AS AVG_DURATION
FROM SILVER.PRODUCT_USAGE
WHERE EVENT_TIMESTAMP >= '2026-12-01'::TIMESTAMP_NTZ
  AND EVENT_TIMESTAMP < '2027-01-01'::TIMESTAMP_NTZ
GROUP BY EVENT_TYPE;
```

The second query restricts the aggregation to December 2026.

### Query Profile Results

| Metric | Unfiltered Query | Date-Filtered Query |
|---|---:|---:|
| Total micro-partitions | 4 | 4 |
| Micro-partitions scanned | 4 | 1 |
| Micro-partitions excluded | 0 | 3 |
| Bytes scanned | 3.16 MB | 0.17 MB |
| Percentage scanned from warehouse cache | 0% | 100% |

### Observed Reduction

Micro-partition reduction:

```text
(4 - 1) / 4 × 100 = 75%
```

Bytes scanned reduction:

```text
(3.16 - 0.17) / 3.16 × 100 = 94.62%
```

### Interpretation

The date-filtered query scanned fewer micro-partitions because Snowflake could exclude partitions outside the requested reporting period.

This demonstrates the value of selective query predicates when the underlying data distribution supports pruning.

### Experiment Limitations

- The queries processed different reporting scopes.
- The queries did not produce equivalent result sets.
- Warehouse cache conditions differed between executions.
- The dataset contained only four relevant micro-partitions.
- No equivalent-workload execution time improvement was established.
- No warehouse credit savings were measured.
- No explicit clustering key was implemented.

The experiment demonstrates partition pruning rather than a controlled production performance benchmark.

**Implementation reference:** [Performance Optimization SQL](../snowflake/08_validation_and_optimization/performance_optimization.sql)

---

## 4. Incremental Snowflake Processing

The platform uses Snowflake Streams and transactional MERGE operations to process newly ingested business records.

### Full Processing vs. Incremental Processing

| Full Processing | Incremental Processing |
|---|---|
| Processes the available dataset again | Processes newly captured changes |
| Repeats existing transformations | Focuses on incoming records |
| Can require broader table processing | Uses targeted business key operations |
| Simpler processing logic | Requires state and dependency management |

### Implemented Strategy

- Seven append-only Streams capture newly inserted Bronze records.
- Staging tables isolate incoming changes.
- Validation views evaluate incoming records.
- Window functions deduplicate business identifiers.
- MERGE operations insert or update Silver records.
- Subscription versions preserve historical changes.
- Transactions protect individual entity-processing operations.

This design reduces the need to repeatedly transform the complete Bronze dataset.

However, MERGE operations can still scan existing target data. Actual compute efficiency depends on table size, data distribution, query execution plans, and incoming batch volume.

No controlled full-rebuild versus incremental Snowflake cost benchmark was performed.

---

## 5. dbt Incremental Payment Model

The payment fact model uses incremental MERGE materialization with a configurable lookback window.

### Model Configuration

| Property | Configuration |
|---|---|
| Model | fct_payments |
| Materialization | Incremental |
| Strategy | MERGE |
| Unique key | PAYMENT_ID |
| Incremental timestamp | PROCESSED_AT |
| Default lookback | 1 day |

### Observed Processing Scope

| Execution Scenario | Source Records Selected |
|---|---:|
| Initial full dataset | 309,801 |
| Subsequent unchanged-source execution | 507 |
| Difference | 309,294 |

### Reduction Calculation

```text
(309,801 - 507) / 309,801 × 100 = 99.84%
```

The incremental execution selected approximately 0.16% of the initial full dataset.

### Why Reprocess Recent Records?

The lookback window intentionally includes recently processed records to reduce the risk of missing changes around processing boundaries.

The MERGE strategy uses PAYMENT_ID to identify existing records and avoid intentionally creating duplicate payment identifiers.

### Trade-offs

- A larger lookback window increases processing volume.
- A smaller lookback window increases the risk of missing sufficiently late records.
- Incremental processing introduces additional state management.
- Target-table scanning and MERGE overhead still contribute to execution cost.
- Controlled backfills may be required for records outside the lookback window.

The 99.84% reduction refers to selected source records in a specific unchanged-source experiment, not total physical rows scanned, execution time, or warehouse credits.

Further implementation details are available in the [dbt Implementation](dbt_implementation.md) document.

---

## 6. Dynamic Table Refresh Optimization

Snowflake Dynamic Tables maintain current revenue aggregates without requiring a manually executed aggregation after every incremental batch.

### Refresh Architecture

```mermaid
flowchart TD
    A[SILVER.SUBSCRIPTIONS] --> B[DT_PLAN_REVENUE]
    B --> C[DT_COMPANY_REVENUE]
```

### Configuration

| Dynamic Table | Target Lag | Refresh Mode |
|---|---|---|
| DT_PLAN_REVENUE | DOWNSTREAM | INCREMENTAL |
| DT_COMPANY_REVENUE | 5 minutes | INCREMENTAL |

Both Dynamic Tables use TRANSFORM_WH.

### Design Rationale

The upstream plan revenue table uses DOWNSTREAM target lag so that its refresh behavior follows downstream requirements.

The company revenue table defines the five-minute freshness objective.

Incremental refresh allows Snowflake to maintain eligible results using changes rather than necessarily rebuilding the complete aggregation.

### Validation

Automatic refresh was observed after incremental subscription processing.

The refreshed company-level revenue metrics reflected the updated subscription dataset.

The five-minute target lag is a freshness objective, not a guaranteed refresh SLA.

No controlled comparison of Dynamic Table refresh costs against full aggregation rebuilds was performed.

---

## 7. dbt Materialization Strategy

Different dbt materializations are used according to model responsibilities.

| Materialization | Usage | Trade-off |
|---|---|---|
| View | Staging and reusable transformations | Executes underlying logic when queried |
| Table | Reporting dimensions and fact models | Requires storage and rebuild processing |
| Incremental | Payment fact processing | Requires incremental state management |
| Ephemeral | Selected intermediate transformations | Can increase compiled SQL complexity |

### Design Principles

- Avoid persisting every intermediate transformation.
- Materialize reporting models for analytical consumption.
- Use incremental processing where repeated full processing is unnecessary.
- Keep reusable business logic separate from final reporting models.

Materialization choices were based on model responsibilities and engineering requirements rather than independently benchmarked performance improvements.

---

## 8. Compute Resource Management

Snowflake warehouses are separated by workload.

| Warehouse | Primary Responsibility |
|---|---|
| INGESTION_WH | Raw data ingestion |
| TRANSFORM_WH | Transformations, dbt, and Dynamic Tables |
| REPORTING_WH | Snowsight dashboards and reporting |

A separate COMPUTE_WH warehouse was used for query performance experimentation.

### Warehouse Configuration

The primary warehouses use:

- X-Small warehouse size.
- Automatic suspension after 60 seconds of inactivity.
- Automatic resumption when required.

### Resource Monitor

The environment setup script includes a resource monitor configuration with:

| Setting | Configured Value |
|---|---|
| Monthly credit quota | 30 credits |
| First notification | 50% |
| Second notification | 80% |
| Suspension threshold | 100% |
| Immediate suspension threshold | 110% |

These values represent the resource monitor configuration included in the setup worksheet.

Actual notification delivery and suspension behavior were not independently tested.

### Benefits and Trade-offs

Workload separation supports independent compute management for ingestion, transformation, and reporting.

Automatic suspension helps avoid unnecessary idle warehouse usage.

Frequent suspension and resumption can introduce startup latency and additional minimum billing periods.

Warehouse sizing and suspension settings should be adjusted according to actual workload patterns.

---

## 9. Optimization Techniques and Implementation Status

| Technique | Status |
|---|---|
| Selective date filtering | Demonstrated |
| Micro-partition pruning | Observed in Query Profile |
| Snowflake incremental CDC | Implemented |
| MERGE-based processing | Implemented |
| dbt incremental materialization | Implemented |
| Dynamic Table incremental refresh | Implemented |
| Workload-specific warehouses | Configured |
| Automatic warehouse suspension | Configured |
| Resource monitor | Included in setup SQL |
| Explicit clustering keys | Not implemented |
| Search Optimization Service | Not implemented |
| Production-scale cost benchmarking | Not performed |

---

## 10. Future Optimization Opportunities

- Evaluate clustering effectiveness as table volumes increase.
- Benchmark equivalent queries under consistent cache conditions.
- Compare incremental processing against full rebuilds.
- Monitor actual warehouse credit consumption by workload.
- Evaluate Dynamic Table refresh costs and target lag settings.
- Optimize MERGE target-table scanning for larger datasets.
- Introduce automated performance regression testing.
- Evaluate warehouse sizing based on execution history.

Optimization decisions should be based on measured workload behavior rather than introducing additional features without demonstrated requirements.

---

## 11. Engineering Takeaways

Performance optimization is not limited to making individual SQL queries faster.

It also involves:

- Reducing unnecessary data processing.
- Selecting appropriate materialization strategies.
- Maintaining incremental processing state.
- Managing compute resources according to workload requirements.
- Understanding the trade-offs between freshness, processing volume, and cost.
- Measuring improvements under clearly defined experimental conditions.

The platform demonstrates these principles through Snowflake Query Profile analysis, incremental processing, Dynamic Tables, and workload-specific compute configuration.

---

[Back to Project Overview](../README.md)
