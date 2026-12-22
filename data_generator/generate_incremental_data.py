
# ============================================================
# Project: SaaS Revenue & Customer Intelligence Platform
# Module: Incremental Business Data Generator
# Purpose: Simulate ongoing SaaS business activities
# ============================================================

import pandas as pd
import numpy as np
import random
import json

from pathlib import Path
from datetime import datetime, timezone, timedelta
from faker import Faker
from upload_to_azure import upload_file


# ------------------------------------------------------------
# 1. Configuration
# ------------------------------------------------------------

fake = Faker()
rng = np.random.default_rng()

PROJECT_ROOT = Path(__file__).resolve().parent.parent
DATA_DIR = PROJECT_ROOT / "data"

STATE_FILE = DATA_DIR / "generator_state.json"

NOW = datetime.now(timezone.utc)
TODAY = NOW.date()
UPDATED_AT = NOW.isoformat()

BATCH_TIMESTAMP = NOW.strftime("%Y%m%d_%H%M%S_%f")

NUM_CUSTOMERS = 200
NUM_NEW_SUBSCRIPTIONS = 150
NUM_UPGRADES = 30
NUM_DOWNGRADES = 10
NUM_CANCELLATIONS = 20
NUM_INVOICES = 500
NUM_USAGE = 5000
NUM_TICKETS = 100
NUM_TICKET_UPDATES = 30

UPLOAD_TO_AZURE = True

SUMMARY = []


# ------------------------------------------------------------
# 2. Read historical and previously generated incremental data
# ------------------------------------------------------------

def load_dataset(dataset_name, file_format):

    historical_files = sorted(
        DATA_DIR.glob(
            f"{dataset_name}_historical_*.{file_format}"
        )
    )

    incremental_files = sorted(
        DATA_DIR.glob(
            f"{dataset_name}_incremental_*.{file_format}"
        )
    )

    if not historical_files:
        raise FileNotFoundError(
            f"Historical data missing: {dataset_name}"
        )

    frames = []

    for file in historical_files + incremental_files:

        if file_format == "csv":
            df = pd.read_csv(file)

        elif file_format == "json":
            df = pd.read_json(
                file,
                lines=True,
                convert_dates=False
            )

        elif file_format == "parquet":
            df = pd.read_parquet(file)

        else:
            raise ValueError("Unsupported file format.")

        frames.append(df)

    return pd.concat(frames, ignore_index=True)


# ------------------------------------------------------------
# 3. Utility functions
# ------------------------------------------------------------

def next_id(df, column):

    return int(df[column].max()) + 1


def latest_records(df, key):

    # Incremental files are loaded after historical files.
    # Keep the latest version of each business record.

    return df.drop_duplicates(
        subset=[key],
        keep="last"
    ).copy()


def sample_records(df, count):

    return df.sample(
        n=min(count, len(df))
    ).copy()


def combine_records(existing, incoming, key):

    combined = pd.concat(
        [existing, incoming],
        ignore_index=True
    )

    return latest_records(combined, key)


# ------------------------------------------------------------
# 4. Generate incremental customers
# ------------------------------------------------------------

def generate_customers(customers):

    start_id = next_id(customers, "customer_id")

    # Respect the state maintained by our original generator.
    if STATE_FILE.exists():

        with open(STATE_FILE, "r") as file:
            state = json.load(file)

        start_id = max(
            start_id,
            state.get("next_customer_id", start_id)
        )

    records = []

    for i in range(NUM_CUSTOMERS):

        records.append({
            "customer_id": start_id + i,
            "customer_name": fake.name(),
            "country": random.choice([
                "USA",
                "India",
                "UK",
                "Canada",
                "Germany"
            ]),
            "signup_date": TODAY.isoformat()
        })

    return pd.DataFrame(records)


# ------------------------------------------------------------
# 5. Generate subscription activities
# ------------------------------------------------------------

def generate_subscriptions(
    subscriptions,
    new_customers,
    plans
):

    records = []

    start_id = next_id(
        subscriptions,
        "subscription_id"
    )

    plan_prices = plans.set_index(
        "plan_id"
    )["monthly_price"].to_dict()

    # A. New subscriptions

    selected_customers = sample_records(
        new_customers,
        NUM_NEW_SUBSCRIPTIONS
    )

    for i, customer in enumerate(
        selected_customers.itertuples(index=False)
    ):

        plan_id = random.choices(
            [1, 2, 3],
            weights=[55, 35, 10],
            k=1
        )[0]

        records.append({
            "subscription_id": start_id + i,
            "customer_id": customer.customer_id,
            "plan_id": plan_id,
            "start_date": TODAY.isoformat(),
            "cancellation_date": None,
            "subscription_status": "active",
            "monthly_amount": plan_prices[plan_id],
            "currency": "USD",
            "updated_at": UPDATED_AT
        })

    # B. Existing active subscriptions

    active = subscriptions[
        subscriptions["subscription_status"] == "active"
    ].copy()

    # C. Subscription upgrades

    upgrade_candidates = active[
        active["plan_id"] < 3
    ]

    upgrades = sample_records(
        upgrade_candidates,
        NUM_UPGRADES
    )

    for _, row in upgrades.iterrows():

        record = row.to_dict()

        new_plan = int(record["plan_id"]) + 1

        record["plan_id"] = new_plan
        record["monthly_amount"] = plan_prices[new_plan]
        record["updated_at"] = UPDATED_AT

        records.append(record)

    # Prevent multiple changes to the same subscription
    # within this batch.

    active = active[
        ~active["subscription_id"].isin(
            upgrades["subscription_id"]
        )
    ]

    # D. Subscription downgrades

    downgrade_candidates = active[
        active["plan_id"] > 1
    ]

    downgrades = sample_records(
        downgrade_candidates,
        NUM_DOWNGRADES
    )

    for _, row in downgrades.iterrows():

        record = row.to_dict()

        new_plan = int(record["plan_id"]) - 1

        record["plan_id"] = new_plan
        record["monthly_amount"] = plan_prices[new_plan]
        record["updated_at"] = UPDATED_AT

        records.append(record)

    active = active[
        ~active["subscription_id"].isin(
            downgrades["subscription_id"]
        )
    ]

    # E. Subscription cancellations

    cancellations = sample_records(
        active,
        NUM_CANCELLATIONS
    )

    for _, row in cancellations.iterrows():

        record = row.to_dict()

        record["subscription_status"] = "cancelled"
        record["cancellation_date"] = TODAY.isoformat()
        record["updated_at"] = UPDATED_AT

        records.append(record)

    return pd.DataFrame(
        records,
        columns=subscriptions.columns
    )


# ------------------------------------------------------------
# 6. Generate new invoices
# ------------------------------------------------------------

def generate_invoices(
    subscriptions,
    invoices,
    subscription_changes
):

    records = []

    start_id = next_id(invoices, "invoice_id")

    active = subscriptions[
        subscriptions["subscription_status"] == "active"
    ].copy()

    # Avoid generating multiple monthly invoices
    # for the same subscription.

    invoice_dates = pd.to_datetime(
        invoices["invoice_date"]
    )

    current_month = invoice_dates.dt.to_period("M") == (
        pd.Timestamp(TODAY).to_period("M")
    )

    already_billed = invoices.loc[
        current_month,
        "subscription_id"
    ]

    eligible = active[
        ~active["subscription_id"].isin(already_billed)
    ].copy()

    # Prioritize newly created subscriptions.

    new_subscription_ids = subscription_changes.loc[
        subscription_changes["start_date"].astype(str)
        == TODAY.isoformat(),
        "subscription_id"
    ]

    priority = eligible[
        eligible["subscription_id"].isin(
            new_subscription_ids
        )
    ]

    remaining = eligible[
        ~eligible["subscription_id"].isin(
            priority["subscription_id"]
        )
    ]

    priority = sample_records(priority, NUM_INVOICES)

    selected = pd.concat([
        priority,
        sample_records(
            remaining,
            NUM_INVOICES - len(priority)
        )
    ])

    for i, sub in enumerate(
        selected.itertuples(index=False)
    ):

        records.append({
            "invoice_id": start_id + i,
            "subscription_id": sub.subscription_id,
            "customer_id": sub.customer_id,
            "plan_id": sub.plan_id,
            "invoice_date": TODAY.isoformat(),
            "due_date": (
                TODAY + timedelta(days=15)
            ).isoformat(),
            "invoice_amount": sub.monthly_amount,
            "currency": "USD"
        })

    return pd.DataFrame(
        records,
        columns=invoices.columns
    )


# ------------------------------------------------------------
# 7. Generate payments and payment retries
# ------------------------------------------------------------

def generate_payments(
    payments,
    invoices,
    new_invoices
):

    records = []

    payment_id = next_id(
        payments,
        "payment_id"
    )

    # A. Payments against newly generated invoices

    for invoice in new_invoices.itertuples(index=False):

        # Some invoices remain unpaid.

        if random.random() < 0.05:
            continue

        status = random.choices(
            ["successful", "failed"],
            weights=[90, 10],
            k=1
        )[0]

        failure_reason = None

        if status == "failed":

            failure_reason = random.choice([
                "insufficient_funds",
                "card_expired",
                "payment_declined",
                "processing_error"
            ])

        records.append({
            "payment_id": payment_id,
            "invoice_id": invoice.invoice_id,
            "customer_id": invoice.customer_id,
            "payment_date": TODAY.isoformat(),
            "payment_amount": invoice.invoice_amount,
            "payment_status": status,
            "payment_method": random.choice([
                "credit_card",
                "debit_card",
                "bank_transfer",
                "paypal"
            ]),
            "failure_reason": failure_reason,
            "currency": "USD"
        })

        payment_id += 1

    # B. Retry previously failed payments.
    # Exclude invoices that have already been paid.

    successful_ids = payments.loc[
        payments["payment_status"] == "successful",
        "invoice_id"
    ]

    failed_ids = payments.loc[
        payments["payment_status"] == "failed",
        "invoice_id"
    ]

    retry_candidates = invoices[
        invoices["invoice_id"].isin(failed_ids)
        & ~invoices["invoice_id"].isin(successful_ids)
    ]

    retries = sample_records(
        retry_candidates,
        30
    )

    for invoice in retries.itertuples(index=False):

        records.append({
            "payment_id": payment_id,
            "invoice_id": invoice.invoice_id,
            "customer_id": invoice.customer_id,
            "payment_date": TODAY.isoformat(),
            "payment_amount": invoice.invoice_amount,
            "payment_status": "successful",
            "payment_method": "credit_card",
            "failure_reason": None,
            "currency": "USD"
        })

        payment_id += 1

    return pd.DataFrame(
        records,
        columns=payments.columns
    )


# ------------------------------------------------------------
# 8. Generate new product usage
# ------------------------------------------------------------

def generate_product_usage(
    subscriptions,
    existing_usage
):

    active = subscriptions[
        subscriptions["subscription_status"] == "active"
    ]

    sampled = active.sample(
        n=NUM_USAGE,
        replace=True
    ).reset_index(drop=True)

    start_id = next_id(
        existing_usage,
        "event_id"
    )

    # Generate timestamps between midnight UTC and now.

    midnight = NOW.replace(
        hour=0,
        minute=0,
        second=0,
        microsecond=0
    )

    elapsed_seconds = int(
        (NOW - midnight).total_seconds()
    )

    timestamps = [
        (
            midnight + timedelta(
                seconds=random.randint(
                    0,
                    elapsed_seconds
                )
            )
        ).replace(tzinfo=None)
        for _ in range(NUM_USAGE)
    ]

    return pd.DataFrame({

        "event_id": np.arange(
            start_id,
            start_id + NUM_USAGE
        ),

        "customer_id": sampled["customer_id"],

        "subscription_id": sampled["subscription_id"],

        "event_timestamp": timestamps,

        "event_type": rng.choice([
            "login",
            "dashboard_view",
            "report_export",
            "api_request",
            "feature_used"
        ], size=NUM_USAGE),

        "session_duration_seconds": rng.integers(
            10,
            3600,
            size=NUM_USAGE
        ),

        "device_type": rng.choice(
            ["desktop", "mobile", "tablet"],
            size=NUM_USAGE
        )
    })


# ------------------------------------------------------------
# 9. Generate support tickets and ticket updates
# ------------------------------------------------------------

def generate_support_tickets(
    customers,
    tickets
):

    records = []

    start_id = next_id(tickets, "ticket_id")

    selected = customers.sample(
        n=NUM_TICKETS,
        replace=True
    )

    # A. New support tickets

    for i, customer in enumerate(
        selected.itertuples(index=False)
    ):

        records.append({

            "ticket_id": start_id + i,

            "customer_id": customer.customer_id,

            "category": random.choice([
                "billing",
                "technical_issue",
                "account_access",
                "feature_request",
                "subscription"
            ]),

            "priority": random.choice([
                "low",
                "medium",
                "high",
                "critical"
            ]),

            "ticket_status": "open",
            "created_at": UPDATED_AT,
            "resolved_at": None,
            "satisfaction_score": None
        })

    # B. Resolve previously open tickets

    unresolved = tickets[
        tickets["ticket_status"].isin([
            "open",
            "in_progress"
        ])
    ]

    selected_updates = sample_records(
        unresolved,
        NUM_TICKET_UPDATES
    )

    for _, row in selected_updates.iterrows():

        record = row.to_dict()

        record["ticket_status"] = "resolved"
        record["resolved_at"] = UPDATED_AT
        record["satisfaction_score"] = random.randint(1, 5)

        records.append(record)

    return pd.DataFrame(
        records,
        columns=tickets.columns
    )


# ------------------------------------------------------------
# 10. Save incremental files
# ------------------------------------------------------------

def save_dataset(df, dataset_name, file_format):

    if df.empty:
        return

    filename = (
        f"{dataset_name}_incremental_"
        f"{BATCH_TIMESTAMP}.{file_format}"
    )

    file_path = DATA_DIR / filename

    if file_format == "csv":

        df.to_csv(
            file_path,
            index=False
        )

    elif file_format == "json":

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

    SUMMARY.append({
        "dataset": dataset_name,
        "records": len(df),
        "format": file_format,
        "path": file_path
    })

    print(
        f"Generated {dataset_name}: "
        f"{len(df):,} records"
    )


# ------------------------------------------------------------
# 11. Main execution
# ------------------------------------------------------------

def main():

    print("=" * 60)
    print("SAAS INCREMENTAL DATA GENERATION")
    print("=" * 60)

    # Load the latest available business data.

    customers = latest_records(
        load_dataset("customers", "csv"),
        "customer_id"
    )

    plans = load_dataset("plans", "csv")

    subscriptions = latest_records(
        load_dataset("subscriptions", "csv"),
        "subscription_id"
    )

    invoices = latest_records(
        load_dataset("invoices", "csv"),
        "invoice_id"
    )

    payments = latest_records(
        load_dataset("payments", "json"),
        "payment_id"
    )

    usage = load_dataset(
        "product_usage",
        "parquet"
    )

    tickets = latest_records(
        load_dataset("support_tickets", "json"),
        "ticket_id"
    )

    # Generate new customers.

    new_customers = generate_customers(customers)

    all_customers = combine_records(
        customers,
        new_customers,
        "customer_id"
    )

    # Generate subscription changes.

    subscription_changes = generate_subscriptions(
        subscriptions,
        new_customers,
        plans
    )

    all_subscriptions = combine_records(
        subscriptions,
        subscription_changes,
        "subscription_id"
    )

    # Generate new invoices.

    new_invoices = generate_invoices(
        all_subscriptions,
        invoices,
        subscription_changes
    )

    # Generate payments.

    new_payments = generate_payments(
        payments,
        invoices,
        new_invoices
    )

    # Generate usage events.

    new_usage = generate_product_usage(
        all_subscriptions,
        usage
    )

    # Generate support activities.

    ticket_changes = generate_support_tickets(
        all_customers,
        tickets
    )

    # Save all files locally before uploading.

    save_dataset(
        new_customers,
        "customers",
        "csv"
    )

    save_dataset(
        subscription_changes,
        "subscriptions",
        "csv"
    )

    save_dataset(
        new_invoices,
        "invoices",
        "csv"
    )

    save_dataset(
        new_payments,
        "payments",
        "json"
    )

    save_dataset(
        new_usage,
        "product_usage",
        "parquet"
    )

    save_dataset(
        ticket_changes,
        "support_tickets",
        "json"
    )

    # Upload generated files to Azure.

    if UPLOAD_TO_AZURE:

        for item in SUMMARY:

            upload_file(
                local_file_path=item["path"],
                target_folder=item["dataset"]
            )

    # Update customer ID state.

    state = {}

    if STATE_FILE.exists():

        with open(STATE_FILE, "r") as file:
            state = json.load(file)

    state["next_customer_id"] = next_id(
        all_customers,
        "customer_id"
    )

    with open(STATE_FILE, "w") as file:

        json.dump(
            state,
            file,
            indent=4
        )

    # Display execution summary.

    summary_df = pd.DataFrame(SUMMARY)

    print("\n" + "=" * 60)
    print("INCREMENTAL DATA GENERATION SUMMARY")
    print("=" * 60)

    print(
        summary_df[
            ["dataset", "records", "format"]
        ].to_string(index=False)
    )

    print(
        f"\nTotal incremental records: "
        f"{summary_df['records'].sum():,}"
    )

    print("=" * 60)
    print("Incremental generation completed successfully.")


# ------------------------------------------------------------
# 12. Script entry point
# ------------------------------------------------------------

if __name__ == "__main__":
    main()
