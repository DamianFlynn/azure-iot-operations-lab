#!/usr/bin/env bash
# Deallocate/start cycle with AIO installed; measure recovery. Runs on the operator host.
cd "$(dirname "$0")/.."; . scripts/lib.sh; assert_lab_subscription || exit 1
az() { "$AZ" "$@"; }
W=$HOME/iot-lab-work; K=$W/home/.azure/kubectl-client/kubectl; export KUBECONFIG=$W/kube/k3s-edge01.yaml
t0=$(date +%s); ts(){ echo "[$(date -u +%T) +$(( $(date +%s) - t0 ))s] $*"; }
pkill -f "16443:127.0.0.1:6443"
ts "deallocate"; az vm deallocate -g $LAB_RG -n $LAB_VM -o none; ts "deallocated"
ts "start"; az vm start -g $LAB_RG -n $LAB_VM -o none; ts "started (ARM)"; t0=$(date +%s)
until [ "$(scripts/arcssh.sh -o ConnectTimeout=20 'echo up' 2>/dev/null)" = up ]; do sleep 10; done; ts "arc ssh back"
nohup scripts/arcssh.sh -N -L 16443:127.0.0.1:6443 > $W/logs2/tunnel.log 2>&1 </dev/null & sleep 15
until $K get nodes 2>/dev/null | grep -q " Ready"; do sleep 10; done; ts "node Ready"
until [ "$(az connectedk8s show -g $LAB_RG -n $LAB_CLUSTER --query connectivityStatus -o tsv 2>/dev/null)" = Connected ]; do sleep 20; done; ts "arc k8s Connected"
until $K get broker default -n azure-iot-operations --no-headers 2>/dev/null | grep -q Running; do sleep 10; done; ts "broker Running"
until [ "$($K get pods -n azure-iot-operations --no-headers 2>/dev/null | grep -vE 'Running|Completed' | wc -l | tr -d ' ')" = 0 ]; do sleep 10; done; ts "all AIO pods Running/Completed"
$K get pods -n azure-iot-operations --no-headers | awk '{print $3, $4}' | sort | uniq -c
$K get pods -A --no-headers | grep -vE 'Running|Completed' || echo "no unhealthy pods in any namespace"
az iot ops check --as-object 2>/dev/null | python3 -c "import sys,json;d=json.load(sys.stdin);[print('check',c['name'],c['status']) for c in d.get('postDeployment',[])]"
ts "check done"
$K apply -f $W/logs2/mqtt-client.yaml >/dev/null; $K wait --for=condition=Ready pod/mqtt-client -n azure-iot-operations --timeout=180s >/dev/null
until $K logs mqtt-client -n azure-iot-operations 2>/dev/null | grep -q "^OK:"; do sleep 5; done
$K exec mqtt-client -n azure-iot-operations -- sh -c '(timeout 20 mosquitto_sub --host aio-broker --port 18883 -t lab/restart -C 1 -v --cafile /var/run/certs/ca.crt -D CONNECT authentication-method K8S-SAT -D CONNECT authentication-data $(cat /var/run/secrets/tokens/broker-sat) > /tmp/s 2>&1 &); sleep 3; mosquitto_pub --host aio-broker --port 18883 -t lab/restart -m "after restart $(date -u +%T)" --cafile /var/run/certs/ca.crt -D CONNECT authentication-method K8S-SAT -D CONNECT authentication-data $(cat /var/run/secrets/tokens/broker-sat); sleep 3; cat /tmp/s'
$K delete -f $W/logs2/mqtt-client.yaml >/dev/null
ts "pubsub done"
scripts/arcssh.sh "bash -s" < scripts/vm/imds-probe.sh 2>&1 | grep -v "May 21st"
scripts/arcssh.sh "sudo iptables -t mangle -S FORWARD; systemctl is-active iot-lab-block-pod-imds; sudo azcmagent show | grep -E 'Agent Status'" 2>&1 | grep -v "May 21st"
ts "RESTART-TEST DONE"
