#!/usr/bin/env bash
# The client certificate of the Event Grid test client (operator-probe), and its SHA-256 thumbprint for the cloud-sinks layer.
# Self-signed: Event Grid checks the thumbprint, so no CA is needed. The key stays in $PKI, never in the repository.
#   export LAB_EG_PROBE_THUMB=$(scripts/eventgrid-probe-cert.sh)            creates it if it is missing, prints the thumbprint
#   export LAB_EG_PROBE_THUMB=$(scripts/eventgrid-probe-cert.sh --renew)    a new one (30 days); redeploy cloud-sinks after it
# NOT RUN AGAINST EVENT GRID: the lab's own certificate was made by hand, and this script was written afterwards. Checked so far:
# the certificate it makes (openssl), not a connection with it.
set -euo pipefail
PKI="${PKI:-$HOME/iot-lab-work/pki}"; OPENSSL="${OPENSSL:-openssl}"; name=eg-operator-probe
mkdir -p "$PKI"; chmod 700 "$PKI"; umask 077
if [ "${1:-}" = "--renew" ] || [ ! -f "$PKI/$name.pem" ]; then
  "$OPENSSL" ecparam -name prime256v1 -genkey -noout -out "$PKI/$name.key"
  "$OPENSSL" req -x509 -new -key "$PKI/$name.key" -sha256 -days 30 -subj "/CN=operator-probe" \
    -addext "keyUsage=critical,digitalSignature" -addext "extendedKeyUsage=clientAuth" -out "$PKI/$name.pem"
elif ! "$OPENSSL" x509 -in "$PKI/$name.pem" -noout -checkend 604800 >/dev/null; then
  echo "WARNING: $PKI/$name.pem expires within 7 days, or has expired: run $0 --renew" >&2
fi
"$OPENSSL" x509 -in "$PKI/$name.pem" -noout -fingerprint -sha256 | cut -d= -f2 | tr -d : | tr 'A-F' 'a-f'
