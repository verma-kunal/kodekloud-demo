#!/usr/bin/env bash
set -euo pipefail

# Generate K3s agent installation commands from the current Terraform state.
# Run this script from the Terraform root directory, or keep it in that directory.

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
cd "$PROJECT_DIR"

if ! command -v terraform >/dev/null 2>&1; then
  echo "Error: terraform is not installed or not on PATH." >&2
  exit 1
fi

terraform output -json >/dev/null 2>&1 || {
  echo "Error: Terraform outputs are unavailable. Run terraform apply first." >&2
  exit 1
}

get_output() {
  local name="$1"
  local value

  if ! value="$(terraform output -raw "$name" 2>/dev/null)"; then
    echo "Error: Could not read Terraform output: $name" >&2
    exit 1
  fi

  if [[ -z "$value" ]]; then
    echo "Error: Terraform output '$name' is empty." >&2
    exit 1
  fi

  printf '%s' "$value"
}

K3S_SERVER_URL="$(get_output k3s_server_url)"

AWS_PRIVATE_IP="$(get_output aws_worker_private_ip)"
AWS_PUBLIC_IP="$(get_output aws_worker_public_ip)"

AZURE_PRIVATE_IP="$(get_output azure_worker_private_ip)"
AZURE_PUBLIC_IP="$(get_output azure_worker_public_ip)"

GCP_PRIVATE_IP="$(get_output gcp_worker_private_ip)"
GCP_PUBLIC_IP="$(get_output gcp_worker_public_ip)"

# Keep this aligned with the K3s server version.
# Override when running the script, for example:
# K3S_VERSION="vX.Y.Z+k3s1" ./generate-k3s-agent-commands.sh
K3S_VERSION="${K3S_VERSION:-v1.37.2+k3s1}"

cat <<EOF
============================================================
K3s AGENT INSTALLATION COMMANDS
Generated from the current Terraform state
============================================================

K3s server URL: ${K3S_SERVER_URL}
K3s version:    ${K3S_VERSION}

IMPORTANT:
1. Replace REPLACE_WITH_JOIN_TOKEN with your K3s join token.
2. Run each command on its corresponding VM.
3. Ensure the K3s server is configured for multi-cloud
   WireGuard networking (see the note below).

------------------------------------------------------------
1. AWS WORKER
------------------------------------------------------------

curl -sfL https://get.k3s.io | \\
  K3S_URL="${K3S_SERVER_URL}" \\
  K3S_TOKEN="K1053b99f47a91e9299a0f55f7b09d128ac9e8a6aaa827f950c501dd42ff609ba80::server:17199ae424538bf973b5a1ebb8ff6c9e" \\
  INSTALL_K3S_VERSION="${K3S_VERSION}" \\
  sh -s - agent \\
    --node-name aws-worker \\
    --node-ip "${AWS_PRIVATE_IP}" \\
    --node-external-ip "${AWS_PUBLIC_IP}" \\
    --node-label "cloud=aws" \\
    --node-label "app-placement=active"

------------------------------------------------------------
2. AZURE WORKER
------------------------------------------------------------

curl -sfL https://get.k3s.io | \\
  K3S_URL="${K3S_SERVER_URL}" \\
  K3S_TOKEN="K1053b99f47a91e9299a0f55f7b09d128ac9e8a6aaa827f950c501dd42ff609ba80::server:17199ae424538bf973b5a1ebb8ff6c9e" \\
  INSTALL_K3S_VERSION="${K3S_VERSION}" \\
  sh -s - agent \\
    --node-name azure-worker \\
    --node-ip "${AZURE_PRIVATE_IP}" \\
    --node-external-ip "${AZURE_PUBLIC_IP}" \\
    --node-label "cloud=azure" \\
    --node-label "app-placement=active"

------------------------------------------------------------
3. GCP WORKER
------------------------------------------------------------

curl -sfL https://get.k3s.io | \\
  K3S_URL="${K3S_SERVER_URL}" \\
  K3S_TOKEN="K1053b99f47a91e9299a0f55f7b09d128ac9e8a6aaa827f950c501dd42ff609ba80::server:17199ae424538bf973b5a1ebb8ff6c9e" \\
  INSTALL_K3S_VERSION="${K3S_VERSION}" \\
  sh -s - agent \\
    --node-name gcp-worker \\
    --node-ip "${GCP_PRIVATE_IP}" \\
    --node-external-ip "${GCP_PUBLIC_IP}" \\
    --node-label "cloud=gcp" \\
    --node-label "app-placement=active"

============================================================
END
============================================================
EOF
