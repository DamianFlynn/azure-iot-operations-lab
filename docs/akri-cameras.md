# Cameras through the Akri connectors (ONVIF and media)

Azure IoT Operations ships connectors that Akri services start for you: you describe a device in Azure Device
Registry, and a connector pod that speaks its protocol appears on the edge. This page does that for a camera, first a
**simulated** one that you can run yourself, then (at the end, with placeholders) what changed with a real one.

Built and tested on Azure IoT Operations 1.5.45 (Standard) with connector version 1.5.1, on 2026-12-12. Learn pages
read the same day:

| Page | Updated | What it says about status |
|---|---|---|
| Learn about Akri services | 2026-11-11 | Lists the connectors; no GA or preview label per connector |
| Connector for ONVIF | 2026-07-31 | No preview label. Profiles S and T. No network discovery: you name the camera |
| Media connector | 2026-11-11 | No preview label |
| Media connector storage and retention | 2026-11-18 | No preview label |
| Versions, support and licensing | 2026-11-21 | Akri connectors: supported on both Essentials and Standard |
| Azure Container Storage enabled by Azure Arc | 2026-12-03 | **Preview** (needed only to send files to the cloud) |

## The pieces

```text
camera --ONVIF (HTTP)--> connector for ONVIF --events--> AIO broker --> data flow --> Delta table
   |                                                          |-------> Telegraf --> Prometheus --> Grafana
   '----RTSP (video)---> media connector ----snapshots------> AIO broker
                                         '---snapshots, clips--> a volume on the edge
```

Two connectors, because a camera is two things: a control and event interface (ONVIF) and a video stream (RTSP).

## Step 1: enable the connectors, and a camera to point them at

| Added | Why |
|---|---|
| `az iot ops enable-rsync -n <instance> -g <group>` | Once per instance. Lets what the edge discovers come back to Azure. In practice: one role assignment for the K8 Bridge service principal on the custom location |
| `infra/aio/cameras.bicep` | The two connector templates and the camera as a device |
| `containers/camera-sim`, `k8s/camera-sim`, `scripts/camera-sim.sh` | The simulated camera: MediaMTX with an ffmpeg test pattern (RTSP), and a small ONVIF responder that raises motion and tamper on a timer |

```bash
az iot ops enable-rsync -n aio-iot-lab-ne -g rg-iot-lab-ne
scripts/camera-sim.sh
kubectl apply -f k8s/camera-sim/media-pvc.yaml     # step 2 needs it
scripts/deploy.sh cameras
```

**A template runs nothing.** After the templates were created there was no connector pod at all. Eight seconds after
the device appeared on the cluster there was one. One pod per device endpoint: the next camera got its own.

**Which simulator.** Microsoft's samples were checked first. `Azure-Samples/explore-iot-operations` has a PTZ client
and a media server, no ONVIF camera. `microsoft/edge-ai` has an `onvif-camera-simulator` (MIT). Unmodified (commit
`b1c77da`), it doesn't work with connector 1.5.1: the connector's first real question is `GetServices`, the simulator
answers "Unknown ONVIF method", and the endpoint stays unhealthy. It also has no pull-point subscription, so it could
not deliver events. Hence the small one here. Its log names every call a client makes and every call it doesn't
support, which shows what the connector needs: `GetDeviceInformation`, `GetServices`, `GetNetworkInterfaces` (without
it discovery stops, while the endpoint still reports Available), `GetProfiles`, `GetStreamUri`, `GetEventProperties`,
`CreatePullPointSubscription` and `PullMessages`.

### What was discovered

From one address, the connector wrote:

- a **discovered asset** (`kubectl get discoveredassets -n azure-iot-operations`, and in Azure): the two event topics the
  camera advertises, plus management actions for the whole ONVIF device and media services;
- a **discovered device**: one media endpoint per profile *and transport* (http, rtsp, tcp, udp). Two profiles made
  eight endpoints with two different addresses.

> **Read the management actions before you import.** The discovered asset offers `SystemReboot`,
> `SetSystemFactoryDefault`, `CreateUsers`, `DeleteUsers`, `SetNetworkInterfaces` and some 80 more. "Import and create
> asset" starts from that list, and whoever can publish to their topics can then use them with the camera login you
> gave the connector. The asset in `cameras.bicep` takes the events and no actions at all.

Two traps:

- **The discovered device never reached Azure.** The cluster object carries `The body field is required` (code
  400000) and the activity log shows `discoveredDevices/write` failing. The same body sent by hand to the same API
  was accepted, so it isn't the content. The discovered *asset* synced normally. Cause not found. The way round is the
  one Learn gives for a different discovery problem (more than 10 endpoints, issue 5382): write the media device by hand.
- **Discovery isn't repeated after it fails.** It runs when the pod starts or the device changes.

## Step 2: events and pictures

| Added | Why |
|---|---|
| Asset `camera-sim-events` | Motion and tamper, each to its own topic `lab/<site>/cameras/<camera>/events/<event>` |
| Device `camera-sim-media`, asset `camera-sim-video` | The RTSP address, and three streams: a snapshot to MQTT every 10 s, a snapshot to disk every minute, 30-second clips to disk |
| `k8s/camera-sim/media-pvc.yaml` | A local volume. Mounting it isn't enough: `localSharedPath` in the template turns it on |
| `scripts/camera-watch.sh` | Shows events with their properties, or saves a snapshot |

```bash
scripts/camera-watch.sh camera-sim 70              # events
scripts/camera-watch.sh camera-sim 40 shot.jpg     # one snapshot
```

An event, as it arrives:

```json
{"data":{"IsMotion":"true"},"eventNotifier":"CellMotionDetector/Motion","name":"motion",
 "source":{"Rule":"lab","VideoAnalyticsConfigurationToken":"vac0","VideoSourceConfigurationToken":"vsc0"}}
```

with the rest in MQTT 5 user properties, in CloudEvents terms: `time`, `source`, `subject`
(`camera-sim-events/Default/motion`), `asset_name`, the full ONVIF `topic`, and `dataschema`, a reference into your
schema registry.

**About the "learned" schema.** The connector registers it for you, but it is an envelope and not a description of
the event: `name` and `eventNotifier` are strings, `source` and `data` are just `object`. Motion and tamper share one
schema. Nothing in it says there is an `IsMotion`, or that the value is the string `"true"` and not a boolean. You
still write the schema you want to store.

Two more things the payload doesn't tell you. There is no timestamp in it (use the `time` property). And ONVIF marks
whether a message is a change or just the current state sent to a new subscriber; the connector doesn't pass that on,
so after a restart the current state arrives again and looks like an event.

Pictures:

- The snapshot on the broker is a plain JPEG, 84 KB for the 1280x720 test pattern.
- Each stream is its own RTSP session, open all the time, even for one snapshot every 10 seconds. Three streams in
  one asset are three sessions to the camera, and cameras accept few.
- A 30-second clip of the test pattern is 5.6 MB.
- On disk, 1.5.1 writes `<root>/<path>/clip_<UTC time>_30s.mkv`. Learn describes device, endpoint, asset and stream
  folders below the path; they weren't there. Give every stream its own path, or two cameras share a folder.
- Local files are deleted after 10 minutes by default, local shared files after 30 days. The template here says 1 hour.
- **Clips include sound** if the camera has a microphone. Nothing in the asset asks for it, and Learn lists no audio
  setting. The connector's log shows an `audio_disable` option; `"audioDisable": true` in the stream configuration was
  accepted and logged as true, and the clip still had an AAC track with sound packets in it (1.5.1, checked with ffprobe
  on a real camera; the simulator has no sound). Turn the microphone off in the camera if you don't want it recorded.

## Step 3: one table, one counter

| Added | Why |
|---|---|
| Container and schema `camera-events` (`infra/cloud-sinks`) | One Delta table for the events of every ONVIF camera |
| Flow `camera-events-to-delta` (`infra/aio/dataflows.bicep`) | `lab/+/cameras/+/events/+`, so a new camera needs no change here. Snapshots are on another topic and can't match |
| Telegraf: the same topics, counted (`k8s/device-metrics/telegraf.yaml`) | An event lasts seconds and Prometheus looks every 30; a counter of starts misses nothing |
| Broker authorization, role `metrics` | May read `lab/<site>/cameras/+/events/+`, not the snapshots |

The flow takes the time, the asset and the ONVIF topic from the message properties
(`$metadata.user_property.time` and so on). Each detector names its value differently (`IsMotion`, `IsTamper`,
`State`), so each has its own nullable column.

**Check**: the simulator raised 18 events in four minutes (16 motion, 2 tamper); the table had 18 rows over the same
window, and the last commit's statistics show the right columns filled.

## Step 4: a panel

`grafana/dashboards/cameras.json`: detections by type per 5 minutes, one camera at a time.

![Detections by type, simulated camera](../grafana/cameras-sim-detections.png)

Ten motions and one tamper per five minutes: the simulator's timer, exactly.

## A real camera

The same three resources with a different address and a login. Nothing about the camera used is in this repository:
no address, no name, no picture.

| Placeholder | Meaning |
|---|---|
| `<camera-ip>` | The camera, on a home network behind a subnet router |
| `<tailnet>` | The private network the lab server joined to reach it |
| `<user-secret>`, `<password-secret>` | Key Vault secrets with the camera login |

**Reaching it.** The lab server is in Azure and the camera is at home, so the server joined a Tailscale network as a
tagged node with a single-use, ephemeral key. The network's policy lets that tag reach the camera on two ports, 554 (RTSP)
and 8000 (ONVIF), and nothing else. It was tested before anything was configured, from the server and from a pod:
the two ports answer; the camera's web ports and other addresses at home don't. Pods reach it with no extra work. An
edge server in the same building needs none of this, only the firewall rule.

**The login.** Synced from Key Vault, referenced by name, never in a manifest:

```bash
az iot ops secretsync secret set -i <instance> -g <group> --secret-sync-name camera-creds \
  --secret-map <user-secret>=username --secret-map <password-secret>=password
```

```bicep
authentication: {
  method: 'UsernamePassword'
  usernamePasswordCredentials: {
    usernameSecretName: 'camera-creds/username'
    passwordSecretName: 'camera-creds/password'
  }
}
```

(The ONVIF and media pages still show `--secret target=... source=...`; extension 2.11.2 refuses it and wants
`--secret-map`.) Use a view-only camera account. Some cameras lock an account after a few failed logins, and the
connector keeps retrying.

### The detections you can't discover

The camera (a Reolink with built-in detection) tells people, vehicles and animals apart by itself. What each layer knows about that:

| Source | Event topics |
|---|---|
| What the connector discovered | `MotionAlarm`, `ImageTooDark/ImagingService` |
| What the camera advertises (`GetEventProperties`) | those, `CellMotionDetector/Motion`, and two about its own configuration |
| What the camera **sends** to a subscriber | `MotionAlarm`, `CellMotionDetector/Motion`, `MyRuleDetector/PeopleDetect`, `VehicleDetect`, `DogCatDetect`, `FaceDetect`, `Visitor`, `Package` |

So the AI detections **do** come out over ONVIF, and neither the camera's own list nor discovery mentions them. Add
them to the asset by hand and the connector delivers them like any other:

```bicep
{ name: 'person',  dataSource: 'MyRuleDetector/PeopleDetect' }
{ name: 'vehicle', dataSource: 'MyRuleDetector/VehicleDetect' }
{ name: 'animal',  dataSource: 'MyRuleDetector/DogCatDetect' }
```

The `dataSource` is the ONVIF topic without its first part (`tns1:RuleEngine/`). A wrong one isn't refused: the asset
reports Available and the event just never comes. To see what your own camera sends, subscribe to it once without a
filter before you write the asset.

Proven end to end: all three arrived with their current state within seconds of subscribing, and an animal detection
turned `true` on the broker, in the table and in the counter. The table, the flow and the counter needed no change for
the second camera.

Outdoors, plain motion is close to noise: 81 motion starts in the first 70 minutes of one night, against that one
animal. The topics nobody advertises are the ones you want.

## What leaves the edge

| Configuration | Leaves the edge |
|---|---|
| Events, as here | Time, camera name, event type, true or false. No picture |
| Discovery | The camera's make, model, serial number, firmware and stream addresses, as Device Registry resources in Azure. This happens as soon as the device exists |
| `snapshot-to-mqtt` | Nothing by itself: the picture stops at the edge broker. Anyone who may subscribe there can see it, and a data flow on that topic would send it on |
| `snapshot-to-fs`, `clip-to-fs` on a local volume | Nothing |
| The same on a cloud ingest volume | Pictures and video, with sound |
| `stream-to-rtsps` | Live video, to wherever you point it |

Files to the cloud need Azure Container Storage enabled by Azure Arc: a second extension with its own certificate and
trust managers, in preview, and no price meter for it was found in the retail price list on 2026-12-12. It was **not**
installed here. The connector side would be one setting, `cloudIngestPath`, next to the `localSharedPath` this lab uses.
