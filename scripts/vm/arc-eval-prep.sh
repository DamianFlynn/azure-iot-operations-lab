#!/usr/bin/env bash
# Run ON THE LAB VM with sudo rights. Makes an Azure VM look like an on-premises server so the
# Azure Connected Machine agent will install. EVALUATION ONLY - never do this to a production VM.
# Source: Learn "How to evaluate Azure Arc-enabled servers with an Azure virtual machine"
#         (updated 2026-04-28, read 2026-12-10). Step 1 (remove VM extensions) is done from Azure:
#         `az vm extension list` must be empty before this runs.
set -euo pipefail

# 0. Override the agent's "running on an Azure VM" check, for this shell and for systemd daemons.
export MSFT_ARC_TEST=true
sudo systemctl set-environment MSFT_ARC_TEST=true

# 2. Disable the Azure VM guest agent (after this: no VM extensions, no Run Command; serial console still works).
sudo systemctl stop walinuxagent
sudo systemctl disable walinuxagent

# 3. Block the Azure IMDS endpoint (and the Azure Local one) with ufw.
#    Lab addition to the Learn steps: allow SSH BEFORE enabling ufw, so this session survives.
sudo ufw allow 22/tcp
sudo ufw default allow incoming
sudo ufw deny out from any to 169.254.169.254
sudo ufw deny out from any to 169.254.169.253
sudo ufw --force enable

# Proof
systemctl is-enabled walinuxagent || true
systemctl is-active walinuxagent || true
sudo ufw status verbose
systemctl show-environment | grep MSFT_ARC_TEST
if curl -s -m 5 -H Metadata:true "http://169.254.169.254/metadata/instance?api-version=2021-02-01" >/dev/null; then
  echo "IMDS STILL REACHABLE"; exit 1
else
  echo "IMDS blocked (curl failed as intended)"
fi
