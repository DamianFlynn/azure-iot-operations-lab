// Part 6: Azure IoT Operations data flows from the edge broker to the cloud and back (lab session 5).
// Learn, read 2026-12-10: Create a data flow (2026-09-17), Configure data flow endpoints (2026-11-11),
// MQTT endpoints (2026-09-17), destinations and schemas (2026-11-11).
//
// Every endpoint authenticates as the AIO user-assigned identity for cloud connections (id-iot-lab-aio-cloud,
// federated to the aio-dataflow service account by `az iot ops identity assign`): no keys, no secrets.
// Flows (profile `lab-cloud`, one instance: Event Grid as a source does not support shared subscriptions):
//   edge-to-delta       lab/+/+/telemetry -> transform -> ADLS Gen2 container `telemetry`, Delta (always)
//   edge-to-eventhubs   lab/+/+/telemetry -> transform -> event hub `telemetry` (Kafka)          (switch)
//   eventhubs-to-edge   event hub `telemetry` -> lab/edge01/cloud/eventhubs (proof it arrived)    (switch)
//   edge-to-eventgrid   lab/+/+/telemetry -> transform -> Event Grid MQTT, same topic             (switch)
//   eventgrid-to-edge   Event Grid cmd/<site>/<node>/<switch> -> lab/<site>/home/<node>/switch/<switch>/command
//                       (then the part 5 Mosquitto bridge carries it to the device)                 (switch)
// The transform: keep every field, add temperatureF = temperatureC * 9/5 + 32, add sourceTopic from the MQTT
// topic. The cluster must be online to deploy (custom-location preflight).
targetScope = 'resourceGroup'

param aioInstanceName string = 'aio-iot-lab-ne'
param customLocationName string = 'cl-iot-lab-edge01'
param enableEventHubs bool = false
param enableEventGrid bool = false
@description('aio-sr://<namespace>/<schema>:<version> from the cloud-sinks layer output.')
param deltaSchemaRef string = 'aio-sr://iotlabne-sr/lab-telemetry-delta:1'
@description('Delta schema for the solar table (cloud-sinks layer).')
param solarSchemaRef string = 'aio-sr://iotlabne-sr/lab-solar-delta:2'
@description('Schema registry namespace for the house tables (cloud-sinks layer).')
param schemaNamespace string = 'iotlabne-sr'

var suffix = take(uniqueString(resourceGroup().id), 6)
var source = 'lab/+/+/telemetry'
var transform = {
  map: [
    { inputs: ['*'], output: '*' }
    { inputs: ['temperatureC'], output: 'temperatureF', expression: '$1 * 9 / 5 + 32' }
    // A map entry MOVES its input even with the '*' pass-through: without this line temperatureC disappears.
    { inputs: ['temperatureC'], output: 'temperatureC' }
    { inputs: ['$metadata.topic'], output: 'sourceTopic' }
  ]
}

resource instance 'Microsoft.IoTOperations/instances@2026-10-01' existing = {
  name: aioInstanceName
}
resource customLocation 'Microsoft.ExtendedLocation/customLocations@2021-08-31-preview' existing = {
  name: customLocationName
}
resource aioCloud 'Microsoft.ManagedIdentity/userAssignedIdentities@2024-11-30' existing = {
  name: 'id-iot-lab-aio-cloud'
}
resource sa 'Microsoft.Storage/storageAccounts@2025-01-01' existing = {
  name: 'stiotlabsr${suffix}'
}
resource egns 'Microsoft.EventGrid/namespaces@2025-02-15' existing = if (enableEventGrid) {
  name: 'evgns-iotlab-${suffix}'
}

var extendedLocation = {
  name: customLocation.id
  type: 'CustomLocation'
}
var uami = {
  clientId: aioCloud.properties.clientId
  tenantId: tenant().tenantId
}

resource profile 'Microsoft.IoTOperations/instances/dataflowProfiles@2026-10-01' = {
  parent: instance
  name: 'lab-cloud'
  extendedLocation: extendedLocation
  properties: {
    instanceCount: 1
  }
}

// ---------- endpoints ----------
resource adls 'Microsoft.IoTOperations/instances/dataflowEndpoints@2026-10-01' = {
  parent: instance
  name: 'adls-delta'
  extendedLocation: extendedLocation
  properties: {
    endpointType: 'DataLakeStorage'
    dataLakeStorageSettings: {
      host: 'https://${sa.name}.blob.${environment().suffixes.storage}'
      authentication: {
        method: 'UserAssignedManagedIdentity'
        userAssignedManagedIdentitySettings: uami
      }
      batching: {
        latencySeconds: 15
        maxMessages: 1000
      }
    }
  }
}

resource ehEndpoint 'Microsoft.IoTOperations/instances/dataflowEndpoints@2026-10-01' = if (enableEventHubs) {
  parent: instance
  name: 'eventhubs'
  extendedLocation: extendedLocation
  properties: {
    endpointType: 'Kafka'
    kafkaSettings: {
      host: 'evhns-iotlab-${suffix}.servicebus.windows.net:9093'
      authentication: {
        method: 'UserAssignedManagedIdentity'
        userAssignedManagedIdentitySettings: union(uami, {
          scope: 'https://evhns-iotlab-${suffix}.servicebus.windows.net/.default'
        })
      }
      tls: {
        mode: 'Enabled'
      }
      consumerGroupId: 'aio-lab'
    }
  }
}

resource egEndpoint 'Microsoft.IoTOperations/instances/dataflowEndpoints@2026-10-01' = if (enableEventGrid) {
  parent: instance
  name: 'eventgrid'
  extendedLocation: extendedLocation
  properties: {
    endpointType: 'Mqtt'
    mqttSettings: {
      host: '${egns!.properties.topicSpacesConfiguration.hostname}:8883'
      authentication: {
        method: 'UserAssignedManagedIdentity'
        userAssignedManagedIdentitySettings: uami
      }
      tls: {
        mode: 'Enabled'
      }
      clientIdPrefix: 'aio-lab'
    }
  }
}

// ---------- flows ----------
resource toDelta 'Microsoft.IoTOperations/instances/dataflowProfiles/dataflows@2026-10-01' = {
  parent: profile
  name: 'edge-to-delta'
  extendedLocation: extendedLocation
  properties: {
    mode: 'Enabled'
    operations: [
      { operationType: 'Source', sourceSettings: { endpointRef: 'default', dataSources: [source] } }
      {
        operationType: 'BuiltInTransformation'
        builtInTransformationSettings: union(transform, {
          serializationFormat: 'Delta'
          schemaRef: deltaSchemaRef
        })
      }
      { operationType: 'Destination', destinationSettings: { endpointRef: adls.name, dataDestination: 'telemetry' } }
    ]
  }
}

// Part 8: solar telemetry from Node-RED (SIMULATED Sungrow logger) -> Delta table in container `solar`.
// Transform: keep every field, add current_power_kw (W / 1000), add sourceTopic. Remember a map entry MOVES its
// input, so current_power_w is mapped to itself as well.
resource solarToDelta 'Microsoft.IoTOperations/instances/dataflowProfiles/dataflows@2026-10-01' = {
  parent: profile
  name: 'solar-to-delta'
  extendedLocation: extendedLocation
  properties: {
    mode: 'Enabled'
    operations: [
      { operationType: 'Source', sourceSettings: { endpointRef: 'default', dataSources: ['lab/+/solar/+/telemetry'] } }
      {
        operationType: 'BuiltInTransformation'
        builtInTransformationSettings: {
          map: [
            { inputs: ['*'], output: '*' }
            { inputs: ['current_power_w'], output: 'current_power_kw', expression: '$1 / 1000.0' } // 1000.0: an integer W would divide as an integer
            { inputs: ['current_power_w'], output: 'current_power_w' }
            { inputs: ['$metadata.topic'], output: 'sourceTopic' }
          ]
          serializationFormat: 'Delta'
          schemaRef: solarSchemaRef
        }
      }
      { operationType: 'Destination', destinationSettings: { endpointRef: adls.name, dataDestination: 'solar' } }
    ]
  }
}

resource toEventHubs 'Microsoft.IoTOperations/instances/dataflowProfiles/dataflows@2026-10-01' = if (enableEventHubs) {
  parent: profile
  name: 'edge-to-eventhubs'
  extendedLocation: extendedLocation
  properties: {
    mode: 'Enabled'
    operations: [
      { operationType: 'Source', sourceSettings: { endpointRef: 'default', dataSources: [source] } }
      { operationType: 'BuiltInTransformation', builtInTransformationSettings: transform }
      { operationType: 'Destination', destinationSettings: { endpointRef: ehEndpoint.name, dataDestination: 'telemetry' } }
    ]
  }
}

resource fromEventHubs 'Microsoft.IoTOperations/instances/dataflowProfiles/dataflows@2026-10-01' = if (enableEventHubs) {
  parent: profile
  name: 'eventhubs-to-edge'
  extendedLocation: extendedLocation
  properties: {
    mode: 'Enabled'
    operations: [
      { operationType: 'Source', sourceSettings: { endpointRef: ehEndpoint.name, dataSources: ['telemetry'] } }
      { operationType: 'Destination', destinationSettings: { endpointRef: 'default', dataDestination: 'lab/edge01/cloud/eventhubs' } }
    ]
  }
}

resource toEventGrid 'Microsoft.IoTOperations/instances/dataflowProfiles/dataflows@2026-10-01' = if (enableEventGrid) {
  parent: profile
  name: 'edge-to-eventgrid'
  extendedLocation: extendedLocation
  properties: {
    mode: 'Enabled'
    operations: [
      { operationType: 'Source', sourceSettings: { endpointRef: 'default', dataSources: [source] } }
      { operationType: 'BuiltInTransformation', builtInTransformationSettings: transform }
      { operationType: 'Destination', destinationSettings: { endpointRef: egEndpoint.name, dataDestination: '\${inputTopic}' } }
    ]
  }
}

resource fromEventGrid 'Microsoft.IoTOperations/instances/dataflowProfiles/dataflows@2026-10-01' = if (enableEventGrid) {
  parent: profile
  name: 'eventgrid-to-edge'
  extendedLocation: extendedLocation
  properties: {
    mode: 'Enabled'
    operations: [
      { operationType: 'Source', sourceSettings: { endpointRef: egEndpoint.name, dataSources: ['cmd/+/+/+'] } }
      {
        operationType: 'Destination'
        destinationSettings: {
          endpointRef: 'default'
          dataDestination: 'lab/\${inputTopic.2}/home/\${inputTopic.3}/switch/\${inputTopic.4}/command'
        }
      }
    ]
  }
}

// Session 7a: enrichment from a state store dataset (Learn "Enrich data by using data flows", 2026-11-11).
// The dataset is JSON lines under the state store key `lab_sites` (loaded by scripts/dataflow-enrich.sh
// with tools/mqtt5_probe.py statestore-set). Each solar reading is matched on site_id == site and gains the site's
// name, time zone and installed capacity, plus capacity_factor = kW / kWp. Edge only: the result goes back to the
// local broker, so this proof needs no cloud sink and no schema.
resource solarEnriched 'Microsoft.IoTOperations/instances/dataflowProfiles/dataflows@2026-10-01' = {
  parent: profile
  name: 'solar-enriched'
  extendedLocation: extendedLocation
  properties: {
    mode: 'Enabled'
    operations: [
      { operationType: 'Source', sourceSettings: { endpointRef: 'default', dataSources: ['lab/+/solar/+/telemetry'] } }
      {
        operationType: 'BuiltInTransformation'
        builtInTransformationSettings: {
          datasets: [
            {
              // Learn's `<key> as <alias>` form did not work on 1.5.45: the watcher registered the alias as the key
              // ("Context-Dataset 'sites' with key 'sites'") and nothing was enriched. A plain key works.
              key: 'lab_sites'
              inputs: ['$source.site_id', '$context.site']
              expression: '$1 == $2'
            }
          ]
          map: [
            { inputs: ['*'], output: '*' }
            { inputs: ['$context(lab_sites).name'], output: 'site_name' }
            { inputs: ['$context(lab_sites).timezone'], output: 'site_timezone' }
            { inputs: ['$context(lab_sites).capacity_kwp'], output: 'capacity_kwp' }
            { inputs: ['current_power_w', '$context(lab_sites).capacity_kwp'], output: 'capacity_factor', expression: '$1 / 1000.0 / $2' }
            { inputs: ['current_power_w'], output: 'current_power_w' } // a map entry MOVES its input
          ]
        }
      }
      { operationType: 'Destination', destinationSettings: { endpointRef: 'default', dataDestination: 'lab/edge01/solar/sungrow-sim/enriched' } }
    ]
  }
}

// --- Parts 9 and 10: the replayed house, Zigbee2MQTT's schema taken AS IT IS (docs/house.md) ---
// Every type reads the same topic, lab/<site>/house/zigbee2mqtt/<friendly name>, looks the device up in the dataset
// lab_z2m_devices (built from the retained bridge/devices by scripts/house-dataset.sh: IEEE address, friendly
// name, model, vendor, type from `exposes`) and keeps only its own type. A new type = one entry in zigbeeFlows.
// Identity: deviceId = IEEE address (survives a rename), label = friendly name. To key on the friendly name
// instead, match '$source.device.friendlyName == $context.label' in the dataset below.
var zigbeeCommonMap = [
  { inputs: ['last_seen'], output: 'ts' }
  { inputs: ['$metadata.topic'], output: 'site', expression: 'str::substring($1, 4, 10)' } // lab/<6-char site>/...
  { inputs: ['device.ieeeAddr'], output: 'deviceId' }
  { inputs: ['device.friendlyName'], output: 'label' }
  { inputs: ['$context(lab_z2m_devices).model'], output: 'model' }
  { inputs: ['$context(lab_z2m_devices).vendor'], output: 'vendor' }
  { inputs: ['$context(lab_z2m_devices).deviceClass'], output: 'deviceClass' }
  { inputs: ['$metadata.topic'], output: 'sourceTopic' }
]
var zigbeeDataset = [
  {
    key: 'lab_z2m_devices'
    inputs: ['$source.device.ieeeAddr', '$context.ieee']
    expression: '$1 == $2'
  }
]
var zigbeeSource = 'lab/+/house/zigbee2mqtt/+'
// Step 3: the same topics after Node-RED's change-only filter (nodered/, tab "House: change-only"): a message is
// republished there only when one of its type's mapped values changed.
var zigbeeEdgeSource = 'lab/+/house-edge/zigbee2mqtt/+'
var zigbeeFlows = [
  {
    // Step 1: temperature and humidity sensors, the simplest payload. (Step 3: reads the change-only stream.)
    cls: 'climate'
    table: 'zigbee-climate'
    source: zigbeeEdgeSource
    drop: '$1 != "climate"'
    fields: ['temperature', 'humidity', 'battery', 'linkquality']
    version: '2' // step 5: schema v2 adds linkquality
    // ...in a new table: the Delta destination doesn't add a column to an existing table (writes to it stopped).
    container: 'house-zigbee-climate-v2'
  }
  {
    // Step 2: lights. color_mode is sent but not declared in exposes; kept, it says which of brightness/color_temp means something.
    cls: 'light'
    table: 'zigbee-light'
    source: zigbeeEdgeSource // step 3: change-only
    drop: '$1 != "light"'
    fields: ['state', 'brightness', 'color_temp', 'color_mode']
  }
  {
    // Step 3: plugs report every 10 s and voltage moves on almost every report, so change-only would keep nearly
    // all of them. Downsample instead, here in the flow: keep the report whose last_seen second is 00-09, one a
    // minute per plug, from the raw stream.
    cls: 'plug'
    table: 'zigbee-plug'
    source: zigbeeSource
    drop: '$1 != "plug" || str::substring($2, 17, 18) != "0"'
    fields: ['state', 'power', 'current', 'voltage', 'energy_today', 'total_energy']
  }
  {
    // Step 4: radiator valves, change-only (Home Assistant's room-temperature writes echo back: 75 % repeat).
    cls: 'trv'
    table: 'zigbee-trv'
    source: zigbeeEdgeSource
    drop: '$1 != "trv"'
    fields: ['local_temperature', 'occupied_heating_setpoint', 'running_state', 'system_mode', 'heating_valve_position'
             'external_temperature_input', 'battery']
  }
]
resource houseZigbee 'Microsoft.IoTOperations/instances/dataflowProfiles/dataflows@2026-10-01' = [for z in zigbeeFlows: {
  parent: profile
  name: 'house-${z.table}'
  extendedLocation: extendedLocation
  properties: {
    mode: 'Enabled'
    operations: [
      { operationType: 'Source', sourceSettings: { endpointRef: 'default', dataSources: [z.source] } }
      {
        operationType: 'BuiltInTransformation'
        builtInTransformationSettings: {
          datasets: zigbeeDataset
          filter: [
            { inputs: ['$context(lab_z2m_devices).deviceClass', 'last_seen'], expression: z.drop }
          ]
          map: concat(zigbeeCommonMap, map(z.fields, k => { inputs: [k], output: k }))
          serializationFormat: 'Delta'
          schemaRef: 'aio-sr://${schemaNamespace}/lab-house-${z.table}-delta:${z.?version ?? '1'}'
        }
      }
      { operationType: 'Destination', destinationSettings: { endpointRef: adls.name, dataDestination: z.?container ?? 'house-${z.table}' } }
    ]
  }
}]
// Everything no flow above takes (a type nobody prepared for, or a device not in the dataset): one row per message
// with the common columns, so a new device type is visible in a table. Its filter follows zigbeeFlows by itself.
resource houseUnhandled 'Microsoft.IoTOperations/instances/dataflowProfiles/dataflows@2026-10-01' = {
  parent: profile
  name: 'house-zigbee-unhandled'
  extendedLocation: extendedLocation
  properties: {
    mode: 'Enabled'
    operations: [
      { operationType: 'Source', sourceSettings: { endpointRef: 'default', dataSources: [zigbeeSource] } }
      {
        operationType: 'BuiltInTransformation'
        builtInTransformationSettings: {
          datasets: zigbeeDataset
          filter: [
            {
              inputs: ['$context(lab_z2m_devices).deviceClass']
              expression: join(map(zigbeeFlows, z => '$1 == "${z.cls}"'), ' || ')
            }
          ]
          map: zigbeeCommonMap
          serializationFormat: 'Delta'
          schemaRef: 'aio-sr://${schemaNamespace}/lab-house-zigbee-unhandled-delta:1'
        }
      }
      { operationType: 'Destination', destinationSettings: { endpointRef: adls.name, dataDestination: 'house-zigbee-unhandled' } }
    ]
  }
}

// --- Step 5: two MESSAGE types (not device types): availability and bridge events, each with its own schema ---
// Availability carries no device block and no timestamp: the label comes from the topic (fixed-length prefix
// lab/<6-char site>/house/zigbee2mqtt/ = 29 characters, suffix /availability = 13).
resource houseAvailability 'Microsoft.IoTOperations/instances/dataflowProfiles/dataflows@2026-10-01' = {
  parent: profile
  name: 'house-zigbee-availability'
  extendedLocation: extendedLocation
  properties: {
    mode: 'Enabled'
    operations: [
      { operationType: 'Source', sourceSettings: { endpointRef: 'default', dataSources: ['lab/+/house/zigbee2mqtt/+/availability'] } }
      {
        operationType: 'BuiltInTransformation'
        builtInTransformationSettings: {
          map: [
            { inputs: ['$metadata.topic'], output: 'site', expression: 'str::substring($1, 4, 10)' }
            { inputs: ['$metadata.topic'], output: 'label', expression: 'str::substring($1, 29, len($1) - 13)' }
            { inputs: ['state'], output: 'state' }
            { inputs: ['$metadata.topic'], output: 'sourceTopic' }
          ]
          serializationFormat: 'Delta'
          schemaRef: 'aio-sr://${schemaNamespace}/lab-house-zigbee-availability-delta:1'
        }
      }
      { operationType: 'Destination', destinationSettings: { endpointRef: adls.name, dataDestination: 'house-zigbee-availability' } }
    ]
  }
}
resource houseBridgeEvent 'Microsoft.IoTOperations/instances/dataflowProfiles/dataflows@2026-10-01' = {
  parent: profile
  name: 'house-zigbee-bridge-event'
  extendedLocation: extendedLocation
  properties: {
    mode: 'Enabled'
    operations: [
      { operationType: 'Source', sourceSettings: { endpointRef: 'default', dataSources: ['lab/+/house/zigbee2mqtt/bridge/event'] } }
      {
        operationType: 'BuiltInTransformation'
        builtInTransformationSettings: {
          map: [
            { inputs: ['$metadata.topic'], output: 'site', expression: 'str::substring($1, 4, 10)' }
            { inputs: ['type'], output: 'eventType' }
            { inputs: ['data.ieee_address'], output: 'deviceId' }
            { inputs: ['data.friendly_name'], output: 'label' }
            { inputs: ['$metadata.topic'], output: 'sourceTopic' }
          ]
          serializationFormat: 'Delta'
          schemaRef: 'aio-sr://${schemaNamespace}/lab-house-zigbee-bridge-event-delta:1'
        }
      }
      { operationType: 'Destination', destinationSettings: { endpointRef: adls.name, dataDestination: 'house-zigbee-bridge-event' } }
    ]
  }
}

// --- Step 6: C-Bus (cbus2-mqtt) ---
// Its raw shape is two plain-text topics per group (state ON/OFF, brightness 0-100) re-sent by an hourly poll. Node-RED
// (tab "House: change-only") keeps real changes and every trigger event as one record with every field present, on
// lab/<site>/house-edge/cbus/record/<group>, so this flow is a plain copy: nothing here can fail on an absent field.
var cbusFields = ['ts', 'site', 'deviceId', 'kind', 'network', 'application', 'group', 'state', 'brightnessPct', 'unitType'
                  'eventType', 'triggerUnit']
resource houseCbus 'Microsoft.IoTOperations/instances/dataflowProfiles/dataflows@2026-10-01' = {
  parent: profile
  name: 'house-cbus'
  extendedLocation: extendedLocation
  properties: {
    mode: 'Enabled'
    operations: [
      { operationType: 'Source', sourceSettings: { endpointRef: 'default', dataSources: ['lab/+/house-edge/cbus/record/+'] } }
      {
        operationType: 'BuiltInTransformation'
        builtInTransformationSettings: {
          map: concat(map(cbusFields, k => { inputs: [k], output: k }), [{ inputs: ['$metadata.topic'], output: 'sourceTopic' }])
          serializationFormat: 'Delta'
          schemaRef: 'aio-sr://${schemaNamespace}/lab-house-cbus-delta:1'
        }
      }
      { operationType: 'Destination', destinationSettings: { endpointRef: adls.name, dataDestination: 'house-cbus' } }
    ]
  }
}

// --- Step 4: cloud to device (switch: Event Grid) ---
// cmd/<site>/zigbee2mqtt/<device>/set {json} -> lab/<site>/house/zigbee2mqtt/<device>/set -> the bridge (IN) ->
// zigbee2mqtt/<device>/set on the house broker. The flow is the edge's gate on what the cloud may say: it DROPS a
// command with a value outside the registered command schema (lab-house-zigbee-set-command) and copies only the
// known keys (anything else in the payload is not passed on).
resource eventGridToZigbee 'Microsoft.IoTOperations/instances/dataflowProfiles/dataflows@2026-10-01' = if (enableEventGrid) {
  parent: profile
  name: 'eventgrid-to-zigbee'
  extendedLocation: extendedLocation
  properties: {
    mode: 'Enabled'
    operations: [
      { operationType: 'Source', sourceSettings: { endpointRef: egEndpoint.name, dataSources: ['cmd/+/zigbee2mqtt/+/set'] } }
      {
        operationType: 'BuiltInTransformation'
        builtInTransformationSettings: {
          // Allow-list the keys: only these are copied, anything else in the command is not passed on. RANGES can't be
          // checked here: in a built-in data flow any expression (filter or map, with &&, if(), or one rule per field)
          // fails on a message that lacks one of its inputs ("Expected a Value::Number or a Value::String, but got
          // Empty") and the command is dropped, so optional fields can only be copied. Range checks: the device side
          // (Zigbee2MQTT rejects an invalid /set; the lab's simulated responder does the same), or a data flow GRAPH,
          // where `field ?? default` handles absent fields.
          map: [
            { inputs: ['state'], output: 'state' }
            { inputs: ['brightness'], output: 'brightness' }
            { inputs: ['color_temp'], output: 'color_temp' }
            { inputs: ['transition'], output: 'transition' }
            { inputs: ['occupied_heating_setpoint'], output: 'occupied_heating_setpoint' }
          ]
        }
      }
      {
        operationType: 'Destination'
        destinationSettings: { endpointRef: 'default', dataDestination: 'lab/\${inputTopic.2}/house/zigbee2mqtt/\${inputTopic.4}/set' }
      }
    ]
  }
}
// Step 6: C-Bus group commands. cbus2-mqtt takes plain text (ON|OFF, a level 0-100), not JSON, so there's nothing for
// a map to allow-list: the gate is the topic shape (two shapes, here, in the AIO authorization and in the bridge),
// and cbus2-mqtt ignores anything else. cmd/<site>/cbus/<group>/set and cmd/<site>/cbus/<group>/brightness/set.
resource eventGridToCbus 'Microsoft.IoTOperations/instances/dataflowProfiles/dataflows@2026-10-01' = if (enableEventGrid) {
  parent: profile
  name: 'eventgrid-to-cbus'
  extendedLocation: extendedLocation
  properties: {
    mode: 'Enabled'
    operations: [
      { operationType: 'Source', sourceSettings: { endpointRef: egEndpoint.name, dataSources: ['cmd/+/cbus/+/set'] } }
      {
        operationType: 'Destination'
        destinationSettings: { endpointRef: 'default', dataDestination: 'lab/\${inputTopic.2}/house/cbus/light/cbus2-mqtt/\${inputTopic.4}/set' }
      }
    ]
  }
}
resource eventGridToCbusLevel 'Microsoft.IoTOperations/instances/dataflowProfiles/dataflows@2026-10-01' = if (enableEventGrid) {
  parent: profile
  name: 'eventgrid-to-cbus-level'
  extendedLocation: extendedLocation
  properties: {
    mode: 'Enabled'
    operations: [
      { operationType: 'Source', sourceSettings: { endpointRef: egEndpoint.name, dataSources: ['cmd/+/cbus/+/brightness/set'] } }
      {
        operationType: 'Destination'
        destinationSettings: { endpointRef: 'default', dataDestination: 'lab/\${inputTopic.2}/house/cbus/light/cbus2-mqtt/\${inputTopic.4}/brightness/set' }
      }
    ]
  }
}

// --- Akri cameras: the events of every ONVIF camera -> one Delta table ---
// The time, the asset and the ONVIF topic are not in the payload: the connector puts them in the message's user
// properties (CloudEvents names). Snapshots are on another topic (.../snapshot) and never match this flow.
resource cameraEventsToDelta 'Microsoft.IoTOperations/instances/dataflowProfiles/dataflows@2026-10-01' = {
  parent: profile
  name: 'camera-events-to-delta'
  extendedLocation: extendedLocation
  properties: {
    mode: 'Enabled'
    operations: [
      { operationType: 'Source', sourceSettings: { endpointRef: 'default', dataSources: ['lab/+/cameras/+/events/+'] } }
      {
        operationType: 'BuiltInTransformation'
        builtInTransformationSettings: {
          map: [
            { inputs: ['$metadata.user_property.time'], output: 'ts' }
            { inputs: ['$metadata.topic'], output: 'site', expression: 'str::substring($1, 4, 10)' }
            { inputs: ['$metadata.user_property.asset_name'], output: 'asset' }
            { inputs: ['name'], output: 'event' }
            { inputs: ['$metadata.user_property.topic'], output: 'onvifTopic' }
            { inputs: ['data.IsMotion'], output: 'isMotion' }
            { inputs: ['data.IsTamper'], output: 'isTamper' }
            { inputs: ['data.State'], output: 'state' }
            { inputs: ['source.Rule'], output: 'rule' }
            { inputs: ['$metadata.topic'], output: 'sourceTopic' }
          ]
          serializationFormat: 'Delta'
          schemaRef: 'aio-sr://${schemaNamespace}/lab-camera-events-delta:1'
        }
      }
      { operationType: 'Destination', destinationSettings: { endpointRef: adls.name, dataDestination: 'camera-events' } }
    ]
  }
}
