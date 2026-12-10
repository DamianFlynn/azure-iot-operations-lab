#!/usr/bin/env bash
# Part 1: install the Connected Machine agent and onboard the VM with the RG-scoped onboarding SP.
# Runs on the operator host. Prereqs: infra/lab deployed, scripts/vm/arc-eval-prep.sh run on the VM.
# The secret lives 2 days, is stored only in the lab Key Vault, crosses to the VM once on SSH stdin
# into a root-only file that is shredded right after `azcmagent connect`, and is revoked afterwards.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
assert_lab_subscription
VMSSH="${VMSSH:?set VMSSH to the command that runs a shell command on the VM}"
APPID=$("$AZ" ad app list --filter "uniqueName eq 'iot-lab-ne-arc-onboarding'" --query "[0].appId" -o tsv)
KV=$("$AZ" keyvault list -g "$LAB_RG" --query "[0].name" -o tsv)
END=$(date -u -v+2d +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d '+2 days' +%Y-%m-%dT%H:%M:%SZ)
CRED="arc-onboarding-$(date -u +%Y-%m-%d)"

umask 077; T=$(mktemp)
"$AZ" ad app credential reset --id "$APPID" --append --display-name "$CRED" --end-date "$END" --query password -o tsv 2>/dev/null > "$T"
"$AZ" keyvault secret set --vault-name "$KV" --name arc-onboarding-sp-secret --file "$T" --expires "$END" -o none
rm -P "$T" 2>/dev/null || shred -u "$T"

$VMSSH "export MSFT_ARC_TEST=true; curl -sSL -o /tmp/install_linux_azcmagent.sh https://gbl.his.arc.azure.com/azcmagent-linux && sudo -E bash /tmp/install_linux_azcmagent.sh"

printf 'service-principal-id: %s\nservice-principal-secret: "%s"\n' "$APPID" \
  "$("$AZ" keyvault secret show --vault-name "$KV" --name arc-onboarding-sp-secret --query value -o tsv | tr -d '\r\n')" \
  | $VMSSH "sudo install -m 600 -o root /dev/stdin /root/.azcmagent-onboard.yaml"
$VMSSH "sudo MSFT_ARC_TEST=true azcmagent connect --config /root/.azcmagent-onboard.yaml \
  --tenant-id $LAB_TENANT_ID --subscription-id $LAB_SUBSCRIPTION_ID --resource-group $LAB_RG \
  --location $LAB_LOCATION --resource-name $LAB_ARC_MACHINE --cloud AzureCloud --enable-automatic-upgrade \
  --tags 'purpose=blog-lab,series=azure-iot-operations,expires=2027-03-05,ArcSQLServerExtensionDeployment=Disabled'; \
  rc=\$?; sudo shred -u /root/.azcmagent-onboard.yaml; exit \$rc"

# Revoke: the onboarding identity is only needed once.
KEYID=$("$AZ" ad app credential list --id "$APPID" --query "[?displayName=='$CRED'].keyId" -o tsv)
"$AZ" ad app credential delete --id "$APPID" --key-id "$KEYID"
"$AZ" keyvault secret delete --vault-name "$KV" --name arc-onboarding-sp-secret -o none
$VMSSH "sudo azcmagent show | grep -E 'Agent Status|Agent Version'"
