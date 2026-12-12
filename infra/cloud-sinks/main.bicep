// Part 6: the cloud ends of the Azure IoT Operations data flows (lab session 5).
// Free or near-free parts are always on; the paid ones sit behind switches that default to OFF, so CI (which
// deploys with defaults) never creates them. Turn them on for a test session, then off + scripts/sinks-off.sh.
//  - always: container `telemetry` (Delta tables) in the existing ADLS Gen2 account (the schema-registry account,
//    hierarchical namespace on), the Delta output schema in the schema registry, Storage Blob Data Contributor
//    on that container for the AIO cloud-connection identity, Storage Blob Data Reader for the operator;
//  - deployEventHubs: Event Hubs Standard, 1 TU (EUR 0.0273/h), event hub `telemetry`, local auth off,
//    Data Sender + Receiver for the AIO identity (AVM event-hub/namespace);
//  - deployEventGrid: Event Grid namespace with the MQTT broker (EUR 0.0365/h per TU), topic space `lab`
//    (lab/#, cmd/#), TopicSpaces Publisher + Subscriber for the AIO identity, and an optional X.509 test client
//    (AVM event-grid/namespace).
targetScope = 'resourceGroup'

param location string = resourceGroup().location
param expires string = '2027-03-12'
param deployEventHubs bool = false
param deployEventGrid bool = false
@description('Object id of the person who reads the Delta table and tests the brokers.')
param operatorPrincipalId string
@description('SHA-256 thumbprint of the X.509 test client for the Event Grid broker (empty = no client).')
param eventGridProbeThumbprint string = ''
param schemaRegistryName string = 'sr-iot-lab-ne'

var tags = {
  purpose: 'blog-lab'
  series: 'azure-iot-operations'
  expires: expires
  owner: 'damian'
  'managed-by': 'bicep'
}
var suffix = take(uniqueString(resourceGroup().id), 6)
var roles = {
  blobDataContributor: 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'
  blobDataReader: '2a2b9908-6ea1-4ae2-8e65-a410df84e7d1'
  ehDataSender: '2b629674-e913-4c01-ae53-ef4638d8f975'
  ehDataReceiver: 'a638d3c7-ab3a-418d-83e6-5f17a39d4fde'
  egPublisher: 'a12b0b94-b317-4dcd-84a8-502ce99884c6'
  egSubscriber: '4b0f2fd7-60b4-4eca-896f-4435034f8bf5'
}

resource aioCloud 'Microsoft.ManagedIdentity/userAssignedIdentities@2024-11-30' existing = {
  name: 'id-iot-lab-aio-cloud'
}

// --- ADLS Gen2 + Delta (always on: pennies) ---
resource sa 'Microsoft.Storage/storageAccounts@2025-01-01' existing = {
  name: 'stiotlabsr${suffix}'
}
resource blobSvc 'Microsoft.Storage/storageAccounts/blobServices@2025-01-01' existing = {
  parent: sa
  name: 'default'
}
resource telemetry 'Microsoft.Storage/storageAccounts/blobServices/containers@2025-01-01' = {
  parent: blobSvc
  name: 'telemetry'
  properties: {
    publicAccess: 'None'
  }
}
module aioWritesTelemetry 'br/public:avm/ptn/authorization/resource-role-assignment:0.1.2' = {
  name: 'sinks-aio-blob'
  params: {
    name: guid(telemetry.id, 'aio-cloud', roles.blobDataContributor)
    resourceId: telemetry.id
    principalId: aioCloud.properties.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: roles.blobDataContributor
    enableTelemetry: false
  }
}
module operatorReadsTelemetry 'br/public:avm/ptn/authorization/resource-role-assignment:0.1.2' = {
  name: 'sinks-operator-blob'
  params: {
    name: guid(telemetry.id, operatorPrincipalId, roles.blobDataReader)
    resourceId: telemetry.id
    principalId: operatorPrincipalId
    principalType: 'User'
    roleDefinitionId: roles.blobDataReader
    enableTelemetry: false
  }
}

// The Delta output schema: it describes the message AFTER the transform (Learn: field names and types must
// match what the transforms produce). Every field nullable: a non-nullable field a mapping doesn't fill drops
// the whole batch.
resource sr 'Microsoft.DeviceRegistry/schemaRegistries@2025-10-01' existing = {
  name: schemaRegistryName
}
resource telemetrySchema 'Microsoft.DeviceRegistry/schemaRegistries/schemas@2025-10-01' = {
  parent: sr
  name: 'lab-telemetry-delta'
  properties: {
    displayName: 'Lab device telemetry (Delta)'
    description: 'Device telemetry after the edge transform: Fahrenheit added, source topic kept.'
    format: 'Delta/1.0'
    schemaType: 'MessageSchema'
  }
}
resource telemetrySchemaV1 'Microsoft.DeviceRegistry/schemaRegistries/schemas/schemaVersions@2025-10-01' = {
  parent: telemetrySchema
  name: '1'
  properties: {
    description: 'v1'
    schemaContent: string({
      '$schema': 'Delta/1.0'
      type: 'object'
      properties: {
        type: 'struct'
        fields: [
          { name: 'deviceId', type: 'string', nullable: true, metadata: {} }
          { name: 'temperatureC', type: 'double', nullable: true, metadata: {} }
          { name: 'temperatureF', type: 'double', nullable: true, metadata: {} }
          { name: 'humidity', type: 'double', nullable: true, metadata: {} }
          { name: 'sourceTopic', type: 'string', nullable: true, metadata: {} }
        ]
      }
    })
  }
}

// --- Part 8: solar telemetry (SIMULATED Sungrow logger via Node-RED) as a second Delta table (always on: pennies) ---
resource solar 'Microsoft.Storage/storageAccounts/blobServices/containers@2025-01-01' = {
  parent: blobSvc
  name: 'solar'
  properties: {
    publicAccess: 'None'
  }
}
module aioWritesSolar 'br/public:avm/ptn/authorization/resource-role-assignment:0.1.2' = {
  name: 'sinks-aio-blob-solar'
  params: {
    name: guid(solar.id, 'aio-cloud', roles.blobDataContributor)
    resourceId: solar.id
    principalId: aioCloud.properties.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: roles.blobDataContributor
    enableTelemetry: false
  }
}
module operatorReadsSolar 'br/public:avm/ptn/authorization/resource-role-assignment:0.1.2' = {
  name: 'sinks-operator-blob-solar'
  params: {
    name: guid(solar.id, operatorPrincipalId, roles.blobDataReader)
    resourceId: solar.id
    principalId: operatorPrincipalId
    principalType: 'User'
    roleDefinitionId: roles.blobDataReader
    enableTelemetry: false
  }
}
resource solarSchema 'Microsoft.DeviceRegistry/schemaRegistries/schemas@2025-10-01' = {
  parent: sr
  name: 'lab-solar-delta'
  properties: {
    displayName: 'Lab solar telemetry (Delta)'
    description: 'Sungrow logger telemetry (SIMULATED in the lab) after the edge transform: kW added, source topic kept.'
    format: 'Delta/1.0'
    schemaType: 'MessageSchema'
  }
}
var solarFields = [
  { name: 'timestamp', type: 'string', nullable: true, metadata: {} }
  { name: 'site_id', type: 'string', nullable: true, metadata: {} }
  { name: 'inverter_id', type: 'string', nullable: true, metadata: {} }
  { name: 'source', type: 'string', nullable: true, metadata: {} }
  { name: 'current_power_w', type: 'double', nullable: true, metadata: {} }
  { name: 'current_power_kw', type: 'double', nullable: true, metadata: {} }
  { name: 'apparent_power_va', type: 'double', nullable: true, metadata: {} }
  { name: 'daily_generation_kwh', type: 'double', nullable: true, metadata: {} }
  { name: 'daily_export_kwh', type: 'double', nullable: true, metadata: {} }
  { name: 'monthly_generation_kwh', type: 'double', nullable: true, metadata: {} }
  { name: 'annual_generation_kwh', type: 'double', nullable: true, metadata: {} }
  { name: 'lifetime_generation_kwh', type: 'double', nullable: true, metadata: {} }
  { name: 'total_export_kwh', type: 'double', nullable: true, metadata: {} }
  { name: 'device_type_code', type: 'double', nullable: true, metadata: {} }
  { name: 'protocol_version', type: 'double', nullable: true, metadata: {} }
  { name: 'sourceTopic', type: 'string', nullable: true, metadata: {} }
]
// v2 adds changed_count (how many metrics moved past their threshold in this publish). v1 lacked it, so the `*` map
// carried a field the Delta writer could not place and every record was refused ("it does not exist by the schema").
var solarFieldsV2 = concat(solarFields, [
  { name: 'changed_count', type: 'double', nullable: true, metadata: {} }
])
resource solarSchemaV1 'Microsoft.DeviceRegistry/schemaRegistries/schemas/schemaVersions@2025-10-01' = {
  parent: solarSchema
  name: '1'
  properties: {
    description: 'v1'
    schemaContent: string({
      '$schema': 'Delta/1.0'
      type: 'object'
      properties: {
        type: 'struct'
        fields: solarFields
      }
    })
  }
}

// --- Event Hubs (switch) ---
module eh 'br/public:avm/res/event-hub/namespace:0.15.3' = if (deployEventHubs) {
  name: 'sinks-eventhubs'
  params: {
    name: 'evhns-iotlab-${suffix}'
    location: location
    tags: tags
    enableTelemetry: false
    skuName: 'Standard'
    skuCapacity: 1
    zoneRedundant: false
    kafkaEnabled: true
    disableLocalAuth: true
    publicNetworkAccess: 'Enabled'
    minimumTlsVersion: '1.2'
    authorizationRules: []
    eventhubs: [
      {
        name: 'telemetry'
        partitionCount: 1
        messageRetentionInDays: 1
        authorizationRules: [] // the module otherwise adds a SAS rule; local auth is off anyway
      }
      {
        // Automations (docs/automations.md): sensor readings and device state for the rules evaluated in an Azure Function
        name: 'rules'
        partitionCount: 1 // one partition = the readings stay in order
        messageRetentionInDays: 1
        authorizationRules: []
        consumergroups: [{ name: 'rules' }]
      }
    ]
    roleAssignments: [
      { principalId: aioCloud.properties.principalId, principalType: 'ServicePrincipal', roleDefinitionIdOrName: roles.ehDataSender }
      { principalId: aioCloud.properties.principalId, principalType: 'ServicePrincipal', roleDefinitionIdOrName: roles.ehDataReceiver }
    ]
  }
}

// --- Event Grid namespace with the MQTT broker (switch) ---
module eg 'br/public:avm/res/event-grid/namespace:0.8.0' = if (deployEventGrid) {
  name: 'sinks-eventgrid'
  params: {
    name: 'evgns-iotlab-${suffix}'
    location: location
    tags: tags
    enableTelemetry: false
    // northeurope has zones: Event Grid refuses a namespace with IsZoneRedundant false there (InvalidRequest).
    isZoneRedundant: true
    publicNetworkAccess: 'Enabled'
    topicSpacesState: 'Enabled'
    // Learn: at least 3 sessions per authentication name so data flows can scale and reconnect.
    maximumClientSessionsPerAuthenticationName: 3
    topicSpaces: [
      {
        name: 'lab'
        topicTemplates: ['lab/#', 'cmd/#']
      }
    ]
    clients: empty(eventGridProbeThumbprint) ? [] : [
      {
        name: 'operator-probe'
        authenticationName: 'operator-probe'
        clientCertificateAuthenticationValidationSchema: 'ThumbprintMatch'
        clientCertificateAuthenticationAllowedThumbprints: [eventGridProbeThumbprint]
        state: 'Enabled'
      }
    ]
    permissionBindings: empty(eventGridProbeThumbprint) ? [] : [
      { name: 'all-publish', clientGroupName: '$all', topicSpaceName: 'lab', permission: 'Publisher' }
      { name: 'all-subscribe', clientGroupName: '$all', topicSpaceName: 'lab', permission: 'Subscriber' }
    ]
    roleAssignments: [
      { principalId: aioCloud.properties.principalId, principalType: 'ServicePrincipal', roleDefinitionIdOrName: roles.egPublisher }
      { principalId: aioCloud.properties.principalId, principalType: 'ServicePrincipal', roleDefinitionIdOrName: roles.egSubscriber }
    ]
  }
}

output storageAccountName string = sa.name
output schemaRef string = 'aio-sr://${sr.properties.namespace}/${telemetrySchema.name}:${telemetrySchemaV1.name}'
output eventHubsNamespace string = deployEventHubs ? 'evhns-iotlab-${suffix}' : ''
output eventGridNamespace string = deployEventGrid ? 'evgns-iotlab-${suffix}' : ''
resource solarSchemaV2 'Microsoft.DeviceRegistry/schemaRegistries/schemas/schemaVersions@2025-10-01' = {
  parent: solarSchema
  name: '2'
  dependsOn: [solarSchemaV1]
  properties: {
    description: 'v2: adds changed_count'
    schemaContent: string({
      '$schema': 'Delta/1.0'
      type: 'object'
      properties: {
        type: 'struct'
        fields: solarFieldsV2
      }
    })
  }
}

// --- Parts 9 and 10: the replayed house (docs/house.md). One Delta table and one schema per device type ---
// A new device type = one more entry in houseTables; nothing else here changes.
func f(name string, type string) object => { name: name, type: type, nullable: true, metadata: {} }
// Shared by every Zigbee2MQTT type. Identity: deviceId = IEEE address, label = friendly name.
var zigbeeCommon = [
  f('ts', 'string'), f('site', 'string'), f('deviceId', 'string'), f('label', 'string')
  f('model', 'string'), f('vendor', 'string'), f('deviceClass', 'string'), f('sourceTopic', 'string')
]
var houseTables = [
  {
    // Messages whose device type no flow handles yet: you see a new type here before anyone writes its schema.
    name: 'zigbee-unhandled'
    description: 'Zigbee2MQTT messages of a type no flow handles yet'
    fields: zigbeeCommon
  }
  {
    // Step 1: the simplest payload first.
    name: 'zigbee-climate'
    description: 'Temperature and humidity sensors'
    fields: concat(zigbeeCommon, [f('temperature', 'double'), f('humidity', 'double'), f('battery', 'double')])
  }
  {
    // Step 2: lights join the running system.
    name: 'zigbee-light'
    description: 'Lights'
    fields: concat(zigbeeCommon, [f('state', 'string'), f('brightness', 'double'), f('color_temp', 'double'), f('color_mode', 'string')])
  }
  {
    // Step 3: plugs with metering (downsampled at the edge to one report a minute).
    name: 'zigbee-plug'
    description: 'Plugs with metering'
    fields: concat(zigbeeCommon, [
      f('state', 'string'), f('power', 'double'), f('current', 'double'), f('voltage', 'double')
      f('energy_today', 'double'), f('total_energy', 'double')
    ])
  }
  {
    // Step 4: radiator valves (three models with different key sets: the readings most of them share, all nullable).
    name: 'zigbee-trv'
    description: 'Thermostatic radiator valves'
    fields: concat(zigbeeCommon, [
      f('local_temperature', 'double'), f('occupied_heating_setpoint', 'double'), f('running_state', 'string')
      f('system_mode', 'string'), f('heating_valve_position', 'double'), f('external_temperature_input', 'double')
      f('battery', 'double')
    ])
  }
  {
    // Step 5: a message type, not a device type: zigbee2mqtt/<name>/availability = {"state":"online|offline"}, no
    // device block, no timestamp (the label comes from the topic).
    name: 'zigbee-availability'
    description: 'Zigbee2MQTT device availability'
    fields: [f('site', 'string'), f('label', 'string'), f('state', 'string'), f('sourceTopic', 'string')]
  }
  {
    // Step 5: zigbee2mqtt/bridge/event, e.g. {"type":"device_announce","data":{"friendly_name","ieee_address"}}.
    name: 'zigbee-bridge-event'
    description: 'Zigbee2MQTT bridge events'
    fields: [f('site', 'string'), f('eventType', 'string'), f('deviceId', 'string'), f('label', 'string'), f('sourceTopic', 'string')]
  }
  {
    // Step 6: C-Bus, a second bridge with its own shape. Node-RED turns each real group change (state or level; the
    // hourly poll's repeats dropped) and each trigger event into one record; one table holds both (kind = group|event).
    name: 'cbus'
    description: 'C-Bus group changes and trigger events'
    fields: [
      f('ts', 'string'), f('site', 'string'), f('deviceId', 'string'), f('kind', 'string'), f('network', 'double')
      f('application', 'double'), f('group', 'double'), f('state', 'string'), f('brightnessPct', 'double')
      f('unitType', 'string'), f('eventType', 'string'), f('triggerUnit', 'string'), f('sourceTopic', 'string')
    ]
  }
]
// Step 5: schema evolution. The climate table v2 adds linkquality (radio signal, 0-255), sent in every message but
// not kept in v1. v1 stays registered, so a flow still on :1 keeps working while the new one moves to :2.
resource climateSchemaV2 'Microsoft.DeviceRegistry/schemaRegistries/schemas/schemaVersions@2025-10-01' = {
  parent: houseSchemas[1]
  name: '2'
  dependsOn: [houseSchemaV1]
  properties: {
    description: 'v2: adds linkquality'
    schemaContent: string({
      '$schema': 'Delta/1.0'
      type: 'object'
      properties: {
        type: 'struct'
        fields: concat(houseTables[1].fields, [f('linkquality', 'double')])
      }
    })
  }
}
// ...and where v2 lands. Seen in step 5: the Delta destination does NOT add a column to an existing table. With the
// flow on :2 and the v1 table as destination, the table got no more commits (the other tables kept committing) and
// the records waited in the flow's MQTT session; pointed at a new table they were all written, linkquality included.
// So a version that adds columns gets a new table: container house-zigbee-climate-v2 (the v1 table stays, frozen).
resource climateV2Container 'Microsoft.Storage/storageAccounts/blobServices/containers@2025-01-01' = {
  parent: blobSvc
  name: 'house-zigbee-climate-v2'
  properties: {
    publicAccess: 'None'
  }
}
module aioWritesClimateV2 'br/public:avm/ptn/authorization/resource-role-assignment:0.1.2' = {
  name: 'sinks-aio-blob-house-zigbee-climate-v2'
  params: {
    name: guid(climateV2Container.id, 'aio-cloud', roles.blobDataContributor)
    resourceId: climateV2Container.id
    principalId: aioCloud.properties.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: roles.blobDataContributor
    enableTelemetry: false
  }
}
module operatorReadsClimateV2 'br/public:avm/ptn/authorization/resource-role-assignment:0.1.2' = {
  name: 'sinks-operator-blob-house-zigbee-climate-v2'
  params: {
    name: guid(climateV2Container.id, operatorPrincipalId, roles.blobDataReader)
    resourceId: climateV2Container.id
    principalId: operatorPrincipalId
    principalType: 'User'
    roleDefinitionId: roles.blobDataReader
    enableTelemetry: false
  }
}
// Step 4: what the cloud may send TO a Zigbee2MQTT device (cmd/<site>/zigbee2mqtt/<device>/set), as a JSON Schema in
// the same registry. The data flow eventgrid-to-zigbee enforces the same keys and ranges at the edge.
resource zigbeeCommandSchema 'Microsoft.DeviceRegistry/schemaRegistries/schemas@2025-10-01' = {
  parent: sr
  name: 'lab-house-zigbee-set-command'
  properties: {
    displayName: 'Lab house: Zigbee2MQTT set command (cloud to device)'
    description: 'Payload of cmd/<site>/zigbee2mqtt/<device>/set: the subset of Zigbee2MQTT /set the cloud may use.'
    format: 'JsonSchema/draft-07'
    schemaType: 'MessageSchema'
  }
}
resource zigbeeCommandSchemaV1 'Microsoft.DeviceRegistry/schemaRegistries/schemas/schemaVersions@2025-10-01' = {
  parent: zigbeeCommandSchema
  name: '1'
  properties: {
    description: 'v1: lights (state, brightness, color_temp, transition), TRVs (occupied_heating_setpoint), plugs (state)'
    schemaContent: string({
      '$schema': 'http://json-schema.org/draft-07/schema#'
      type: 'object'
      additionalProperties: false
      minProperties: 1
      properties: {
        state: { type: 'string', enum: ['ON', 'OFF', 'TOGGLE'] }
        brightness: { type: 'number', minimum: 0, maximum: 254 }
        color_temp: { type: 'number', minimum: 150, maximum: 500 }
        transition: { type: 'number', minimum: 0, maximum: 300 }
        occupied_heating_setpoint: { type: 'number', minimum: 5, maximum: 35 }
      }
    })
  }
}
resource houseContainers 'Microsoft.Storage/storageAccounts/blobServices/containers@2025-01-01' = [for t in houseTables: {
  parent: blobSvc
  name: 'house-${t.name}'
  properties: {
    publicAccess: 'None'
  }
}]
module aioWritesHouse 'br/public:avm/ptn/authorization/resource-role-assignment:0.1.2' = [for (t, i) in houseTables: {
  name: 'sinks-aio-blob-house-${t.name}'
  params: {
    name: guid(houseContainers[i].id, 'aio-cloud', roles.blobDataContributor)
    resourceId: houseContainers[i].id
    principalId: aioCloud.properties.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: roles.blobDataContributor
    enableTelemetry: false
  }
}]
module operatorReadsHouse 'br/public:avm/ptn/authorization/resource-role-assignment:0.1.2' = [for (t, i) in houseTables: {
  name: 'sinks-operator-blob-house-${t.name}'
  params: {
    name: guid(houseContainers[i].id, operatorPrincipalId, roles.blobDataReader)
    resourceId: houseContainers[i].id
    principalId: operatorPrincipalId
    principalType: 'User'
    roleDefinitionId: roles.blobDataReader
    enableTelemetry: false
  }
}]
resource houseSchemas 'Microsoft.DeviceRegistry/schemaRegistries/schemas@2025-10-01' = [for t in houseTables: {
  parent: sr
  name: 'lab-house-${t.name}-delta'
  properties: {
    displayName: 'Lab house: ${t.description} (Delta)'
    description: 'Replayed house capture (parts 9 and 10). ${t.description}.'
    format: 'Delta/1.0'
    schemaType: 'MessageSchema'
  }
}]
resource houseSchemaV1 'Microsoft.DeviceRegistry/schemaRegistries/schemas/schemaVersions@2025-10-01' = [for (t, i) in houseTables: {
  parent: houseSchemas[i]
  name: '1'
  properties: {
    description: 'v1'
    schemaContent: string({
      '$schema': 'Delta/1.0'
      type: 'object'
      properties: {
        type: 'struct'
        fields: t.fields
      }
    })
  }
}]

// --- Akri cameras (docs/akri-cameras.md): one Delta table for the events of every ONVIF camera (always on: pennies) ---
// The schema the ONVIF connector registers is an envelope (source and data are bare objects), so the columns are ours.
// Each detector names its value differently: IsMotion, IsTamper, State. One nullable column each, the first that is set
// is the answer. Values arrive as strings ("true"), so they are strings here.
resource cameraEvents 'Microsoft.Storage/storageAccounts/blobServices/containers@2025-01-01' = {
  parent: blobSvc
  name: 'camera-events'
  properties: {
    publicAccess: 'None'
  }
}
module aioWritesCameraEvents 'br/public:avm/ptn/authorization/resource-role-assignment:0.1.2' = {
  name: 'sinks-aio-blob-camera-events'
  params: {
    name: guid(cameraEvents.id, 'aio-cloud', roles.blobDataContributor)
    resourceId: cameraEvents.id
    principalId: aioCloud.properties.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: roles.blobDataContributor
    enableTelemetry: false
  }
}
module operatorReadsCameraEvents 'br/public:avm/ptn/authorization/resource-role-assignment:0.1.2' = {
  name: 'sinks-operator-blob-camera-events'
  params: {
    name: guid(cameraEvents.id, operatorPrincipalId, roles.blobDataReader)
    resourceId: cameraEvents.id
    principalId: operatorPrincipalId
    principalType: 'User'
    roleDefinitionId: roles.blobDataReader
    enableTelemetry: false
  }
}
resource cameraEventsSchema 'Microsoft.DeviceRegistry/schemaRegistries/schemas@2025-10-01' = {
  parent: sr
  name: 'lab-camera-events-delta'
  properties: {
    displayName: 'Lab camera events (Delta)'
    description: 'ONVIF events published by the Akri connector for ONVIF.'
    format: 'Delta/1.0'
    schemaType: 'MessageSchema'
  }
}
resource cameraEventsSchemaV1 'Microsoft.DeviceRegistry/schemaRegistries/schemas/schemaVersions@2025-10-01' = {
  parent: cameraEventsSchema
  name: '1'
  properties: {
    description: 'v1'
    schemaContent: string({
      '$schema': 'Delta/1.0'
      type: 'object'
      properties: {
        type: 'struct'
        fields: [
          f('ts', 'string'), f('site', 'string'), f('asset', 'string'), f('event', 'string'), f('onvifTopic', 'string')
          f('isMotion', 'string'), f('isTamper', 'string'), f('state', 'string'), f('rule', 'string')
          f('sourceTopic', 'string')
        ]
      }
    })
  }
}
