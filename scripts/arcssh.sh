#!/usr/bin/env bash
# SSH to the lab VM through Azure Arc (no inbound port). Extra args after -- go to ssh.
. "$(dirname "$0")/lib.sh"
exec "$AZ" ssh arc -g "$LAB_RG" -n "$LAB_ARC_MACHINE" --local-user "$LAB_ADMIN" -i "$LAB_SSH_KEY" \
  --ssh-proxy-folder "$HOME/iot-lab-work/sshproxy" -- -o UserKnownHostsFile="$HOME/iot-lab-work/known_hosts_arc" -o ServerAliveInterval=30 "$@"
