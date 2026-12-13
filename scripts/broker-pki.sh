#!/usr/bin/env bash
# Part 4: test PKI for the external listener, and the trusted-CA ConfigMap the broker reads.
# Everything private stays in $PKI (default ~/iot-lab-work/pki), never in the repository.
#
#   device CA  "CN = iot-lab device CA"   EC P-256, self-signed, the only CA the listener trusts
#   sensor-01, sensor-02, home-bridge     client certificates (clientAuth), issued by the device CA
#   rogue CA + rogue-01                   a second CA the broker does NOT trust (negative test)
#
# Learn (authentication, updated 2026-09-23): the CA must be PEM; EC and RSA both work but every
# certificate in a chain must use the same key algorithm; the ConfigMap name must be an RFC 1123 label
# ("my-root-ca.crt" fails silently).  This is a lab CA: a real site issues device certificates from its
# own PKI (or Azure Device Registry) and keeps the CA key off the edge entirely.
#
# Usage: broker-pki.sh            create what is missing, then apply the ConfigMap
#        broker-pki.sh --renew    new client certificates (30 days) from the same CA; then put them on the cluster:
#                                 scripts/home-broker.sh (bridge), scripts/device-metrics.sh (Telegraf), scripts/node-red.sh
#        broker-pki.sh --rotate   start again (new CA: every device certificate changes; deletes all of $PKI, the Node-RED
#                                 login and the Event Grid test certificate included)
# Client certificates last 30 days, the CA 90. An expired one stops its client at the next connect; every run warns from 7
# days before.
set -euo pipefail
PKI="${PKI:-$HOME/iot-lab-work/pki}"
export KUBECONFIG="${KUBECONFIG:-$HOME/iot-lab-work/kube/k3s-edge01.yaml}"
KUBECTL="${KUBECTL:-$HOME/iot-lab-work/home/.azure/kubectl-client/kubectl}"
OPENSSL="${OPENSSL:-openssl}"
renew=
case "${1:-}" in
  "") ;;
  --renew) renew=1 ;;
  --rotate) rm -rf "$PKI" ;;
  *) echo "usage: $0 [--renew|--rotate]" >&2; exit 2 ;;
esac
mkdir -p "$PKI"; chmod 700 "$PKI"; cd "$PKI"; umask 077

ca() { # name subject
  [ -f "$1.pem" ] && return 0
  "$OPENSSL" ecparam -name prime256v1 -genkey -noout -out "$1.key"
  "$OPENSSL" req -x509 -new -key "$1.key" -sha256 -days 90 -subj "$2" -out "$1.pem" \
    -addext "basicConstraints=critical,CA:TRUE,pathlen:0" -addext "keyUsage=critical,keyCertSign,cRLSign"
}
leaf() { # name ca
  if [ -f "$1.pem" ] && [ -z "$renew" ]; then
    "$OPENSSL" x509 -in "$1.pem" -noout -checkend 604800 >/dev/null ||
      echo "WARNING: $PKI/$1.pem expires within 7 days, or has expired: run scripts/broker-pki.sh --renew" >&2
    return 0
  fi
  "$OPENSSL" ecparam -name prime256v1 -genkey -noout -out "$1.key"
  "$OPENSSL" req -new -key "$1.key" -subj "/CN=$1" -out "$1.csr"
  printf 'basicConstraints=CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=clientAuth\n' > "$1.ext"
  "$OPENSSL" x509 -req -in "$1.csr" -CA "$2.pem" -CAkey "$2.key" -CAcreateserial -days 30 -sha256 \
    -extfile "$1.ext" -out "$1.pem"
  rm -f "$1.csr" "$1.ext"
}

# A certificate can't outlive the CA that signed it: with less than 30 days left on the CA, renewing is not enough.
if [ -n "$renew" ] && [ -f device-ca.pem ] && ! "$OPENSSL" x509 -in device-ca.pem -noout -checkend 2592000 >/dev/null; then
  echo "the device CA itself expires within 30 days: use --rotate, then redo every step that uses a certificate" >&2; exit 1
fi
ca device-ca "/CN=iot-lab device CA"
ca rogue-ca  "/CN=iot-lab device CA"     # same name, different key: the broker must still refuse it
leaf sensor-01 device-ca
leaf sensor-02 device-ca
leaf home-bridge device-ca          # part 5: the Mosquitto bridge (role=bridge by its own subject)
leaf nodered device-ca              # parts 7 and 8: Node-RED gateway (role=gateway)
leaf telegraf device-ca             # parts 7 and 8: metrics exporter (role=metrics)
leaf rogue-01  rogue-ca
"$OPENSSL" verify -CAfile device-ca.pem sensor-01.pem sensor-02.pem
! "$OPENSSL" verify -CAfile device-ca.pem rogue-01.pem >/dev/null 2>&1 || { echo "rogue chain verifies?!" >&2; exit 1; }

# Server trust for clients: the AIO root CA that issued the listener certificate.
"$KUBECTL" -n azure-iot-operations get configmap azure-iot-operations-aio-ca-trust-bundle \
  -o jsonpath='{.data.ca\.crt}' > aio-ca.pem
umask 022
"$KUBECTL" -n azure-iot-operations create configmap lab-client-ca --from-file=ca.pem=device-ca.pem \
  --dry-run=client -o yaml | "$KUBECTL" apply -f -
echo "PKI in $PKI; ConfigMap azure-iot-operations/lab-client-ca applied"
