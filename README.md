# Azure IoT Operations lab

This is the reference code for the **Azure IoT Operations at the edge** blog series on [damianflynn.com](https://damianflynn.com). It builds the lab the posts are written from:

1. An Ubuntu 24.04 "edge server" made manageable from Azure without opening a port (Azure Arc).
2. K3s on it, Arc-enabled as a Kubernetes cluster.
3. Azure IoT Operations **Standard** with secure settings.
4. A broker listener for clients outside the cluster: TLS, X.509 and service-account-token authentication, an authorization policy.
5. The house's own MQTT world (Mosquitto, Home Assistant, ESPHome devices) meets the edge broker: a Mosquitto stand-in bridged to that listener, with a simulated ESPHome device.
6. Data flows from the edge broker to the cloud and back (Event Hubs, Delta on ADLS Gen2, Event Grid MQTT), and device graphs in Grafana. See `docs/dataflows.md`.
7. Node-RED at the edge, as a gateway. See `docs/node-red-sungrow.md`.
8. A (simulated) Sungrow inverter over Modbus TCP, through Node-RED. Same page.
9. A replayed house speaking Zigbee2MQTT: the first device type. See `docs/house.md`, steps 0 and 1.
10. That house grows: more device types, commands, a second schema version, C-Bus. Same page, steps 2 to 6.
11. Cameras through the Akri connectors. See `docs/akri-cameras.md`.
12. The data in Power BI and Fabric. See `docs/enterprise-analytics.md`.
13. Smart logic: where automations should live. See `docs/automations.md`.

The numbers are the parts of the series.

### Standard, as built (and what Essentials would change)

The lab runs the **Standard** SKU (`az iot ops create --sku Standard`, the CLI default; the instance's `sku.name`). Everything in the posts was built and tested on Standard. Essentials has **not** been deployed or tested here. Per Learn [*Azure IoT Operations versions, support, and licensing*](https://learn.microsoft.com/azure/iot-operations/overview-support#supported-skus) (updated 2026-11-21), Essentials differs from Standard as follows:

| | Essentials | Standard |
|---|---|---|
| Versions | 1.5.x (2610) and later | all supported versions |
| Nodes | single-node only | single- and multi-node |
| Connector for OPC UA | not supported | supported |
| Operations Experience users | at most 2 | at most 5 |
| Data flow graphs | at most 2 | fully supported |
| Akri connectors | supported | supported |

The lab is a single node and uses no OPC UA connector. `docs/automations.md` runs up to four data flow graphs at once, and Essentials allows two; everything else *should* follow the same steps on Essentials. That is an inference from the table, not a test. Prices are on the [pricing page](https://azure.microsoft.com/pricing/details/iot-operations/).

> **This is a lab, not a product.** It is sized, secured and priced for one person learning on their own subscription. In particular:
>
> - The "edge server" is an **Azure VM in Azure Arc *evaluation* mode**. Its guest agent is disabled and the Azure metadata endpoint is blocked for the host and its pods. That is supported for evaluation only, so never do it to a production VM. On a real edge server (a box in a cabinet, an industrial PC, a VM on your own hypervisor) you skip `scripts/vm/arc-eval-prep.sh` and `scripts/vm/block-pod-imds.sh` and install the agent directly.
> - It costs money while it exists. See the cost notes in the posts, and tear it down with `docs/teardown.md`.

## What you must change before using it

| What | Where |
|---|---|
| Your subscription and tenant | Copy `lab.env.example` to `lab.env` (git-ignored) and fill it in. Every script refuses to run unless the Azure CLI is on exactly that subscription, in its home tenant (`assert_lab_subscription`). |
| Region and names | `northeurope` and the `rg-iot-lab-ne`, `vm-iot-lab-ne-edge01`, `edge01`, `k3s-iot-lab-edge01`, `aio-iot-lab-ne` names are defaults in the Bicep parameters and `scripts/lib.sh`. Azure IoT Operations is only available in some regions; check its support page. |
| Budget | `infra/landing-zone/main.bicep`: the amount is in your subscription's billing currency. Alerts go to the subscription's Owners (a role, not an address). |
| Your SSH key and IP | `LAB_SSH_SOURCE_IP` (your public IP, for the first build only) and `~/.ssh/iot-lab_ed25519` (`ssh-keygen -t ed25519 -f ~/.ssh/iot-lab_ed25519`). |
| VM size | `Standard_D8s_v5` or `Standard_D8as_v5`. Check your quota first: `az vm list-usage -l <region>`. |
| CI | `infra/ci/main.bicep` takes your `owner/repo`; see `docs/ci.md`. |

## Layout

| Path | What |
|---|---|
| `infra/landing-zone/` | Subscription scope: resource group + tags, subscription budget |
| `infra/lab/main.bicep` | Private VNet, NSG (SSH rule optional), public IP (outbound path), the VM with nightly auto-shutdown, Key Vault (RBAC), Log Analytics (1 GB/day cap) |
| `infra/lab/arc-onboarding.bicep` | Entra app + service principal (Microsoft Graph Bicep) with *Azure Connected Machine Onboarding* on the resource group only |
| `infra/lab/arc-ssh.bicep` | SSH over Arc (connectivity endpoint + service configuration), Entra ID SSH login extension and role |
| `infra/monitoring/` | Azure Monitor agent on the Arc server (as an Arc extension), its data collection rule, an Azure Monitor workspace; Managed Grafana behind a switch (`deployManagedGrafana`, off by default: `scripts/grafana-on.sh` / `grafana-off.sh`) |
| `infra/aio/main.bicep` | Azure IoT Operations dependencies: schema-registry storage, schema registry, Device Registry namespace, two user-assigned identities |
| `infra/aio/broker-external.bicep` | Part 4: LoadBalancer listener on 8883 with automatic TLS, X.509 + SAT authentication, an allow-only authorization policy |
| `infra/registry/` | Container registry (Basic, no admin user, no anonymous pull) and the pull identity federated to a cluster service account |
| `infra/cloud-sinks/` | The cloud ends of the data flows: Delta container + schema (always), Event Hubs and Event Grid MQTT (switches, off by default) |
| `infra/aio/dataflows.bicep` | Data flow profile, endpoints (managed identity) and flows, with a transform |
| `infra/aio/cameras.bicep`, `containers/camera-sim/`, `k8s/camera-sim/` | Akri connectors for ONVIF and media, and a SIMULATED camera for them. See `docs/akri-cameras.md` |
| `grafana/` | Dashboards as JSON (edge devices, solar), and rendered panels; the AIO health dashboard is Learn's sample, fetched at a pinned commit |
| `k8s/observability/` | OpenTelemetry Collector values for Azure IoT Operations metrics (Learn's, with a matching chart pin) |
| `k8s/node-red/`, `nodered/` | Parts 7 and 8: Node-RED and the SIMULATED Sungrow logger; flows as code (`nodered/gen_flows.py`). See `docs/node-red-sungrow.md` |
| `rules/`, `infra/aio/rules.bicep`, `operators/houserules/`, `functions/house-rules/`, `infra/cloud-rules/` | Automations: the same two rules in Node-RED, a data flow, a data flow graph, a WASM operator and an Azure Function, measured side by side. See `docs/automations.md` |
| `legacy/iot-hub-direct-bridge/` | Not deployed: the session 4 IoT Hub evidence, kept for a sidebar |
| `k8s/`, `containers/` | Kubernetes manifests (registry pull binding, the house broker and the simulated ESP32, the device-metrics exporter) and the images: test image, Node-RED with its Modbus nodes, the Sungrow simulator |
| `analytics/`, `scripts/analytics-deploy.py` | The solar Delta table in Power BI (model and report as code, published by API), and the prepared Fabric variant. See `docs/enterprise-analytics.md` |
| `tools/delta_inventory.py`, `tools/delta_expected.py` | What the Delta tables hold, read from their logs; the figures a report should show |
| `tools/house_synthetic.py`, `tests/` | A synthetic house to replay, so you can follow `docs/house.md` and `docs/automations.md` without a capture of your own; and its tests |
| `tools/mqtt5_probe.py` | A standard-library MQTT 5 client for the listener tests (no installs on the operator host) |
| `infra/ci/` | The GitHub Actions identity: a managed identity with federated credentials, least-privilege roles |
| `scripts/` | Operator scripts (`deploy.sh <layer>` runs what-if, then create); `scripts/vm/` runs on the VM |
| `docs/cli-only-steps.md` | Every step that is not Bicep, and why (Azure CLI or shell, with the evidence) |
| `docs/module-sources.md` | Where every resource comes from (Innofactor verified-solutions module, Azure Verified Module, or hand-written and why), and the gaps |
| `docs/dataflows.md`, `docs/node-red-sungrow.md` | Data flows; Node-RED and the Sungrow logger (what is simulated, where the code comes from, what changed) |
| `docs/ci.md`, `docs/teardown.md` | CI design and teardown |

Pinned versions:

- **Modules:** see `docs/module-sources.md` (every module is pinned and pulled anonymously).
- **Other:** Node-RED 4.1.18 (Node 22) with `node-red-contrib-modbus` 5.62.1, OpenTelemetry Collector 0.143.0 (chart 0.143.1), Telegraf 1.40.4, Microsoft Graph Bicep extension 1.0.0, K3s channel `v1.36`, Azure IoT Operations 1.5.x (1.5.45; CLI extension `azure-iot-ops` 2.11.2), `Microsoft.IoTOperations` API 2026-10-01, msi-acrpull v1.31.4.

## Order of a full build

```bash
cp lab.env.example lab.env && $EDITOR lab.env
scripts/register-providers.sh                          # once per subscription
scripts/deploy.sh landing-zone                         # what-if, then create
LAB_SSH_SOURCE_IP=<your-ip> scripts/deploy.sh lab      # first build only: SSH open to one IP
# part 1 - Arc-enabled server (evaluation mode)
VMSSH="ssh -i ~/.ssh/iot-lab_ed25519 labadmin@<vm-public-ip>"
$VMSSH "bash -s" < scripts/vm/arc-eval-prep.sh
VMSSH="$VMSSH" scripts/arc-onboard-server.sh
scripts/deploy.sh arc-ssh                              # SSH over Arc
scripts/deploy.sh lab                                  # SSH rule removed: az ssh arc from here on
scripts/deploy.sh monitoring
# part 2 - K3s + Arc-enabled Kubernetes
scripts/arcssh.sh "bash -s" < scripts/vm/k3s-install.sh
scripts/arcssh.sh "bash -s" < scripts/vm/block-pod-imds.sh   # lab only
scripts/connect-cluster.sh
scripts/cluster-connect.sh                             # kubectl through Arc cluster connect (read-only role)
# part 3 - Azure IoT Operations (Standard)
scripts/deploy.sh aio-deps
scripts/aio-deploy.sh                                  # needs kubectl through: scripts/arcssh.sh -N -L 16443:127.0.0.1:6443
# part 4 - broker listener for clients outside the cluster
scripts/broker-pki.sh                                  # test CA + device certs (kept in ~/iot-lab-work/pki) + ConfigMap
scripts/deploy.sh broker-external
scripts/broker-external-test.sh                        # 11 cases from the operator host, through an Arc SSH tunnel
# part 5 - the house broker, bridged to the AIO broker
scripts/home-broker.sh                                 # certs, Mosquitto, simulated ESP32
scripts/home-broker-test.sh                            # AIO side, through the Arc tunnel
# part 6 - data flows to the cloud and back (paid sinks only for a test: scripts/sinks-off.sh after)
export LAB_EG_PROBE_THUMB=$(scripts/eventgrid-probe-cert.sh)   # test client certificate for Event Grid
LAB_EVENTHUBS=true LAB_EVENTGRID=true scripts/deploy.sh cloud-sinks
LAB_EVENTHUBS=true LAB_EVENTGRID=true scripts/deploy.sh dataflows
scripts/dataflow-test.sh
scripts/dataflow-enrich.sh                             # enrichment from a state store dataset (datasets/sites.jsonl)
scripts/dataflow-buffer-test.sh                        # data flow pod deleted mid-stream: nothing lost
scripts/device-metrics.sh                              # device metrics -> managed Prometheus -> Grafana
# container registry (addendum)
scripts/deploy.sh registry
scripts/acr-build.sh containers/hello-edge lab/hello-edge 0.1.0
scripts/registry-pull.sh                               # msi-acrpull + AcrPullBinding + test pod
# part 3 addendum - Azure IoT Operations health metrics (OTel collector, scrape jobs, AIO pointed at the collector)
scripts/aio-observability.sh
# parts 7 and 8 - Node-RED and the SIMULATED Sungrow logger
scripts/deploy.sh broker-external && scripts/deploy.sh cloud-sinks && scripts/deploy.sh dataflows
scripts/node-red.sh                                    # certs, images, secrets, Node-RED + simulator, Telegraf
# parts 9 and 10 - the replayed house: docs/house.md
# part 11 - cameras through the Akri connectors (docs/akri-cameras.md)
az iot ops enable-rsync -n aio-iot-lab-ne -g rg-iot-lab-ne
scripts/camera-sim.sh                                  # SIMULATED camera: image, pod
kubectl apply -f k8s/camera-sim/media-pvc.yaml         # edge volume for snapshots and clips
scripts/deploy.sh cameras                              # connector templates, devices, assets
scripts/camera-watch.sh camera-sim 70                  # events on the broker
# part 12 - Power BI and Fabric: docs/enterprise-analytics.md
# part 13 - automations: docs/automations.md
# Grafana for a screenshot session only
scripts/grafana-on.sh && scripts/grafana-dashboard.sh && scripts/grafana-off.sh
scripts/cost.sh                                        # at the start and end of every session
```

## Licence

MIT. See `LICENSE`. No warranty; you pay for what you deploy.
