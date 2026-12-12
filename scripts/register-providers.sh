#!/usr/bin/env bash
# Register the resource providers the lab and the series need.
# CLI-only: Bicep/ARM has no resource type for provider registration.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
assert_lab_subscription
PROVIDERS=(
  # Arc-enabled servers
  Microsoft.HybridCompute Microsoft.GuestConfiguration Microsoft.HybridConnectivity Microsoft.AzureArcData
  # Arc-enabled Kubernetes and custom locations
  Microsoft.Kubernetes Microsoft.KubernetesConfiguration Microsoft.ExtendedLocation
  # Azure IoT Operations
  Microsoft.IoTOperations Microsoft.DeviceRegistry Microsoft.SecretSyncController
  # IoT Hub (the legacy aside of part 5) and Event Hubs (part 6)
  Microsoft.Devices Microsoft.EventHub
  # Monitoring
  Microsoft.Monitor Microsoft.Dashboard Microsoft.Insights Microsoft.OperationalInsights Microsoft.AlertsManagement
  # VM auto-shutdown, Key Vault
  Microsoft.DevTestLab Microsoft.KeyVault
)
for p in "${PROVIDERS[@]}"; do
  state=$("$AZ" provider show -n "$p" --query registrationState -o tsv 2>/dev/null || echo Unknown)
  if [ "$state" = "Registered" ]; then echo "$p already Registered"; continue; fi
  echo "$p: $state -> registering"
  "$AZ" provider register -n "$p" --wait
  echo "$p: $("$AZ" provider show -n "$p" --query registrationState -o tsv)"
done
