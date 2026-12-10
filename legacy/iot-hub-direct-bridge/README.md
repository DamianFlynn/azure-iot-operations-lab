# Legacy aside: a Mosquitto bridged straight to IoT Hub (session 4, not part of the lab)

The lab's path is **Azure IoT Operations end to end**: devices and the house broker to the edge broker, data flows to the cloud (Event Hubs, Delta on ADLS Gen2, Event Grid MQTT) and back. IoT Hub isn't in it. This folder keeps the session 4 evidence for a short sidebar. Nothing here is deployed by CI or `scripts/deploy.sh`, and the test hub was deleted on 2026-12-10.

## What Microsoft Learn says (read 2026-12-10)

- *Introduction to Azure IoT* (updated 2026-04-15):
  - Azure IoT Operations is "Microsoft's primary recommendation for new edge-connected solutions".
  - IoT Hub is "Microsoft's platform for *connected devices*, enabling cloud-connected IoT solutions at scale … suited for scenarios where devices connect directly to the cloud".
  - Neither is described as deprecated.
- *Use MQTT to communicate with Azure IoT Hub* (updated 2026-11-24): "IoT Hub with the classic connection profile isn't a full-featured MQTT broker … If your solution needs a cloud-hosted MQTT broker, use Azure Event Grid instead."
- *Configure data flow endpoints* (Azure IoT Operations, updated 2026-11-11): the endpoint types are MQTT (the AIO broker and Event Grid), Kafka (Event Hubs), OpenTelemetry, Data Lake, Fabric OneLake, Data Explorer and local storage. **There is no IoT Hub endpoint type.**

## What was tested

| Route | Result |
|---|---|
| AIO data flow → IoT Hub's MQTT front end (`dataflow-to-iothub.bicep`) | **Doesn't connect.** Three separate reasons: the data flow speaks MQTT 5, while IoT Hub's classic profile is 3.1.1 only; there is no username field, and IoT Hub requires `<hub>/<device>/?api-version=…`; and the data flow generates its own client id, which isn't the device id |
| Mosquitto → IoT Hub directly (`mosquitto-iothub-bridge.conf`, `iot-hub.bicep` F1, `setup.sh`) | **Works, with limits.** Messages arrive authenticated by an X.509 thumbprint, and cloud-to-device works on F1. But the whole house is **one device identity**, telemetry topics are fixed (`devices/<id>/messages/events/<property bag>`), and C2D arrives with its property bag in the topic, so it needs translating before a device can use it |

Traps:
- Mosquitto's default bridge will on `$SYS/...` makes IoT Hub close the connection (set `notifications false`).
- A wildcard can't sit inside a topic level.
- Two bridges sharing a remote client id need distinct `local_clientid` values.

Details are in the session 4 lab journal and the repository history.
