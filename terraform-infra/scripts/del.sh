
#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

ACTIVE_RUN_FILE="$ROOT_DIR/.active-run"
STATE_DIR="$ROOT_DIR/.terraform-state"

if [[ ! -f "$ACTIVE_RUN_FILE" ]]; then
    echo "Error: No active run found. Nothing to destroy."
    exit 1
fi

RUN_ID="$(cat "$ACTIVE_RUN_FILE")"
STATE_FILE="$STATE_DIR/${RUN_ID}.tfstate"

if [[ ! -f "$STATE_FILE" ]]; then
    echo "Error: State file not found: $STATE_FILE"
    echo "Refusing to destroy without the correct Terraform state."
    exit 1
fi

export TF_VAR_run_id="$RUN_ID"

echo "Preparing to destroy infrastructure for run: $RUN_ID"

# Load cloud credentials and Azure resource-group configuration.
source "$ROOT_DIR/scripts/creds.sh"
source "$ROOT_DIR/scripts/azure-login.sh"

terraform init -reconfigure -backend-config="path=$STATE_FILE"

echo
echo "The following run will be destroyed: $RUN_ID"
echo "Terraform will ask for confirmation before proceeding."
echo

terraform destroy

# Only clear the active run marker after a successful destroy.
rm "$ACTIVE_RUN_FILE"

echo
echo "Infrastructure destroyed successfully."
echo "State file retained at: $STATE_FILE"
