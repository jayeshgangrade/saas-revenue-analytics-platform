
# ============================================================
# Project: SaaS Revenue & Customer Intelligence Platform
# Module: SaaS Business Data Generator
# Purpose: Generate interconnected historical business datasets
#          and upload them to Azure Data Lake Storage
# ============================================================

import pandas as pd
import numpy as np
import random

from pathlib import Path
from datetime import datetime, timezone, date, timedelta
from faker import Faker
from upload_to_azure import upload_file


# ------------------------------------------------------------
# 1. Configuration
# ------------------------------------------------------------

fake = Faker()

Faker.seed(42)
random.seed(42)

rng = np.random.default_rng(42)

PROJECT_ROOT = Path(__file__).resolve().parent.parent
DATA_DIR = PROJECT_ROOT / "data"

DATA_DIR.mkdir(parents=True, exist_ok=True)

HISTORICAL_END_DATE = date(2026, 11, 30)

NUM_SUBSCRIPTIONS = 60000
NUM_USAGE_RECORDS = 1000000
NUM_SUPPORT_TICKETS = 25000

# Set to False if you only want to generate local files
UPLOAD_TO_AZURE = True

BATCH_TIMESTAMP = datetime.now(timezone.utc).strftime(
    "%Y%m%d_%H%M%S_%f"
)


# ------------------------------------------------------------
# 2. Load existing historical customer data
# ------------------------------------------------------------

def load_customers():

    files = list(
        DATA_DIR.glob("customers_historical_*.csv")
    )

    if len(files) != 1:
        raise ValueError(
            "Expected exactly one historical customer CSV."
        )

    customers = pd.read_csv(
        files[0],
        parse_dates=["signup_date"]
    )

    if customers["customer_id"].duplicated().any():
        raise ValueError("Duplicate customer IDs detected.")

    if customers["signup_date"].isna().any():
        raise ValueError("Missing customer signup dates.")

    customers = customers[
        customers["signup_date"].dt.date
        <= HISTORICAL_END_DATE
    ].copy()

    if customers.empty:
        raise ValueError("No eligible historical customers.")

    print(f"Loaded {len(customers):,} historical customers.")

    return customers


# ------------------------------------------------------------
# 3. Generate subscription plans
# ------------------------------------------------------------

def generate_plans():

    plans = [
        {
            "plan_id": 1,
            "plan_name": "Basic",
            "monthly_price": 29.00,
            "currency": "USD",
            "max_users": 5
        },
        {
            "plan_id": 2,
            "plan_name": "Professional",
            "monthly_price": 79.00,
            "currency": "USD",
            "max_users": 25
        },
        {
            "plan_id": 3,
            "plan_name": "Enterprise",
            "monthly_price": 199.00,
            "currency": "USD",
            "max_users": 100
        }
    ]

    return pd.DataFrame(plans)


# ------------------------------------------------------------
# 4. Generate customer subscriptions
# ------------------------------------------------------------

def generate_subscriptions(customers, plans):

    subscriptions = []

    customer_records = customers.to_dict("records")

    plan_prices = plans.set_index(
        "plan_id"
    )["monthly_price"].to_dict()

    # Some customers may hold multiple subscriptions
    for i in range(NUM_SUBSCRIPTIONS):

        customer = random.choice(customer_records)

        signup_date = customer["signup_date"].date()

        # Subscription cannot begin before customer signup
        start_date = fake.date_between(
            start_date=signup_date,
            end_date=HISTORICAL_END_DATE
        )

        plan_id = random.choices(
            [1, 2, 3],
            weights=[55, 35, 10],
            k=1
        )[0]

        status = random.choices(
            ["active", "cancelled"],
            weights=[82, 18],
            k=1
        )[0]

        cancellation_date = None

        if status == "cancelled":

            cancellation_date = fake.date_between(
                start_date=start_date,
                end_date=HISTORICAL_END_DATE
            )

        updated_at = (
            cancellation_date
            if cancellation_date is not None
            else start_date
        )

        subscriptions.append({
            "subscription_id": 100001 + i,
            "customer_id": customer["customer_id"],
            "plan_id": plan_id,
            "start_date": start_date,
            "cancellation_date": cancellation_date,
            "subscription_status": status,
            "monthly_amount": plan_prices[plan_id],
            "currency": "USD",
            "updated_at": updated_at
        })

    return pd.DataFrame(subscriptions)


# ------------------------------------------------------------
# 5. Generate monthly invoices
# ------------------------------------------------------------

def generate_invoices(subscriptions):

    invoices = []

    invoice_id = 1000001

    for sub in subscriptions.itertuples(index=False):

        billing_date = pd.Timestamp(sub.start_date)

        # Stop billing when the subscription is cancelled
        end_date = pd.Timestamp(
            sub.cancellation_date
            if sub.cancellation_date is not None
            else HISTORICAL_END_DATE
        )

        billing_number = 0

        # Generate monthly invoices during subscription life
        # Limit to 8 invoices per subscription for this project
        while (
            billing_date <= end_date
            and billing_number < 8
        ):

            due_date = billing_date + pd.Timedelta(days=15)

            invoices.append({
                "invoice_id": invoice_id,
                "subscription_id": sub.subscription_id,
                "customer_id": sub.customer_id,
                "plan_id": sub.plan_id,
                "invoice_date": billing_date.date(),
                "due_date": due_date.date(),
                "invoice_amount": sub.monthly_amount,
                "currency": "USD"
            })

            invoice_id += 1
            billing_number += 1

            # Calculate the next monthly billing date
            billing_date = (
                pd.Timestamp(sub.start_date)
                + pd.DateOffset(months=billing_number)
            )

    return pd.DataFrame(invoices)


# ------------------------------------------------------------
# 6. Generate payment transactions
# ------------------------------------------------------------

def generate_payments(invoices):

    payments = []

    payment_id = 2000001

    for invoice in invoices.itertuples(index=False):

        # Some invoices remain unpaid
        if random.random() < 0.05:
            continue

        payment_status = random.choices(
            ["successful", "failed"],
            weights=[90, 10],
            k=1
        )[0]

        payment_date = invoice.invoice_date + timedelta(
            days=random.randint(0, 20)
        )

        # Do not generate payments beyond historical period
        if payment_date > HISTORICAL_END_DATE:
            continue

        payment_method = random.choice([
            "credit_card",
            "debit_card",
            "bank_transfer",
            "paypal"
        ])

        failure_reason = None

        if payment_status == "failed":

            failure_reason = random.choice([
                "insufficient_funds",
                "card_expired",
                "payment_declined",
                "processing_error"
            ])

        payments.append({
            "payment_id": payment_id,
            "invoice_id": invoice.invoice_id,
            "customer_id": invoice.customer_id,
            "payment_date": payment_date,
            "payment_amount": invoice.invoice_amount,
            "payment_status": payment_status,
            "payment_method": payment_method,
            "failure_reason": failure_reason,
            "currency": "USD"
        })

        payment_id += 1

        # Simulate a successful retry for some failed payments
        if (
            payment_status == "failed"
            and random.random() < 0.60
        ):

            retry_date = payment_date + timedelta(
                days=random.randint(1, 5)
            )

            if retry_date <= HISTORICAL_END_DATE:

                payments.append({
                    "payment_id": payment_id,
                    "invoice_id": invoice.invoice_id,
                    "customer_id": invoice.customer_id,
                    "payment_date": retry_date,
                    "payment_amount": invoice.invoice_amount,
                    "payment_status": "successful",
                    "payment_method": payment_method,
                    "failure_reason": None,
                    "currency": "USD"
                })

                payment_id += 1

    return pd.DataFrame(payments)


# ------------------------------------------------------------
# 7. Generate product usage events
# ------------------------------------------------------------

def generate_product_usage(subscriptions):

    # Randomly select subscriptions for usage events
    sampled = subscriptions.sample(
        n=NUM_USAGE_RECORDS,
        replace=True,
        random_state=42
    ).reset_index(drop=True)

    start_dates = pd.to_datetime(
        sampled["start_date"]
    )

    end_dates = pd.to_datetime(
        sampled["cancellation_date"]
    ).fillna(pd.Timestamp(HISTORICAL_END_DATE))

    # Calculate valid usage period for each subscription
    duration_days = (
        end_dates - start_dates
    ).dt.days.to_numpy()

    # Generate random offsets within subscription lifetime
    offsets = (
        rng.random(NUM_USAGE_RECORDS)
        * (duration_days + 1)
    ).astype(int)

    event_dates = (
        start_dates
        + pd.to_timedelta(offsets, unit="D")
    )

    # Generate event timestamps
    event_timestamps = (
        event_dates
        + pd.to_timedelta(
            rng.integers(
                0,
                86400,
                size=NUM_USAGE_RECORDS
            ),
            unit="s"
        )
    )

    usage = pd.DataFrame({
        "event_id": np.arange(
            3000001,
            3000001 + NUM_USAGE_RECORDS
        ),
        "customer_id": sampled["customer_id"],
        "subscription_id": sampled["subscription_id"],
        "event_timestamp": event_timestamps,

        "event_type": rng.choice(
            [
                "login",
                "dashboard_view",
                "report_export",
                "api_request",
                "feature_used"
            ],
            size=NUM_USAGE_RECORDS,
            p=[0.25, 0.30, 0.15, 0.20, 0.10]
        ),

        "session_duration_seconds": rng.integers(
            10,
            3600,
            size=NUM_USAGE_RECORDS
        ),

        "device_type": rng.choice(
            ["desktop", "mobile", "tablet"],
            size=NUM_USAGE_RECORDS,
            p=[0.70, 0.25, 0.05]
        )
    })

    return usage


# ------------------------------------------------------------
# 8. Generate customer support tickets
# ------------------------------------------------------------

def generate_support_tickets(customers):

    tickets = []

    customer_records = customers.to_dict("records")

    for i in range(NUM_SUPPORT_TICKETS):

        customer = random.choice(customer_records)

        created_date = fake.date_between(
            start_date=customer["signup_date"].date(),
            end_date=HISTORICAL_END_DATE
        )

        created_at = datetime.combine(
            created_date,
            datetime.min.time()
        ) + timedelta(
            seconds=random.randint(0, 86399)
        )

        status = random.choices(
            ["resolved", "open", "in_progress"],
            weights=[80, 12, 8],
            k=1
        )[0]

        resolved_at = None

        if status == "resolved":

            candidate = created_at + timedelta(
                hours=random.randint(1, 120)
            )

            if candidate.date() <= HISTORICAL_END_DATE:
                resolved_at = candidate
            else:
                status = "in_progress"

        satisfaction_score = (
            random.randint(1, 5)
            if status == "resolved"
            else None
        )

        tickets.append({
            "ticket_id": 4000001 + i,
            "customer_id": customer["customer_id"],

            "category": random.choice([
                "billing",
                "technical_issue",
                "account_access",
                "feature_request",
                "subscription"
            ]),

            "priority": random.choices(
                ["low", "medium", "high", "critical"],
                weights=[35, 40, 20, 5],
                k=1
            )[0],

            "ticket_status": status,
            "created_at": created_at,
            "resolved_at": resolved_at,
            "satisfaction_score": satisfaction_score
        })

    return pd.DataFrame(tickets)


# ------------------------------------------------------------
# 9. Save datasets locally and upload to Azure
# ------------------------------------------------------------

def save_dataset(df, dataset_name, file_format):

    filename = (
        f"{dataset_name}_historical_"
        f"{BATCH_TIMESTAMP}.{file_format}"
    )

    file_path = DATA_DIR / filename

    if file_format == "csv":

        df.to_csv(
            file_path,
            index=False
        )

    elif file_format == "json":

        # Newline-delimited JSON for Snowflake ingestion
        df.to_json(
            file_path,
            orient="records",
            lines=True,
            date_format="iso"
        )

    elif file_format == "parquet":

        df.to_parquet(
            file_path,
            index=False,
            engine="pyarrow",
            compression="snappy"
        )

    else:

        raise ValueError(
            f"Unsupported file format: {file_format}"
        )

    print(
        f"Generated {dataset_name}: "
        f"{len(df):,} records"
    )

    print(f"Local file: {file_path}")

    if UPLOAD_TO_AZURE:

        upload_file(
            local_file_path=file_path,
            target_folder=dataset_name
        )

    return {
        "dataset": dataset_name,
        "records": len(df),
        "format": file_format,
        "filename": filename
    }


# ------------------------------------------------------------
# 10. Validate relationships between datasets
# ------------------------------------------------------------

def validate_data(
    customers,
    plans,
    subscriptions,
    invoices,
    payments,
    usage,
    tickets
):

    # Check primary key uniqueness
    datasets = [
        (customers, "customer_id"),
        (plans, "plan_id"),
        (subscriptions, "subscription_id"),
        (invoices, "invoice_id"),
        (payments, "payment_id"),
        (usage, "event_id"),
        (tickets, "ticket_id")
    ]

    for df, key in datasets:

        if df[key].isna().any():
            raise ValueError(f"Missing values in {key}")

        if df[key].duplicated().any():
            raise ValueError(f"Duplicate values in {key}")

    # Check foreign key relationships
    relationships = [
        (
            subscriptions, "customer_id",
            customers, "customer_id"
        ),
        (
            subscriptions, "plan_id",
            plans, "plan_id"
        ),
        (
            invoices, "subscription_id",
            subscriptions, "subscription_id"
        ),
        (
            payments, "invoice_id",
            invoices, "invoice_id"
        ),
        (
            usage, "subscription_id",
            subscriptions, "subscription_id"
        ),
        (
            tickets, "customer_id",
            customers, "customer_id"
        )
    ]

    for child, child_key, parent, parent_key in relationships:

        invalid = ~child[child_key].isin(
            parent[parent_key]
        )

        if invalid.any():
            raise ValueError(
                f"Invalid relationship: {child_key}"
            )

    print("\nPrimary and foreign key validation passed.")


# ------------------------------------------------------------
# 11. Main execution
# ------------------------------------------------------------

def main():

    print("=" * 60)
    print("SAAS HISTORICAL DATA GENERATION")
    print("=" * 60)

    # Prevent accidental regeneration of historical datasets
    dataset_names = [
        "plans",
        "subscriptions",
        "invoices",
        "payments",
        "product_usage",
        "support_tickets"
    ]

    for dataset_name in dataset_names:

        existing_files = list(
            DATA_DIR.glob(
                f"{dataset_name}_historical_*"
            )
        )

        if existing_files:
            raise ValueError(
                f"Historical files already exist for "
                f"{dataset_name}. Do not regenerate blindly."
            )

    # Generate datasets in dependency order
    customers = load_customers()

    print("\nGenerating plans...")
    plans = generate_plans()

    print("Generating subscriptions...")
    subscriptions = generate_subscriptions(
        customers,
        plans
    )

    print("Generating invoices...")
    invoices = generate_invoices(subscriptions)

    print("Generating payments...")
    payments = generate_payments(invoices)

    print("Generating product usage...")
    usage = generate_product_usage(subscriptions)

    print("Generating support tickets...")
    tickets = generate_support_tickets(customers)

    # Validate all datasets before uploading
    validate_data(
        customers,
        plans,
        subscriptions,
        invoices,
        payments,
        usage,
        tickets
    )

    # Export and upload each dataset
    summary = []

    summary.append(
        save_dataset(plans, "plans", "csv")
    )

    summary.append(
        save_dataset(
            subscriptions,
            "subscriptions",
            "csv"
        )
    )

    summary.append(
        save_dataset(invoices, "invoices", "csv")
    )

    summary.append(
        save_dataset(payments, "payments", "json")
    )

    summary.append(
        save_dataset(
            usage,
            "product_usage",
            "parquet"
        )
    )

    summary.append(
        save_dataset(
            tickets,
            "support_tickets",
            "json"
        )
    )

    # Display final execution summary
    summary_df = pd.DataFrame(summary)

    print("\n" + "=" * 60)
    print("DATA GENERATION SUMMARY")
    print("=" * 60)

    print(
        summary_df[
            ["dataset", "records", "format"]
        ].to_string(index=False)
    )

    total_records = (
        len(customers)
        + summary_df["records"].sum()
    )

    print(
        f"\nTotal historical records: "
        f"{total_records:,}"
    )

    print("=" * 60)
    print("Data generation completed successfully.")


# ------------------------------------------------------------
# 12. Script entry point
# ------------------------------------------------------------

if __name__ == "__main__":
    main()
