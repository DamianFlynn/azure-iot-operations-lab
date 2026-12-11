// LEGACY aside (session 4), NOT deployed by CI or scripts/deploy.sh. Kept as evidence for a sidebar: see README.md here.
// Part 5: an IoT Hub on the FREE tier (F1: one per subscription, 8,000 messages a day, no S-tier features).
// Module: AVM avm/res/devices/iot-hub 0.4.0 (no IVS module for IoT Hub). Its defaults are kept where they
// are the secure choice: local (SAS) auth off for the service and for devices and modules, so devices
// authenticate with X.509 and people and tools with Entra ID (IoT Hub Data Contributor).
// Changed from the module defaults: public network access ON (the edge reaches the hub over the internet,
// outbound 8883; F1 has no private endpoints in this lab), telemetry off.
// Device identities are data-plane objects, not ARM resources: setup.sh creates them.
targetScope = 'resourceGroup'

param location string = resourceGroup().location
param expires string = '2027-03-12'
@description('Object id of the person who gets IoT Hub Data Contributor (device registry, monitor-events).')
param operatorPrincipalId string

var tags = {
  purpose: 'blog-lab'
  series: 'azure-iot-operations'
  expires: expires
  owner: 'damian'
  'managed-by': 'bicep'
}
var hubName = 'iot-iotlab-${take(uniqueString(resourceGroup().id), 6)}'

module hub 'br/public:avm/res/devices/iot-hub:0.4.0' = {
  name: 'iot-hub'
  params: {
    name: hubName
    location: location
    tags: tags
    enableTelemetry: false
    skuName: 'F1'
    skuCapacity: 1
    publicNetworkAccess: 'Enabled'
    minTlsVersion: '1.2'
    disableLocalAuth: true
    disableDeviceSAS: true
    disableModuleSAS: true
    roleAssignments: [
      {
        principalId: operatorPrincipalId
        roleDefinitionIdOrName: '4fc6c259-987e-4a07-842e-c321cc9d413f' // IoT Hub Data Contributor
        principalType: 'User'
      }
    ]
  }
}

output hubName string = hub.outputs.name
output hostName string = '${hubName}.azure-devices.net'
