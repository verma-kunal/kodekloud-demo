#!/bin/bash

# Authenticate with Azure.
if ! az login \
  --service-principal \
  --username "$ARM_CLIENT_ID" \
  --password "$ARM_CLIENT_SECRET" \
  --tenant "$ARM_TENANT_ID" \
  --output none; then
  echo "ERROR: Azure authentication failed."
  return 1 2>/dev/null || exit 1
fi

# Discover the active subscription.
ARM_SUBSCRIPTION_ID="$(az account show --query id -o tsv)" || {
  echo "ERROR: Could not discover Azure subscription ID."
  return 1 2>/dev/null || exit 1
}

if [ -z "$ARM_SUBSCRIPTION_ID" ]; then
  echo "ERROR: Azure subscription ID is empty."
  return 1 2>/dev/null || exit 1
fi

export ARM_SUBSCRIPTION_ID

echo "Azure authentication successful."
echo "Subscription ID: $ARM_SUBSCRIPTION_ID"

# Automatically discover the KodeKloud resource group.
RESOURCE_GROUP_NAMES="$(az group list \
  --query "[?starts_with(name, 'kml_rg_main-')].name" \
  --output tsv)" || {
    echo "ERROR: Could not discover Azure resource groups."
    return 1 2>/dev/null || exit 1
}

# Ensure exactly one matching resource group exists.
RESOURCE_GROUP_COUNT="$(printf '%s\n' "$RESOURCE_GROUP_NAMES" |
  awk 'NF { count++ } END { print count+0 }')"

if [ "$RESOURCE_GROUP_COUNT" -ne 1 ]; then
  echo "ERROR: Expected exactly one matching resource group."
  echo "Found: $RESOURCE_GROUP_COUNT"
  printf '%s\n' "$RESOURCE_GROUP_NAMES"
  return 1 2>/dev/null || exit 1
fi

# Pass the discovered name to Terraform.
export TF_VAR_azure_resource_group_name="$RESOURCE_GROUP_NAMES"

echo "Azure resource group: $TF_VAR_azure_resource_group_name"