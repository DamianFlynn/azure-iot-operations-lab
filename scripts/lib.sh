# Shared settings for the lab scripts. Source it; don't run it.
# Runs on the operator host with the lab's own Azure CLI context.
# Tenant and subscription come from lab.env (git-ignored; copy lab.env.example). Nothing
# identifying is hard-coded in the repository.
_libdir="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
[ -f "$_libdir/../lab.env" ] && . "$_libdir/../lab.env"
export AZURE_CONFIG_DIR="${AZURE_CONFIG_DIR:-$HOME/.azure}"
AZ="${AZ:-$(command -v az || echo "$HOME/.local/bin/az")}"
# azure-iot-ops authenticates through azure-identity's AzureCliCredential, which runs `az` from PATH.
export PATH="$(dirname "$AZ"):$PATH"
: "${LAB_SUBSCRIPTION_ID:?set LAB_SUBSCRIPTION_ID in lab.env}"
: "${LAB_TENANT_ID:?set LAB_TENANT_ID in lab.env}"
LAB_LOCATION="${LAB_LOCATION:-northeurope}"
LAB_RG="${LAB_RG:-rg-iot-lab-ne}"
LAB_VM="${LAB_VM:-vm-iot-lab-ne-edge01}"
LAB_ARC_MACHINE="${LAB_ARC_MACHINE:-edge01}"
LAB_CLUSTER="${LAB_CLUSTER:-k3s-iot-lab-edge01}"
LAB_SSH_KEY="${LAB_SSH_KEY:-$HOME/.ssh/iot-lab_ed25519}"
LAB_ADMIN="${LAB_ADMIN:-labadmin}"

# Stop unless the CLI is on exactly the lab subscription, in its home tenant.
assert_lab_subscription() {
  local got
  got=$("$AZ" account show --query "[id, tenantId, homeTenantId]" -o tsv | tr '\t\n' '  ')
  if [ "$got" != "$LAB_SUBSCRIPTION_ID $LAB_TENANT_ID $LAB_TENANT_ID " ]; then
    echo "REFUSING: az is not on the lab subscription in its home tenant" >&2
    return 1
  fi
}
