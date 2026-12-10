#!/usr/bin/env bash
# Run ON THE LAB VM: is the Azure IMDS reachable from the host, a normal pod, and a hostNetwork pod?
export KUBECONFIG=~/.kube/config
U='http://169.254.169.254/metadata/instance/compute?api-version=2021-02-01'
echo "host: $(curl -s -m 6 -o /dev/null -w '%{http_code}' -H Metadata:true "$U")"
kubectl run imds-probe-pod --rm -i --restart=Never --image=curlimages/curl:8.11.1 --command -- \
  sh -c "echo pod: \$(curl -s -m 6 -o /dev/null -w '%{http_code}' -H Metadata:true '$U'); echo pod-internet: \$(curl -s -m 6 -o /dev/null -w '%{http_code}' https://mcr.microsoft.com/v2/)" 2>&1 | grep -E '^pod'
cat <<'YAML' | kubectl apply -f - >/dev/null
apiVersion: v1
kind: Pod
metadata: {name: imds-probe-hostnet}
spec:
  hostNetwork: true
  restartPolicy: Never
  containers:
  - name: c
    image: curlimages/curl:8.11.1
    command: ["sh","-c","curl -s -m 6 -o /dev/null -w hostnet-pod=%{http_code} -H Metadata:true http://169.254.169.254/metadata/instance?api-version=2021-02-01; echo"]
YAML
kubectl wait --for=jsonpath='{.status.phase}'=Succeeded pod/imds-probe-hostnet --timeout=60s >/dev/null 2>&1 || true
kubectl logs imds-probe-hostnet; kubectl delete pod imds-probe-hostnet >/dev/null
