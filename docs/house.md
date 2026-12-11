# The replayed house: Zigbee2MQTT and C-Bus, one device type at a time (series part 6)

The house's own MQTT traffic was captured for a day (Zigbee2MQTT and the C-Bus bridge cbus2-mqtt, read-only) and
is **replayed** into the lab's house-broker stand-in, which is bridged to the Azure IoT Operations broker as in part
5. The capture is private and not in this repo (`tests/fixtures/house-synthetic.jsonl` is a tiny synthetic stand-in
with the same shapes). Nothing is ever sent toward the real house.

This page is built the way the post tells it: **one device type at a time**, each step a separate PR. Each step
records what was added, what did not change, the commands, and a check that the earlier types still flow.

## The design choice that makes this incremental

- **One schema and one data flow per device type**, all reading the same source topic
  (`lab/<site>/house/zigbee2mqtt/+`, Zigbee2MQTT's own layout) and each keeping only its own type. Adding a type
  adds one schema, one table and one flow; nothing that exists is edited.
- **The device type comes from the house itself**: Zigbee2MQTT's retained `bridge/devices` document lists every
  device and what it *exposes*. `scripts/house-dataset.sh` turns it into a state store dataset (`lab_z2m_devices`:
  IEEE address, friendly name, model, vendor, type) that every flow uses for enrichment and routing.
- **Unknown types are not lost silently**: an "unhandled" flow keeps one row per message whose type no flow takes
  yet (step 1 onwards), so a new device type shows up in a table before anyone writes a schema for it.
- **Shared, written once**: the bridge, the dataset, the identity rule (device key = IEEE address, label = friendly
  name) and the common columns (`ts, site, deviceId, label, model, vendor, deviceClass, sourceTopic`).

The alternative, one wide schema for all types, would be one table and one flow, but every new type would change
that schema (a new version for everyone), every column would be null for most rows, and a mistake in one type's
mapping would stop all of them: in a Delta flow a record with a field the schema doesn't declare is dropped.

## Step 0: replay plumbing (no schema yet)

| Added | Why |
|---|---|
| `tools/mqtt_replay.py` | Standard-library replayer: merges capture files by time, publishes the retained bridge documents first, `--speed`, `--collapse-gaps`, `--start/--end`, `--only <topic prefix>`, `--virtual-clock` (rewrites `last_seen` to replay start + capture time, so a 10 s report stays 10 s apart even at 60x) |
| `k8s/home-broker/house-sim.yaml`, `scripts/house-replay.sh` | A pod next to the stand-in broker that holds the capture (copied in at run time) and runs the replay |
| `k8s/home-broker/mosquitto.yaml` | Bridge OUT: `zigbee2mqtt/+`, `+/availability`, `bridge/{devices,info,state,event}` under `lab/edge01/house/` |
| `infra/aio/broker-external.bicep` | The bridge role may publish `lab/<site>/house/zigbee2mqtt/#` |
| `tools/z2m_devices_dataset.py`, `scripts/house-dataset.sh` | `bridge/devices` (retained, read from the AIO broker) -> dataset `lab_z2m_devices` in the state store |
| `tools/mqtt5_probe.py --payload-only` | Read a retained document raw |

Nothing schema-specific: the bridge and the dataset work for any device type.

```bash
scripts/deploy.sh broker-external && scripts/home-broker.sh
HOUSE_SAMPLES=<capture dir> scripts/house-replay.sh setup
scripts/house-replay.sh run --start 0 --end 600 --speed 10   # ten capture minutes, all types
scripts/house-dataset.sh
```
