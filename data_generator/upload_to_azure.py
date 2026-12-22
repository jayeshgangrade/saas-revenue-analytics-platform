from azure.identity import AzureCliCredential
from azure.storage.blob import BlobServiceClient
from pathlib import Path


# Azure Storage configuration
ACCOUNT_NAME = "stsaasanalyticsdev01"
CONTAINER_NAME = "landing"

# Azure Storage endpoint
ACCOUNT_URL = f"https://{ACCOUNT_NAME}.blob.core.windows.net"

# Authenticate using the existing Azure CLI login
credential = AzureCliCredential()

# Establish a client for Azure Blob Storage
blob_service_client = BlobServiceClient(
    account_url=ACCOUNT_URL,
    credential=credential
)

# Get a client for the landing container
container_client = blob_service_client.get_container_client(
    CONTAINER_NAME
)

def upload_file(local_file_path, target_folder):

    # Convert the input into a Path object
    local_file_path = Path(local_file_path)

    # Check whether the local file exists
    if not local_file_path.is_file():
        raise FileNotFoundError(local_file_path)

    # Construct the destination path in Azure
    blob_name = f"{target_folder}/{local_file_path.name}"

    # Create a client for the individual blob
    blob_client = container_client.get_blob_client(
        blob_name
    )

    # Open the local file in binary read mode
    with open(local_file_path, "rb") as file:

        # Upload the file without overwriting existing files
        blob_client.upload_blob(
            file,
            overwrite=False
        )

    print(f"Successfully uploaded: {blob_name}")
