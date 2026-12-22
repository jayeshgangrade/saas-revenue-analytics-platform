
# ============================================================
# Project: SaaS Revenue & Customer Intelligence Platform
# Module: Customer Data Generator
# Purpose: Generate historical and incremental customer data
# ============================================================


# ------------------------------------------------------------
# 1. Import required libraries
# ------------------------------------------------------------

import pandas as pd
import random
import json

from faker import Faker
from pathlib import Path
from datetime import datetime, timezone, date
from upload_to_azure import upload_file


# Initialize Faker for synthetic data generation
fake = Faker()


# ------------------------------------------------------------
# 2. Configure project paths
# ------------------------------------------------------------

# Identify the project root directory
project_root = Path(__file__).resolve().parent.parent

# Define the directory where generated files will be stored
output_dir = project_root / "data"

# Create the directory if it does not already exist
output_dir.mkdir(parents=True, exist_ok=True)

# Define the JSON file used to track the next customer ID
state_file = output_dir / "generator_state.json"


# ------------------------------------------------------------
# 3. Load persistent state
# ------------------------------------------------------------

def load_state():
    """
    Read the previously saved generator state.

    If the state file does not exist, initialize the
    customer ID sequence from 10001.
    """

    if state_file.exists():

        with open(state_file, "r") as file:
            return json.load(file)

    return {"next_customer_id": 10001}


# ------------------------------------------------------------
# 4. Save persistent state
# ------------------------------------------------------------

def save_state(state):
    """
    Save the updated state to a JSON file so that future
    executions can continue from the next available ID.
    """

    with open(state_file, "w") as file:
        json.dump(state, file, indent=4)


# ------------------------------------------------------------
# 5. Generate synthetic customer records
# ------------------------------------------------------------

def generate_customers(
    num_customers,
    start_id,
    start_date,
    end_date
):
    """
    Generate synthetic customer records based on the
    requested volume, starting ID and signup date range.

    Returns:
        Pandas DataFrame containing customer records.
    """

    customers = []

    for i in range(num_customers):

        customer = {

            # Generate a sequential customer ID
            "customer_id": start_id + i,

            # Generate a synthetic customer name
            "customer_name": fake.name(),

            # Randomly assign a country
            "country": random.choice(
                ["USA", "India", "UK", "Canada", "Germany"]
            ),

            # Generate a signup date within the given range
            "signup_date": fake.date_between(
                start_date=start_date,
                end_date=end_date
            )
        }

        # Add the generated customer to the list
        customers.append(customer)

    # Convert the list of dictionaries into a DataFrame
    return pd.DataFrame(customers)


# ------------------------------------------------------------
# 6. Main execution
# ------------------------------------------------------------

def main():

    # Select the execution mode:
    # historical  -> Initial generation of 50,000 customers
    # incremental -> Generate 200 new customers per execution

    mode = "incremental"

    # Retrieve the previously saved state
    state = load_state()


    # --------------------------------------------------------
    # 7. Historical data generation configuration
    # --------------------------------------------------------

    if mode == "historical":

        # Prevent historical generation if the state
        # has already advanced beyond the initial ID
        if state["next_customer_id"] != 10001:

            raise ValueError(
                "Historical generation requires a fresh state."
            )

        # Set fixed seeds for reproducible historical data
        Faker.seed(42)
        random.seed(42)

        num_customers = 50000
        start_id = 10001

        # Define the historical business period
        start_date = date(2024, 1, 1)
        end_date = date(2026, 11, 30)


    # --------------------------------------------------------
    # 8. Incremental data generation configuration
    # --------------------------------------------------------

    elif mode == "incremental":

        # Ensure historical generation has been completed
        if state["next_customer_id"] < 60001:

            raise ValueError(
                "Complete historical generation first."
            )

        # Continue from the next available customer ID
        num_customers = 200
        start_id = state["next_customer_id"]

        # All new customers register on the current UTC date
        start_date = datetime.now(timezone.utc).date()
        end_date = start_date


    else:

        raise ValueError(
            "Invalid mode. Use historical or incremental."
        )


    # --------------------------------------------------------
    # 9. Generate customer data
    # --------------------------------------------------------

    print(f"Execution mode: {mode}")
    print(f"Generating {num_customers:,} customers...")

    df = generate_customers(
        num_customers=num_customers,
        start_id=start_id,
        start_date=start_date,
        end_date=end_date
    )


    # --------------------------------------------------------
    # 10. Generate a dynamic filename
    # --------------------------------------------------------

    # Use a UTC timestamp with microseconds to reduce
    # the possibility of filename collisions
    timestamp = datetime.now(timezone.utc).strftime(
        "%Y%m%d_%H%M%S_%f"
    )

    filename = f"customers_{mode}_{timestamp}.csv"

    # Construct the complete output file path
    file_path = output_dir / filename


    # --------------------------------------------------------
    # 11. Export customer data to CSV
    # --------------------------------------------------------

    # Exclude the Pandas DataFrame index from the CSV
    df.to_csv(file_path, index=False)

    print(f"File generated: {file_path}")

    # Automatically upload the generated CSV to Azure
    upload_file(
      local_file_path=file_path,
      target_folder="customers"
    )


    # --------------------------------------------------------
    # 12. Update and persist generator state
    # --------------------------------------------------------

    # Calculate the next available customer ID
    # Update state only after successful CSV generation
    state["next_customer_id"] = start_id + num_customers

    save_state(state)


    # --------------------------------------------------------
    # 13. Display execution summary
    # --------------------------------------------------------

    print("\n" + "=" * 50)
    print("CUSTOMER DATA GENERATION SUMMARY")
    print("=" * 50)

    print(f"Execution mode    : {mode}")
    print(f"Records generated : {len(df):,}")
    print(f"First customer ID : {start_id}")
    print(f"Last customer ID  : {start_id + num_customers - 1}")
    print(f"Next customer ID  : {state['next_customer_id']}")
    print(f"Signup start date : {start_date}")
    print(f"Signup end date   : {end_date}")
    print(f"Output filename   : {filename}")

    print("=" * 50)
    print("Data generation completed successfully.")


# ------------------------------------------------------------
# 14. Script entry point
# ------------------------------------------------------------

# Execute main() only when this script is run directly.
# Importing this module into another Python script will
# not automatically trigger customer data generation.

if __name__ == "__main__":
    main()
