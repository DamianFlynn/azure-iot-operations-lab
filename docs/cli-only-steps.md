# Steps that are not Bicep (lab session 1, 2026-12-10)

Everything else in the landing zone and the lab is in `infra/`. These steps ran as CLI or shell
because Bicep can't do them today, or can't do them usefully. Learn pages were read on 2026-12-10.

| # | Step | Why not Bicep | Evidence | Command (as run) |
|---|---|---|---|---|
| 1 | Register 19 resource providers (12 were not registered) | Registration is a POST action on the subscription (`/register/action`), not a resource. ARM templates and Bicep have no resource type for it. | Learn *Prepare a cluster for Azure IoT Operations* (updated 2026-11-11): "You need to run this step only once per subscription. To register resource providers, you need permission to do the `/register/action` operation". | `scripts/register-providers.sh` (`az provider register -n <ns> --wait`). Took 13 min 25 s. |
| 2 | Client secret for the Arc onboarding service principal | The Graph Bicep extension creates the app and SP, but not passwords. | Learn *Microsoft Graph Bicep limitations*: passwordCredentials "aren't supported for the applications and servicePrincipals Bicep types. Only keyCredentials are supported." | `az ad app credential reset --id <onboarding-app-id> --append --display-name arc-onboarding-2026-12-10 --end-date <+2 days>` → into Key Vault with `az keyvault secret set --file`. Then `az ad app credential delete` after onboarding. |
| 3 | Make the VM look on-premises (`MSFT_ARC_TEST`, disable `walinuxagent`, ufw IMDS block) | Guest OS configuration. The only Azure-side routes (VM extensions, Run Command) depend on the guest agent this step disables. cloud-init `customData` might work but was not tried: disabling the agent during provisioning risks the VM never reporting ready. | Learn *How to evaluate Azure Arc-enabled servers with an Azure virtual machine* (updated 2026-04-28). | `scripts/vm/arc-eval-prep.sh` over SSH |
| 4 | Install the Connected Machine agent and `azcmagent connect` | The `Microsoft.HybridCompute/machines` resource is created by the agent at connect time, with its identity and keys. | Learn *Connect hybrid machines to Azure at scale* (updated 2026-08-05): install script + `azcmagent connect` with the service principal. | `scripts/arc-onboard-server.sh` |
| 5 | K3s install, kubeconfig, sysctl limits | Host OS. | Learn *Prepare a cluster* steps 1–6 | `scripts/vm/k3s-install.sh` |
| 6 | `az connectedk8s connect` | The CLI generates the key pair, PUTs the `connectedClusters` resource, then helm-installs the Arc agents with that key. A Bicep PUT of the resource alone leaves a cluster with no agents. | Learn *Prepare a cluster*, "Arc-enable your K3s cluster" step 4 | `scripts/connect-cluster.sh` |
| 7 | K3s `config.yaml` with the Arc OIDC issuer, then restart K3s | Host file and service restart. | Learn *Prepare a cluster* steps 5–8 and 11 | `scripts/connect-cluster.sh` |
| 8 | Custom Locations RP object id lookup | A Graph read as a USER. (A Graph Bicep `existing` lookup could return it, but its only consumer is step 9.) | Learn: "You must sign in to Azure CLI with a Microsoft Entra user account, not a service principal". The OID is different in every tenant. | `az ad sp show --id bc313c14-388c-4e7d-a58e-70017303ee3b --query id -o tsv` |
| 9 | `az connectedk8s enable-features --features cluster-connect custom-locations` | It changes the helm values of the Arc agents in the cluster. | Learn *Prepare a cluster* step 10 | `scripts/connect-cluster.sh` |
| 10 | Kubernetes RBAC for the operator (ClusterRoleBindings by UPN) | Kubernetes objects. The Bicep Kubernetes extension needs a direct kubeconfig, not Arc. | Learn *Use cluster connect…* (updated 2026-11-18): "For single user accounts, get the user principal name (UPN)". | `kubectl create clusterrole lab-node-reader …` and `kubectl create clusterrolebinding … --user=<damian-upn>` |

## Done in Bicep, although Learn shows CLI

| Step | Learn shows | Here |
|---|---|---|
| Resource group with tags | `az group create` | `infra/landing-zone/main.bicep` (AVM `resources/resource-group:0.4.4`) |
| Budget with alerts | portal | `infra/landing-zone/main.bicep` (AVM `consumption/budget:0.3.8`), filtered to the lab RG |
| Arc onboarding app, service principal, role | `az ad sp create-for-rbac --role "Azure Connected Machine Onboarding" --scopes /subscriptions/<id>` (subscription scope) | `infra/lab/arc-onboarding.bicep`: Graph Bicep extension `microsoftGraphV1` 1.0.0, role scoped to the **resource group**, not the subscription |
| SSH-over-Arc connectivity endpoint and port-22 service configuration | two `az rest --method put` calls | `infra/lab/arc-ssh.bicep` (`Microsoft.HybridConnectivity/endpoints` + `serviceConfigurations`) |
| VM auto-shutdown | portal | AVM `compute/virtual-machine:0.23.0` `autoShutdownConfig` (`Microsoft.DevTestLab/schedules`) |
| Removing the SSH NSG rule after `az ssh arc` worked | portal | redeploy with `sshAllowedSourceIp=''` |

## Bicep traps hit on the way

- **A role assignment name can't use a Graph resource property.** `guid(resourceGroup().id, app.uniqueName, …)` compiled cleanly with Bicep 0.49.2, but ARM refused it: `InvalidTemplate … The template function 'reference' is not expected at this location`. The fix was a literal variable for the unique name.
- **What-if doesn't show Graph extension resources.** The app and service principal never appear in what-if output; only the role assignment does.
- **What-if noise on redeploys** (no real change): the role assignment `principalId` shown as an unevaluated expression, the VM `adminUsername`, the shutdown time `1900` vs `19:00` (fixed by passing `1900`), `privateEndpointNetworkPolicies` Disabled→Enabled on the subnet, and a NIC `privateIPAddress` delete.
- **Next time, consider a certificate instead of a secret** for onboarding. Graph Bicep does support `keyCredentials`, and `azcmagent connect --service-principal-cert` takes a cert file. The private key could be generated on the VM and never leave it.

## Session 2 (2026-12-10): monitoring, IMDS, Azure IoT Operations

| # | Step | Why not Bicep | Evidence | Command (as run) |
|---|---|---|---|---|
| 11 | Block pod access to the Azure IMDS (LAB ONLY) | Host firewall rule on the VM | AKS does the same with node iptables rules for non-host-network pods (Learn *Block pod access to the IMDS endpoint*, updated 2026-06-11); Learn *Enable secure settings* (2026-11-11) recommends it for AIO on AKS | `scripts/vm/block-pod-imds.sh` (systemd unit, `iptables -t mangle -I FORWARD -s 10.42.0.0/16 -d 169.254.169.254/32 -j DROP`, same for .253) |
| 12 | Update Manager periodic assessment on the Arc server | `assessmentMode` is a property of the agent-owned `HybridCompute/machines` resource. A template PUT of that resource would overwrite what the agent reports, so it's a PATCH | Learn *Manage update configuration settings* (2026-11-29) is portal-only; REST PATCH of `properties.osProfile.linuxConfiguration.patchSettings.assessmentMode` | `az rest --method patch --url …/machines/edge01?api-version=2024-07-10 --body '{"properties":{"osProfile":{"linuxConfiguration":{"patchSettings":{"assessmentMode":"AutomaticByPlatform"}}}}}'` |
| 13 | On-demand patch assessment | An action (POST), not a resource | Learn *Programmatically manage updates for Arc-enabled servers* (2026-11-29) | `az rest --method post --url …/machines/edge01/assessPatches?api-version=2020-08-15-preview --body '{}'` |
| 14 | Prometheus metrics add-on on the Arc cluster | Possible as IaC (Learn's ARM template, `aka.ms/azureprometheus-arc-arm-template`), but that template PUTs the Grafana resource again to link it, and the Grafana is owned by `infra/monitoring`. Two templates would own one resource. The CLI also creates the DCE, DCR, DCRA and recording-rule groups in one step | Learn *Enable monitoring for Arc-enabled Kubernetes clusters* (2026-10-13) | `az k8s-extension create --name azuremonitor-metrics --cluster-type connectedClusters --extension-type Microsoft.AzureMonitor.Containers.Metrics --configuration-settings azure-monitor-workspace-resource-id=<amw-id> grafana-resource-id=<grafana-id>` |
| 15 | Container insights (logs) add-on on the Arc cluster | Possible as IaC (`aka.ms/arc-k8s-azmon-extension-msi-arm-template`); CLI kept for symmetry with 14 and because it creates the MSCI DCR | same page | `az k8s-extension create --name azuremonitor-containers … --extension-type Microsoft.AzureMonitor.Containers --configuration-settings logAnalyticsWorkspaceResourceID=<law-id> amalogs.useAADAuth=true dataCollectionSettings='{"interval":"5m","namespaceFilteringMode":"Exclude","namespaces":["kube-system","azure-arc"],"enableContainerLogV2":true,"streams":["Microsoft-ContainerLogV2","Microsoft-KubeEvents","Microsoft-KubePodInventory"]}'` |
| 16 | `az iot ops init` | Installs the Arc extensions AIO depends on (cert-manager, secret store) with versions bundled in the CLI extension | Learn *Deploy Azure IoT Operations by using Azure CLI* (2026-11-17) | `az iot ops init --subscription <sub> -g rg-iot-lab-ne --cluster k3s-iot-lab-edge01` |
| 17 | `az iot ops create --sku Standard` | Same: the instance, custom location, broker and extensions are composed by the CLI from its bundled versions. The child resources (listeners, authn) do have Bicep (Learn shows `Microsoft.IoTOperations/instances/brokers/listeners@2026-07-01`) | same page; `az iot ops create --help` (ext 2.11.2): "--sku … If omitted, Standard is used" | see `scripts/aio-deploy.sh` |
| 18 | `az iot ops secretsync enable` | Creates a federated credential, a role assignment and a SecretProviderClass across Azure and the cluster | Learn *Enable secure settings* (2026-11-11) | `az iot ops secretsync enable --instance aio-iot-lab-ne -g rg-iot-lab-ne --mi-user-assigned <id-secrets> --kv-resource-id <kv-id>` |
| 19 | `az iot ops identity assign` | Federated credential on the cluster OIDC issuer + instance update | same page | `az iot ops identity assign --name aio-iot-lab-ne -g rg-iot-lab-ne --mi-user-assigned <id-cloud>` |
| 20 | Restart the schema registry | Kubernetes action | same page | `kubectl rollout restart statefulset adr-schema-registry -n azure-iot-operations` |

**Done in Bicep in session 2, although Learn shows CLI:**

- `infra/monitoring`: the Azure Monitor agent on the Arc server (an Arc extension, not a VM extension), its DCR and DCR association, the Azure Monitor workspace, and Managed Grafana with its role assignments.
- `infra/aio`: the schema-registry storage account and its container, the schema registry and its Storage Blob Data Contributor role on the container (Learn: `az iot ops schema registry create`), the ADR namespace (Learn: `az iot ops ns create`), and both user-assigned identities.

**Bicep traps hit in session 2:**

- **Managed Grafana `Essential`** fails preflight with `SkuIsNotSupported - The Grafana Workspace sku name 'Essential' is not a supported value. Supported sku values are: Standard`, on both API 2024-10-01 and 2026-09-01. The tier is deprecated for new instances and retires 2027-03-31.
- **The schema registry rejects a container URL built from a module output** (`SchemaRegistryStorageAccountContainerUrlInvalidFormatError` at preflight). Building it from the account name and `environment().suffixes.storage` works.

## CI identity and repository (2026-12-10)

| # | Step | Bicep or CLI | Why | Command (as run) |
|---|---|---|---|---|
| 21 | CI identity: user-assigned managed identity, two federated credentials (main, pull_request), custom subscription role, Cost Management Contributor, Contributor + conditioned RBAC Administrator on the RG | **Bicep** (`infra/ci`), deployed once by an Owner | It grants roles, so CI must not deploy it itself | `GITHUB_REPOSITORY=<owner>/<repo> GITHUB_OWNER_ID=<id> GITHUB_REPOSITORY_ID=<id> scripts/deploy.sh ci` |
| 22 | Look up the GitHub owner and repository ids for the OIDC subject | CLI (`gh`) | GitHub-side data | `gh api users/<owner> --jq .id`, `gh api repos/<owner>/<repo> --jq .id` |
| 23 | Create the public repository | CLI (`gh`) | GitHub, not Azure | `gh repo create <owner>/<repo> --public --description … --homepage …` |
| 24 | Actions secrets (client, tenant, subscription, operator ids) and the SSH public-key variable | CLI (`gh`) | GitHub settings. Values go in on stdin, never on the command line | `printf %s "<value>" \| gh secret set AZURE_CLIENT_ID -R <owner>/<repo>` (likewise the other three); `gh variable set LAB_SSH_PUBLIC_KEY < ~/.ssh/iot-lab_ed25519.pub` |
| 25 | Branch protection on main requiring the `what-if` check | CLI (`gh api`) | GitHub settings | `gh api -X PUT repos/<owner>/<repo>/branches/main/protection --input protection.json` (`required_status_checks.contexts: ["what-if"]`, strict, no force pushes or deletions) |

**Trap:** GitHub issued this repository's OIDC subject with **immutable ids**: `repo:<owner>@<ownerId>/<repo>@<repoId>:ref:refs/heads/main`. A federated credential with the classic `repo:<owner>/<repo>:ref:refs/heads/main` failed with `AADSTS700213: No matching federated identity record found for presented assertion subject …`.

**Trap: Arc extensions need the edge online.** The first main deploy wrote the landing zone and the lab, then failed in `arc-ssh` after about 30 minutes with `HCRP400 – The Hybrid Compute machine is not connected to Azure` (resource `edge01/AADSSHLogin`), because the lab VM was deallocated. What-if passed. The workflow now checks `properties.status` of the Arc machine and skips `arc-ssh` and `monitoring` with a warning when it isn't `Connected`.

## Session 3: modules, registry, Grafana switch, external listener (2026-12-10)

| # | Step | Bicep or CLI | Why | Command (as run) |
|---|---|---|---|---|
| 26 | Managed Grafana on | **Bicep** (`infra/monitoring`, `deployManagedGrafana=true`) + one PATCH | The IVS Grafana module has no `grafanaIntegrations` input, so the link to the Azure Monitor workspace is a PATCH. Re-run after every monitoring deploy with Grafana on: a PUT without the property drops the link | `scripts/grafana-on.sh` |
| 27 | Managed Grafana off | CLI | Incremental deployments never delete. Grafana's role assignments go first: their names are deterministic and the next Grafana gets a new identity | `scripts/grafana-off.sh` |
| 28 | Build the test image in the registry | CLI (`az acr build`) | A build is a registry task run, not a resource. No local Docker needed | `scripts/acr-build.sh containers/hello-edge lab/hello-edge 0.1.0` |
| 29 | Install msi-acrpull (Azure/msi-acrpull v1.31.4) | helm | A Kubernetes controller. Its chart has an unconditional `PodMonitor`, which fails on a cluster without the Prometheus operator CRDs; the script deletes that template from the local copy | `scripts/registry-pull.sh` |
| 30 | `AcrPullBinding`, service account and test pod | kubectl (`k8s/registry-pull/`) | Kubernetes objects. **Create the pod after the binding has added the pull secret to the service account**: a pod admitted earlier keeps `ImagePullBackOff` | `scripts/registry-pull.sh` |
| 31 | Device CA, device and rogue test certificates; ConfigMap `lab-client-ca` | openssl + kubectl | Key material stays off the repo and off Azure. The ConfigMap must exist **before** the listener layer: with it missing, the broker reconciles silently into a listener that doesn't start | `scripts/broker-pki.sh` |
| 32 | External listener, authentication, authorization | **Bicep** (`infra/aio/broker-external.bicep`) | | `scripts/deploy.sh broker-external` |
| 33 | Reader service account, its `aio-broker-auth/role=reader` annotation, a one-hour token with audience `lab-external-mqtt` | kubectl | Kubernetes objects; tokens are short-lived by design | `scripts/broker-external-test.sh` |
| 34 | Test from outside the cluster | Arc SSH tunnel + `tools/mqtt5_probe.py` | No port is opened to the internet. The operator host reaches the node's ServiceLB address through `az ssh arc -L` | `scripts/broker-external-test.sh` (11 cases) |

**Trap: msi-acrpull federated credential audience.** The pull identity's federated credential must carry audience `api://AzureCRTokenExchange`, not the usual `api://AzureADTokenExchange`. With the wrong audience the binding never gets a token.

**Trap: Learn contradicts itself on SAT.** *Configure MQTT broker authentication* says in "Authentication flow" that SAT "requires the username `K8S-SAT`". Its SAT section says to use MQTT 5 enhanced authentication (method `K8S-SAT`, data = the token). The lab's client sends **enhanced authentication and no username**, and the broker accepts it.

**what-if noise on the listener layer.** what-if (`Microsoft.IoTOperations` 2026-10-01) predicts two changes to `authn-external` on every run:
- `x509Settings.additionalValidation: "None"` removed from the X.509 method;
- `x509Settings.trustedClientCaCert: "client-ca"` added to the **service-account-token** method (an API default; the template doesn't say it).

Neither happens. A redeploy of the same template left the live resource and the cluster's `BrokerAuthentication` unchanged, and the broker frontends weren't restarted. The first deploy of the listener did restart both frontends (a rolling restart), so add listeners outside busy hours on a real site.
