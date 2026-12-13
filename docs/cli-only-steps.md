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

**Trap: the namespace filter in row 15 doesn't filter the container logs.** Learn, [*Configure container log collection with
ConfigMap*](https://learn.microsoft.com/azure/azure-monitor/containers/kubernetes-data-collection-configmap#filter-container-logs)
(2026-06-06), on namespace filtering in the log profile: "this doesn't apply to data sent to ContainerLogV2. This data can
only be filtered using the ConfigMap." So `namespaceFilteringMode` and `namespaces` above leave `ContainerLogV2` alone.
To filter it, apply the ConfigMap `container-azm-ms-agentconfig` (namespace `kube-system`;
template: <https://aka.ms/container-azm-ms-agentconfig>) with:

```toml
[log_collection_settings]
    [log_collection_settings.stdout]
        enabled = true
        exclude_namespaces = ["kube-system","gatekeeper-system","azure-arc"]
    [log_collection_settings.stderr]
        enabled = true
        exclude_namespaces = ["kube-system","gatekeeper-system","azure-arc"]
```

The first two are the defaults when there is no ConfigMap. The agent pods restart by themselves to pick it up. The lab has not
applied this: from Learn, not tested.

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

**The client certificates last 30 days, the CA 90.** When one expires, its client can't connect any more: the bridge, Node-RED and
Telegraf go quiet. `scripts/broker-pki.sh` warns from 7 days before. To renew from the same CA and put the new ones on the
cluster:

```bash
scripts/broker-pki.sh --renew
scripts/home-broker.sh && scripts/device-metrics.sh      # the bridge, Telegraf
scripts/node-red.sh                                      # Node-RED, when you have it (it runs device-metrics.sh too)
scripts/eventgrid-probe-cert.sh --renew                  # only for Event Grid tests; redeploy cloud-sinks with the new thumbprint
```

The broker trusts the CA, not the single certificate, so the listener needs no change. When the CA itself is nearly out, `--renew` refuses: use
`--rotate` and repeat the steps that use certificates. Done on the lab on 2026-12-13: the
bridge, Telegraf and Node-RED all reconnected with their new certificates.

**Trap: msi-acrpull federated credential audience.** The pull identity's federated credential must carry audience `api://AzureCRTokenExchange`, not the usual `api://AzureADTokenExchange`. With the wrong audience the binding never gets a token.

**Trap: Learn contradicts itself on SAT.** *Configure MQTT broker authentication* says in "Authentication flow" that SAT "requires the username `K8S-SAT`". Its SAT section says to use MQTT 5 enhanced authentication (method `K8S-SAT`, data = the token). The lab's client sends **enhanced authentication and no username**, and the broker accepts it.

**what-if noise on the listener layer.** what-if (`Microsoft.IoTOperations` 2026-10-01) predicts two changes to `authn-external` on every run:
- `x509Settings.additionalValidation: "None"` removed from the X.509 method;
- `x509Settings.trustedClientCaCert: "client-ca"` added to the **service-account-token** method (an API default; the template doesn't say it).

Neither happens. A redeploy of the same template left the live resource and the cluster's `BrokerAuthentication` unchanged, and the broker frontends weren't restarted. The first deploy of the listener did restart both frontends (a rolling restart), so add listeners outside busy hours on a real site.

## Session 4: the house broker, IoT Hub (part 5, 2026-12-10)

**Rows 35, 37 and 40 and the IoT Hub traps are now a legacy aside** (`legacy/iot-hub-direct-bridge/`, not deployed; the hub was deleted in session 5). Rows 36, 38 and 39 (the AIO bridge) stand.

| # | Step | Bicep or CLI | Why | Command (as run) |
|---|---|---|---|---|
| 35 | IoT Hub F1 | **Bicep** (`infra/iot-hub`, AVM `devices/iot-hub` 0.4.0) | | `scripts/deploy.sh iot-hub` (8 min 27 s) |
| 36 | `home-bridge` client certificate (device CA) and the `bridge` role | openssl + **Bicep** (`broker-external`: a leaf attribute and an authorization rule) | | `scripts/broker-pki.sh`, `scripts/deploy.sh broker-external` |
| 37 | IoT Hub device identity `home-bridge`, X.509 self-signed thumbprint | CLI (`az iot hub device-identity create --auth-type login`) | Device identities are data plane, not ARM. Local auth is off on the hub, so the CLI signs in with Entra ID (IoT Hub Data Contributor from the Bicep) | `scripts/home-broker.sh` |
| 38 | Bridge secrets, Mosquitto and the simulated ESP32 | kubectl (`k8s/home-broker/`, envsubst) | Kubernetes objects; key material stays off the repo | `scripts/home-broker.sh` |
| 39 | Prove the AIO side from outside the cluster | Arc SSH tunnel + `tools/mqtt5_probe.py` | | `scripts/home-broker-test.sh` |
| 40 | Prove the IoT Hub side | CLI | | `az iot hub monitor-events -n <hub> -d home-bridge --properties all`; `az iot device c2d-message send -n <hub> -d home-bridge --auth-type login --data …` |

**Trap: Mosquitto bridge wills.** By default a Mosquitto bridge sets a last will on `$SYS/broker/connection/<id>/state` (`notifications true`).
- **AIO** refuses it: `will topic authorization denied for 'home-bridge': client 'home-bridge' cannot publish to reserved topic`. The bridge's answer is `Connection Refused: broker unavailable`, which points nowhere near the cause. Fix: `notification_topic` inside the bridge's allowed tree. The lab uses `lab/edge01/home/home-bridge/status`, which doubles as bridge availability.
- **IoT Hub** closes the connection for the same reason. Fix: `notifications false`.

**Trap: two bridges with the same remote client id** need distinct `local_clientid` values. Otherwise Mosquitto 2.1 refuses to start.

**Trap: IoT Hub topics from a pattern.** A wildcard must fill a whole level, so `devices/<id>/messages/events/src=` plus `+/+/+/state` is refused (`Invalid bridge topic local prefix and pattern combination`). Either:
- append the topic as extra levels (IoT Hub turns them into a property **name** with an empty value), or
- write one static line per topic with an encoded `src=` property.

**Trap: a simulated device must never run twice.** A rolling update runs two pods with the same client id. They take each other's session over and fire the will each time, leaving a stale retained `offline`. The simulator uses `strategy: Recreate` and publishes its birth only after the connection holding the will is up.

**Trap: the probe needs PINGREQ for waits over 45 s** (keepalive 30 s × 1.5). It also needs to handle retained messages that arrive before the SUBACK. Both are fixed in `tools/mqtt5_probe.py`.

**Experiment, not kept: an AIO data flow to IoT Hub's MQTT front end** (`infra/experiments/dataflow-to-iothub.bicep`, custom MQTT endpoint, X.509). The data flow never connects: every 5 s `Failed to connect: 'MqttClientFatal(Io(Kind(UnexpectedEof)))'`. With the same certificate, the probe shows three separate reasons:
- an MQTT 5 CONNECT is closed outright (IoT Hub's classic profile is 3.1.1 only);
- 3.1.1 without the `<hub>/<device>/?api-version=…` username gets CONNACK 5;
- a client id other than the device id gets CONNACK 5.

The data flow endpoint has no username field and generates its own client id. Learn lists no IoT Hub endpoint type; the cloud MQTT target it documents is Event Grid.

## Session 5: data flows to the cloud and back, devices in Grafana (2026-12-10)

| # | Step | Bicep or CLI | Why | Command (as run) |
|---|---|---|---|---|
| 41 | Cloud sinks: Delta container + schema (always); Event Hubs and Event Grid (switches) | **Bicep** (`infra/cloud-sinks`) | | `LAB_EVENTHUBS=true LAB_EVENTGRID=true LAB_EG_PROBE_THUMB=<sha256> scripts/deploy.sh cloud-sinks` |
| 42 | Data flow profile, endpoints, flows | **Bicep** (`infra/aio/dataflows.bicep`) | | `LAB_EVENTHUBS=true LAB_EVENTGRID=true scripts/deploy.sh dataflows` |
| 43 | Event Grid test client certificate | openssl | Key material stays off the repo | `export LAB_EG_PROBE_THUMB=$(scripts/eventgrid-probe-cert.sh)`. **Not run against Event Grid**: the lab's certificate was made by hand, and this script was written afterwards |
| 44 | End-to-end test | probe through the Arc tunnel and on Event Grid | | `scripts/dataflow-test.sh`; Delta via `az storage fs file list … --auth-mode login` |
| 45 | Telegraf exporter, its client certificate, and the managed Prometheus scrape job | openssl + kubectl (`k8s/device-metrics/`) | Key material and Kubernetes objects; ama-metrics reads the ConfigMap by name | `scripts/device-metrics.sh` |
| 46 | Grafana dashboard import and panel render | Grafana HTTP API with an Entra token | Grafana content isn't ARM | `scripts/grafana-dashboard.sh` (Grafana on) |
| 47 | Paid sinks off | CLI | Incremental Bicep never deletes | `scripts/sinks-off.sh` |

**Trap: Event Grid namespaces in a region with zones must be zone-redundant.** `isZoneRedundant: false` fails in northeurope with `InvalidRequest … Please create namespace with IsZoneRedundant property set to true`.

**Trap: the AVM Event Hubs module adds a SAS rule to each hub by default.** Set `authorizationRules: []`, both on the namespace and on the hub.

**Trap: a map entry moves its input** (see docs/dataflows.md).

**Trap: the lab's nightly auto-shutdown (19:00, GMT Standard Time) deallocates the VM mid-session.** The Arc SSH tunnels die with `404 There are no listeners connected for the endpoint`, while Arc still reports `Connected` for a while.

## Session 6: AIO health metrics, Node-RED and the SIMULATED Sungrow logger (2026-12-11)

| # | Step | Bicep or CLI | Why | Command (as run) |
|---|---|---|---|---|
| 48 | Roles gateway + metrics on the external listener | **Bicep** (`infra/aio/broker-external.bicep`) | | `scripts/deploy.sh broker-external` |
| 49 | Solar container, schema v1 + v2 | **Bicep** (`infra/cloud-sinks`) | | `scripts/deploy.sh cloud-sinks` |
| 50 | Flow `solar-to-delta` | **Bicep** (`infra/aio/dataflows.bicep`) | | `scripts/deploy.sh dataflows` |
| 51 | Node-RED + simulator images | ACR Tasks (`az acr build`) | Builds in Azure; no Docker on the operator host | `scripts/acr-build.sh` (called by `scripts/node-red.sh`) |
| 52 | Client cert `nodered`; secrets, flows ConfigMap, Node-RED + simulator, Telegraf | openssl + kubectl | Key material and Kubernetes objects stay off ARM | `scripts/node-red.sh` |
| 53 | OpenTelemetry Collector | Helm | A Kubernetes workload; Learn's manual path | `scripts/aio-observability.sh` |
| 54 | Scrape jobs `otel` + `aio-annotated-pod-metrics` | kubectl | ama-metrics reads the ConfigMap by name | `scripts/aio-observability.sh` |
| 55 | Point AIO at the collector | `az iot ops upgrade --ops-config …` | The instance's extension settings, not exposed as an ARM property | `scripts/aio-observability.sh` |
| 56 | Solar + AIO health dashboards, panel renders | Grafana HTTP API with an Entra token | Grafana content isn't ARM | `scripts/grafana-dashboard.sh` (Grafana on) |

**Trap: the OpenTelemetry Collector chart must match the image.** Learn's values pin image 0.143.0; chart 0.184.3
renders `service.telemetry.resource` in a newer shape and the collector crash-loops with `'service.telemetry.resource[attributes]' expected type 'string'`.
Chart 0.143.1 (appVersion 0.143.0) works.

**Observed: after `az iot ops upgrade --ops-config`, the extension still shows `observability.metrics.enabled: False`**,
yet AIO pushes metrics to the collector (626 series within two minutes, `otel` job up in the workspace).

Node-RED and Delta traps: `docs/node-red-sungrow.md`.

## Session 7a: cluster connect, enrichment, buffering, log panels (2026-12-11)

| # | Step | Bicep or CLI | Why | Command (as run) |
|---|---|---|---|---|
| 57 | Kubernetes role for the operator's Entra user (`view`) and kubectl through `az connectedk8s proxy` | kubectl + CLI | Kubernetes RBAC isn't ARM; the proxy is a client-side process | `scripts/cluster-connect.sh` |
| 58 | Operator role may write state store keys `lab_*` | **Bicep** (`infra/aio/broker-external.bicep`) | | `scripts/deploy.sh broker-external` |
| 59 | Flow `solar-enriched` | **Bicep** (`infra/aio/dataflows.bicep`) | | `scripts/deploy.sh dataflows` |
| 60 | Dataset into the state store | MQTT 5 state store protocol (`tools/mqtt5_probe.py statestore-set`) | Data, not configuration; no ARM surface | `scripts/dataflow-enrich.sh` |
| 61 | Data flow outage test | kubectl (pod delete) | A test, not configuration | `scripts/dataflow-buffer-test.sh` |
| 62 | AIO dashboard log panels rendered | Grafana HTTP API | | `AIO_LOG_PANELS=1 scripts/grafana-dashboard.sh` (Grafana on) |

**Lesson: do not write to Arc-projected resources while the edge is offline.** A tag merge (`az tag update`) on every
resource in the group, run while the VM was deallocated, left the custom location at `provisioningState: Failed`
for hours (everything through it kept working; ARM's own state said Succeeded). Re-applying the same tags with the
cluster online put it back to Succeeded within 20 seconds. Every AIO child resource and schema stayed Succeeded.

**Trap: through cluster connect, Kubernetes sees the Entra user as the user principal name**, not the object id.
A ClusterRoleBinding to the object id matches nothing.

**Trap: `az connectedk8s proxy` leaves its helper (`~/.clientproxy/arcProxy_*`) running** when you kill the `az`
process (and `az` may be a wrapper script whose Python child survives a plain `kill`). `scripts/cluster-connect.sh`
kills both by command line and repeats until the helper stays gone.

**Trap: killing `scripts/arcssh.sh` leaves its ssh forward running.** Kill the forward by its `-L` spec too.

**Trap: Container insights files every stderr line as `LogLevel=error`.** The AIO broker writes its informational
(`<6>`) lines to stderr, so the dashboard's "Error & Warning Logs" panel is mostly informational lines.

## Session 8 (2026-12-12): cameras through the Akri connectors

| # | Step | Bicep or CLI | Why | Command (as run) |
|---|---|---|---|---|
| 63 | Resource sync (edge to cloud) | CLI | It looks up the K8 Bridge service principal and gives it a role on the custom location | `az iot ops enable-rsync -n aio-iot-lab-ne -g rg-iot-lab-ne` |
| 64 | Connector templates, devices, assets | **Bicep** (`infra/aio/cameras.bicep`) | Learn shows the portal, CLI and (for devices and assets) Bicep | `scripts/deploy.sh cameras` |
| 65 | Camera login into the cluster (real camera only) | CLI | Same secret sync as step 18 | `az iot ops secretsync secret set … --secret-map <vault-secret>=username` |
