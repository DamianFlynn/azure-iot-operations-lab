# Teardown

Run from the operator host with the lab context. Take the Arc agents off first, while their resources still exist.

```bash
cd <this repo> && . scripts/lib.sh && assert_lab_subscription
# 0. Azure IoT Operations and the monitoring add-ons first, with the cluster online:
#    az iot ops delete --name aio-iot-lab-ne -g rg-iot-lab-ne --include-deps --yes
#    az k8s-extension delete --name azuremonitor-metrics|azuremonitor-containers --cluster-name k3s-iot-lab-edge01 -g rg-iot-lab-ne --cluster-type connectedClusters --yes
# 0b. CI identity: az deployment stack / role cleanup — the custom role 'IoT lab subscription deployer' and its
#     two subscription-scope assignments outlive the resource group: delete them (az role assignment delete / az role definition delete).
# 0c. VM must be running for steps 1-2 (az vm start -g rg-iot-lab-ne -n vm-iot-lab-ne-edge01)

# 0d. Automations (docs/automations.md): scripts/rules-off.sh removes the rules, the Function with its storage and roles, and
#     the paid sinks. The images lab/houserules, lab/graph-houserules and lab/houserules-build go with the registry.
# 0e. Power BI / Fabric (outside the resource group; needs the storage account to still exist):
#     scripts/analytics-deploy.py down --account <storage account> --yes     then cancel a Fabric trial in the browser

# 1. Arc-enabled Kubernetes: removes the agents from the cluster and the connectedClusters resource.
scripts/arcssh.sh -N -L 16443:127.0.0.1:6443 & T=$!; sleep 15
HOME=$HOME/iot-lab-work/home $AZ connectedk8s delete -n k3s-iot-lab-edge01 -g rg-iot-lab-ne \
  --kube-config $HOME/iot-lab-work/kube/k3s-edge01.yaml --kube-context default --yes
kill $T

# 2. Arc-enabled server: the VM holds no Azure credentials, so delete the ARM resource first,
#    then clear the agent's local state (this also ends az ssh arc: do it last on the VM).
$AZ resource delete --ids /subscriptions/$LAB_SUBSCRIPTION_ID/resourceGroups/rg-iot-lab-ne/providers/Microsoft.HybridCompute/machines/edge01
#    (skip the next line if the VM is going anyway; it no longer has an SSH path once step 2 runs)
#    scripts/arcssh.sh "sudo azcmagent disconnect --force-local-only"

# 3. Everything in the resource group: VM, disk, NIC, public IP, NSG, VNet, Key Vault, Log Analytics,
#    shutdown schedule, the HybridConnectivity endpoint, the onboarding role assignment.
$AZ group delete -n rg-iot-lab-ne --yes

# 4. Key Vault soft delete (purge protection is off in the lab)
$AZ keyvault purge --name $($AZ keyvault list-deleted --query "[?starts_with(name,'kv-iotlab-')].name|[0]" -o tsv) --location northeurope

# 5. Outside the resource group
$AZ consumption budget delete --budget-name budget-iot-lab-ne
$AZ ad app delete --id $($AZ ad app list --filter "uniqueName eq 'iot-lab-ne-arc-onboarding'" --query "[0].appId" -o tsv)   # Arc onboarding app (its SP goes with it)

# 6. Checks: nothing left behind
$AZ resource list --query "[?type=='Microsoft.HybridCompute/machines' || type=='Microsoft.Kubernetes/connectedClusters' || type=='Microsoft.ExtendedLocation/customLocations']" -o table
$AZ group exists -n rg-iot-lab-ne
$AZ ad app list --filter "uniqueName eq 'iot-lab-ne-arc-onboarding'" -o table

# 7. Operator-host leftovers
rm -rf $HOME/iot-lab-work
rm -f $HOME/.ssh/iot-lab_ed25519 $HOME/.ssh/iot-lab_ed25519.pub
```

Provider registrations stay in place: they cost nothing, and unregistering can break other things in the subscription.
