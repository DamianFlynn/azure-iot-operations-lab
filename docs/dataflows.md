# Data flows: the edge broker to the cloud and back (lab session 5)

```text
ESPHome-style device ──► house Mosquitto ──bridge (X.509)──► AIO broker (edge) ──data flows──► Event Hubs (Kafka)
                                                                 ▲   │                       ├► ADLS Gen2, Delta table
Event Grid MQTT client ── cmd/<site>/<node>/<switch> ──► Event Grid ─┘   └───────────────────► └► Event Grid MQTT
```

| Layer | What | Cost while on |
|---|---|---|
| `infra/cloud-sinks` (always) | Container `telemetry` in the ADLS Gen2 account, Delta schema `lab-telemetry-delta:1` in the schema registry, roles | pennies |
| `infra/cloud-sinks` (`LAB_EVENTHUBS=true`) | Event Hubs Standard, 1 TU, hub `telemetry`, local auth off | EUR 0.0273/h + EUR 0.0255 per million events |
| `infra/cloud-sinks` (`LAB_EVENTGRID=true`) | Event Grid namespace with MQTT, topic space `lab` (`lab/#`, `cmd/#`), optional X.509 test client | EUR 0.0365/h + EUR 0.91 per million MQTT operations |
| `infra/aio/dataflows.bicep` | Endpoints `adls-delta`, `eventhubs`, `eventgrid`; profile `lab-cloud` (1 instance); five flows | (AIO node meter) |

Every endpoint authenticates as the AIO cloud-connection identity (`id-iot-lab-aio-cloud`, federated to the `aio-dataflow` service account). There are no keys or connection strings anywhere.

**The transform** (all three cloud flows):
- keep every field;
- add `temperatureF = temperatureC * 9/5 + 32`;
- add `sourceTopic` from `$metadata.topic`.

**Trap: a map entry *moves* its input.** Even with the `*` pass-through, `temperatureC → temperatureF` removed `temperatureC`. The first Delta commit shows it null in all three records. Map it to itself as well to keep it.

## Try it with a plain MQTT client

`scripts/dataflow-test.sh` does all of this with `tools/mqtt5_probe.py` through an Arc SSH tunnel. With mosquitto clients and the same certificates, a reader would type:

```bash
# edge -> cloud: a device publishes JSON on the AIO listener (X.509, client id = certificate CN)
mosquitto_pub -h <listener> -p 8883 --cafile aio-ca.pem --cert sensor-01.pem --key sensor-01.key -i sensor-01 -V mqttv5 \
  -t lab/edge01/sensor-01/telemetry -m '{"deviceId":"sensor-01","temperatureC":21.5,"humidity":43}'

# ...arrives transformed on Event Grid (the test client authenticates by thumbprint; username = its authentication name)
mosquitto_sub -h <namespace>.<region>-1.ts.eventgrid.azure.net -p 8883 --cafile /etc/ssl/cert.pem \
  --cert eg-operator-probe.pem --key eg-operator-probe.key -u operator-probe -i eg-watch -V mqttv5 -t 'lab/#' -v
#   lab/edge01/sensor-01/telemetry {"deviceId":"sensor-01","humidity":43,"sourceTopic":"lab/edge01/sensor-01/telemetry","temperatureC":21.5,"temperatureF":70.7}

# ...and is echoed back from Event Hubs onto the edge (reader: SAT, MQTT 5 enhanced auth)
mosquitto_sub -h <listener> -p 8883 --cafile aio-ca.pem -V mqttv5 -i reader -t 'lab/edge01/cloud/#' -v \
  -D CONNECT authentication-method K8S-SAT -D CONNECT authentication-data "$(cat reader.jwt)"

# cloud -> edge -> device: an Event Grid client sends a command; the device on the house broker switches
mosquitto_pub -h <namespace>.<region>-1.ts.eventgrid.azure.net -p 8883 --cafile /etc/ssl/cert.pem \
  --cert eg-operator-probe.pem --key eg-operator-probe.key -u operator-probe -i eg-cmd -V mqttv5 \
  -t cmd/edge01/esp32-sim/relay -m ON
mosquitto_sub -h mosquitto.lab-home -t 'esp32-sim/switch/relay/#' -v      # on the house broker
#   esp32-sim/switch/relay/command ON
#   esp32-sim/switch/relay/state ON
```

**The Delta table:** `az storage fs file list -f telemetry --account-name <account> --auth-mode login --recursive true` shows `telemetry/_delta_log/*.json` and `part-*.snappy.parquet`. Each commit's `add.stats` carries the record count and min/max per column.

## Fabric: documented, not tested

Learn (*Configure data flow endpoints for Microsoft Fabric OneLake*, updated 2026-09-17) needs:
- a Fabric **workspace other than "My workspace"** with a lakehouse (schemas off), which means a Fabric capacity;
- the AIO identity as workspace **Contributor**;
- the tenant setting allowing service principals to use Fabric APIs.

The endpoint is `endpointType: 'FabricOneLake'`, host `https://onelake.dfs.fabric.microsoft.com`, `oneLakePathType: 'Tables'`, Delta with a schema, exactly like the ADLS flow. Untested here: it needs paid (or trial) capacity.

## Devices in Grafana (not AIO health)

House devices → Mosquitto → **Telegraf** (`k8s/device-metrics/telegraf.yaml`, official image by digest) → Prometheus metrics, e.g. `esphome_sensor_value{node="esp32-sim",sensor="temperature"}`. The cluster's managed Prometheus agent scrapes them (`ama-metrics-prometheus-config`) into the Azure Monitor workspace, and Managed Grafana graphs them (`grafana/dashboards/edge-devices.json`). Import and render with `scripts/grafana-dashboard.sh` while Grafana is on.

| Route to a device graph | Monthly cost for a few devices | Why not (or why) |
|---|---|---|
| **Telegraf → managed Prometheus → Azure Monitor workspace → Grafana** (chosen) | cents (ingestion EUR ~0.15 per 10 M samples) + Grafana only while on | Reuses what the lab already has; works offline-tolerant at the edge |
| Event Hubs → Azure Data Explorer (free cluster) → Grafana ADX plugin | free cluster, + Event Hubs EUR ~20/month always on | The free cluster is personal (not an ARM resource, no Bicep) |
| Event Hubs → Fabric Eventhouse → Grafana / Real-Time dashboards | Fabric capacity (F2 is about EUR 0.36/h while on) | Paid capacity |
| Logs ingestion API / DCR → Log Analytics → Grafana | ~EUR 2.3/GB | Needs a custom pusher: data flows don't write to Log Analytics |
