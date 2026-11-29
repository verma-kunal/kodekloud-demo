#!/bin/bash

set -e

# Load credentials
source ./creds.sh

# Authenticate with Azure
az login \
  --service-principal \
  --username "$ARM_CLIENT_ID" \
  --password "$ARM_CLIENT_SECRET" \
  --tenant "$ARM_TENANT_ID" \
  --output none

# Automatically discover the active subscription
export ARM_SUBSCRIPTION_ID=$(az account show --query id -o tsv)

# Validate
if [ -z "$ARM_SUBSCRIPTION_ID" ]; then
  echo "ERROR: Could not discover Azure subscription ID."
  exit 1
fi

echo "Azure authentication successful."
echo "Subscription ID: $ARM_SUBSCRIPTION_ID"