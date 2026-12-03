
#!/usr/bin/env bash
set -euo pipefail

# Always run Terraform from the project root.
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

ACTIVE_RUN_FILE="$ROOT_DIR/.active-run"
STATE_DIR="$ROOT_DIR/.terraform-state"

mkdir -p "$STATE_DIR"

# Reuse the existing run ID if a previous run is still active.
if [[ -f "$ACTIVE_RUN_FILE" ]]; then
    RUN_ID="$(cat "$ACTIVE_RUN_FILE")"
    echo "Resuming existing infrastructure run: $RUN_ID"
else
    # Generate a unique, lowercase ID for this run.
    RUN_ID="r$(date -u +%Y%m%d%H%M%S)-$(uuidgen | tr '[:upper:]' '[:lower:]' | cut -c1-8)"
    printf '%s\n' "$RUN_ID" > "$ACTIVE_RUN_FILE"
    echo "Starting new infrastructure run: $RUN_ID"
fi  

export TF_VAR_run_id="$RUN_ID"

STATE_FILE="$STATE_DIR/${RUN_ID}.tfstate"
PLAN_FILE="$STATE_DIR/${RUN_ID}.tfplan"

# Load cloud credentials and Azure resource-group configuration.
source "$ROOT_DIR/scripts/creds.sh"
source "$ROOT_DIR/scripts/azure-login.sh"

echo "Initializing Terraform with state: $STATE_FILE"
terraform init -reconfigure -backend-config="path=$STATE_FILE"

echo "Checking Terraform formatting..."
terraform fmt -check -recursive

echo "Validating Terraform configuration..."
terraform validate

echo "Generating execution plan..."
terraform plan -out="$PLAN_FILE"

echo "Applying infrastructure..."
terraform apply "$PLAN_FILE"

echo
echo "Infrastructure provisioning completed."
echo "Run ID: $RUN_ID"
echo "State file: $STATE_FILE"
