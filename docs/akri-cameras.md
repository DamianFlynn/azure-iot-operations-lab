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

