// Part 5/8: Azure IoT Operations data flows from the edge broker to the cloud and back (lab session 5).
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
