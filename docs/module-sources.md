# Where each resource comes from

The rule for every resource in this lab, in order:

1. **An Innofactor verified-solutions module** (IVS), if one fits;
2. else **an Azure Verified Module** (AVM) from the public Bicep registry;
3. else **hand-written Bicep**, with the reason written down here.

All versions are pinned. Everything is pulled **anonymously**: no registry login, no credential and no Azure sign-in. A reader of this public repository can restore every module exactly as CI does. Checked 2026-12-10 by building every layer in an environment with no Azure CLI profile and no registry credentials.

## The two registries

| Alias | Registry | Public? | Index |
|---|---|---|---|
| `br/public` | `mcr.microsoft.com/bicep` (AVM) | yes | [Azure/Azure-Verified-Modules](https://github.com/Azure/Azure-Verified-Modules), `docs/static/module-indexes/*.csv` |
| `br/ivs` | `piacbicepregistryacr.azurecr.io` (IVS) | yes: anonymous pull is enabled | [innofactororg/azure-modules](https://github.com/innofactororg/azure-modules), `docs/static/module-indexes/*.csv` |

`bicepconfig.json` defines the `br/ivs` alias. Each IVS artifact carries its compiled template and its source files, so the source can be read without access to any private repository.

## The table

| Layer | Resource | Source | Version | Why |
|---|---|---|---|---|
| landing-zone | Resource group | AVM `avm/res/resources/resource-group` | 0.4.4 | |
| landing-zone | Subscription budget | AVM `avm/res/consumption/budget` | 0.3.8 | |
| lab | NSG | AVM `avm/res/network/network-security-group` | 0.5.4 | |
| lab | Virtual network | AVM `avm/res/network/virtual-network` | 0.10.2 | IVS `ptn/network/workload-networking` 0.4.11 is a hub-and-spoke workload pattern (peering, Network Watcher): far more than one lab subnet |
| lab | Public IP | AVM `avm/res/network/public-ip-address` | 0.13.0 | |
| lab | Edge VM | AVM `avm/res/compute/virtual-machine` | 0.23.0 | IVS `ptn/lz/image-host` 0.4.0 doesn't fit: it pins AVM VM 0.15.0, forces computer name = resource name, adds its own NSG and NIC naming, and uses `AutomaticByPlatform` patching, which needs the guest agent this lab removes (an Azure VM can't be Arc-enabled with the agent running) |
| lab | Key Vault | AVM `avm/res/key-vault/vault` | 0.15.0 | |
| lab | Log Analytics workspace | AVM `avm/res/operational-insights/workspace` | 0.16.2 | |
| lab | Arc onboarding app and service principal | hand-written (`Microsoft.Graph` Bicep extension 1.0.0) | | Gap: no AVM or IVS module for Graph resources |
| lab | Arc onboarding role (RG) | AVM `avm/res/authorization/role-assignment/rg-scope` | 0.1.1 | |
| arc-ssh | HybridConnectivity endpoint + SSH service configuration | hand-written | | Gap |
| arc-ssh | AADSSHLogin extension on the Arc machine | AVM `avm/res/hybrid-compute/machine/extension` | 0.2.0 | |
| arc-ssh | VM Administrator Login (RG) | AVM `role-assignment/rg-scope` | 0.1.1 | |
| monitoring | Azure Monitor Agent on the Arc machine | AVM `avm/res/hybrid-compute/machine/extension` | 0.2.0 | |
| monitoring | Data collection rule | AVM `avm/res/insights/data-collection-rule` | 0.11.0 | |
| monitoring | DCR association | hand-written | | Gap |
| monitoring | Azure Monitor workspace (Prometheus) | hand-written | | Gap |
| monitoring | Managed Grafana (switch, off by default) | **IVS** `avm/res/dashboard/grafana` | 0.2.0 | AVM's Grafana module is still *Proposed*. The IVS module doesn't expose `grafanaIntegrations`, so the workspace link is a PATCH in `scripts/grafana-on.sh` |
| monitoring | Grafana reads the workspace | AVM `avm/ptn/authorization/resource-role-assignment` | 0.1.2 | |
| monitoring | Grafana reads the RG | AVM `role-assignment/rg-scope` | 0.1.1 | |
| aio-deps | Storage account (schema registry) | AVM `avm/res/storage/storage-account` | 0.33.4 | |
| aio-deps | Schema registry | hand-written | | Gap |
| aio-deps | Schema registry → container role | AVM `avm/ptn/authorization/resource-role-assignment` | 0.1.2 | |
| aio-deps | Device Registry namespace | hand-written | | Gap |
| aio-deps | Secrets and cloud-connection identities | AVM `avm/res/managed-identity/user-assigned-identity` | 0.6.0 | |
| broker-external | Broker authentication, authorization, listener | hand-written (`Microsoft.IoTOperations` 2026-10-01) | | Gap: AVM `iot-operations/instance` is only *Proposed* |
| cloud-sinks | Event Hubs namespace + hub (switch) | AVM `avm/res/event-hub/namespace` | 0.15.3 | No IVS module. Local auth off, Kafka on |
| cloud-sinks | Event Grid namespace with MQTT, topic space, test client, bindings (switch) | AVM `avm/res/event-grid/namespace` | 0.8.0 | No IVS module |
| cloud-sinks | Delta container, schema + version, container role assignments | hand-written container and schema; AVM `ptn/authorization/resource-role-assignment` 0.1.2 | | Schema registry schemas are a gap, like the registry itself |
| dataflows | Data flow profile, endpoints, flows | hand-written (`Microsoft.IoTOperations` 2026-10-01) | | Same gap as the broker resources |
| cloud-sinks (session 6) | Container `solar`, schema `lab-solar-delta` v1 + v2, container roles | as the row above | | Parts 7–8: the solar Delta table |
| dataflows (session 6) | Flow `solar-to-delta` | as the row above | | |
| broker-external (session 6) | Roles `gateway` (Node-RED publishes) and `metrics` (Telegraf subscribes) | as the broker row | | |
| (not Bicep) | OpenTelemetry Collector for AIO metrics | Helm chart `open-telemetry/opentelemetry-collector` 0.143.1 with Learn's values | | Learn's manual path; a Kubernetes workload, not an ARM resource |
| rules | Data flow profile `lab-rules`, data flows, data flow graphs, registry endpoint (`infra/aio/rules.bicep`) | hand-written (`Microsoft.IoTOperations` 2026-10-01); role: AVM `ptn/authorization/resource-role-assignment` 0.1.2 | | Same gap as the broker resources |
| cloud-rules | Function app (Flex Consumption), its plan, storage and Application Insights (`infra/cloud-rules`) | hand-written; roles: AVM `ptn/authorization/resource-role-assignment` 0.1.2 | | Up for an hour, then deleted: one short file instead of four modules. For anything that stays, use AVM `web/site`, `web/serverfarm`, `storage/storage-account` and `insights/component` |
| registry | Container registry | AVM `avm/res/container-registry/registry` | 0.13.3 | IVS `ptn/lz/container-registry` 0.3.0 doesn't fit a lab: subscription scope with its own resource group, a forced `CanNotDelete` lock, no outputs, no role-assignment input, and default tags that name a person |
| registry | Pull identity + federated credential | AVM `user-assigned-identity` | 0.6.0 | |
| ci | CI identity + two federated credentials | AVM `user-assigned-identity` | 0.6.0 | |
| ci | Contributor and conditioned RBAC Administrator (RG) | AVM `role-assignment/rg-scope` | 0.1.1 | |
| ci | Custom role "IoT lab subscription deployer" | hand-written | | AVM `ptn/authorization/role-definition` 0.1.1 deploys at management-group scope only |
| ci | Subscription role assignments | AVM `role-assignment/sub-scope` | 0.1.1 | |

These are not Bicep at all; they're CLI or kubectl (see `cli-only-steps.md`):
- Arc server onboarding;
- K3s;
- `az connectedk8s connect`;
- the AIO instance (`az iot ops init/create`, secret sync, identity assign);
- the ACR build;
- the msi-acrpull chart and its AcrPullBinding;
- the broker's trusted-CA ConfigMap.

AVM modules exist for the connected-cluster and machine ARM resources. They aren't used: the agents that make those resources real are installed by the CLI, on the machine.

### Also considered, not adopted

- **IVS `ptn/management/register-providers` 0.1.12.** It registers providers through a deployment script that runs as a standing user-assigned identity with **Contributor on the subscription**. The lab registers its providers once with `scripts/register-providers.sh` (an Owner, interactively), so CI never needs `*/register/action`. Candidate improvement for IVS: a custom role limited to `*/register/action`, and remove the identity once the script has run.
- **IVS `ptn/lz/subscription-configuration` 0.1.13.** Defender plans and management-group placement: not a lab concern.
- **IVS `res/resources/tags` 0.1.1.** The tags are set on each resource; nothing to gain.

## Gaps

Each gap has neither an IVS pattern nor an AVM module (AVM index checked 2026-12-10), unless noted.

| Resource type | Candidate | Note |
|---|---|---|
| `Microsoft.Monitor/accounts` (Azure Monitor workspace) | AVM upstream | Used by every managed-Prometheus setup |
| `Microsoft.Insights/dataCollectionRuleAssociations` | AVM upstream (as a child of the DCR module) | |
| `Microsoft.HybridConnectivity/endpoints` + `serviceConfigurations` | AVM upstream | Needed for SSH to any Arc server |
| `Microsoft.DeviceRegistry/schemaRegistries`, `namespaces` | AVM upstream | Azure IoT Operations dependencies |
| `Microsoft.IoTOperations/instances` and broker children | AVM upstream (proposal exists, *Proposed*) | Listener, authentication and authorization are the parts users write by hand most |
| `Microsoft.Graph` applications and service principals | n/a | Graph extension resources; no registry module pattern yet |
| Subscription-scope custom role definition | AVM upstream | The AVM pattern is management-group scope only |
| Managed Grafana `grafanaIntegrations` | **IVS back** | Add an `azureMonitorWorkspaceIntegrations` parameter to `res/dashboard/grafana` |
| Container registry for a single workload | **IVS back** | `ptn/lz/container-registry`: make the lock optional, accept role assignments, return the login server, drop personal default tags |
| Provider registration | **IVS back** | `ptn/management/register-providers`: least-privilege role for its identity |

## Legacy

`legacy/iot-hub-direct-bridge/` (IoT Hub F1 via AVM `devices/iot-hub` 0.4.0, the data-flow-to-IoT-Hub experiment) is kept as evidence and is **not deployed**. See its README.
