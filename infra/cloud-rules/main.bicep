// Automations: the house rules in an Azure Function (docs/automations.md). On for a test, then scripts/rules-off.sh.
// Needs Event Hubs and Event Grid first (LAB_EVENTHUBS=true LAB_EVENTGRID=true scripts/deploy.sh cloud-sinks).
// Not deployed by CI. Flex Consumption: scales to zero, billed per execution (EUR cents for a session).
// Every connection uses the function's own managed identity: no keys, shared key access off on its storage account.
targetScope = 'resourceGroup'

param location string = resourceGroup().location
param expires string = '2027-03-12'
param logAnalyticsName string
@description('Seconds after which a reading is too old to act on, and after which an undelivered command expires.')
param maxAgeSeconds int = 30

var tags = {
  purpose: 'blog-lab'
  series: 'azure-iot-operations'
  expires: expires
  owner: 'damian'
  'managed-by': 'bicep'
}
var suffix = take(uniqueString(resourceGroup().id), 6)

resource eh 'Microsoft.EventHub/namespaces@2024-01-01' existing = {
  name: 'evhns-iotlab-${suffix}'
  resource hub 'eventhubs' existing = {
    name: 'rules'
  }
}
resource eg 'Microsoft.EventGrid/namespaces@2025-02-15' existing = {
  name: 'evgns-iotlab-${suffix}'
}
resource law 'Microsoft.OperationalInsights/workspaces@2023-09-01' existing = {
  name: logAnalyticsName
}

resource sa 'Microsoft.Storage/storageAccounts@2025-01-01' = {
  name: 'stiotlabfn${suffix}'
  location: location
  tags: tags
  sku: { name: 'Standard_LRS' }
  kind: 'StorageV2'
  properties: {
    allowSharedKeyAccess: false
    allowBlobPublicAccess: false
    minimumTlsVersion: 'TLS1_2'
  }
  resource blobs 'blobServices' = {
    name: 'default'
    resource code 'containers' = { name: 'code' }
    resource state 'containers' = { name: 'state' } // the rules' memory: one blob
  }
}
resource ai 'Microsoft.Insights/components@2020-02-02' = {
  name: 'appi-iotlab-rules'
  location: location
  tags: tags
  kind: 'web'
  properties: {
    Application_Type: 'web'
    WorkspaceResourceId: law.id
  }
}
resource plan 'Microsoft.Web/serverfarms@2024-04-01' = {
  name: 'asp-iotlab-rules'
  location: location
  tags: tags
  sku: { name: 'FC1', tier: 'FlexConsumption' }
  kind: 'functionapp'
  properties: { reserved: true }
}
resource fn 'Microsoft.Web/sites@2024-04-01' = {
  name: 'func-iotlab-rules-${suffix}'
  location: location
  tags: tags
  kind: 'functionapp,linux'
  identity: { type: 'SystemAssigned' }
  properties: {
    serverFarmId: plan.id
    httpsOnly: true
    functionAppConfig: {
      deployment: {
        storage: {
          type: 'blobContainer'
          value: '${sa.properties.primaryEndpoints.blob}code'
          authentication: { type: 'SystemAssignedIdentity' }
        }
      }
      runtime: { name: 'python', version: '3.12' }
      scaleAndConcurrency: { maximumInstanceCount: 40, instanceMemoryMB: 512 }
    }
    siteConfig: {
      minTlsVersion: '1.2'
      appSettings: [
        { name: 'AzureWebJobsStorage__accountName', value: sa.name }
        { name: 'APPLICATIONINSIGHTS_CONNECTION_STRING', value: ai.properties.ConnectionString }
        { name: 'RulesEventHub__fullyQualifiedNamespace', value: '${eh.name}.servicebus.windows.net' }
        { name: 'STATE_BLOB_URL', value: '${sa.properties.primaryEndpoints.blob}state/house-rules.json' }
        { name: 'EVENTGRID_MQTT_HOST', value: eg.properties.topicSpacesConfiguration.hostname }
        { name: 'MAX_READING_AGE_S', value: string(maxAgeSeconds) }
        { name: 'COMMAND_EXPIRY_S', value: string(maxAgeSeconds) }
      ]
    }
  }
}

// What the function may do: its own storage, read the event hub, publish MQTT through Event Grid. The role is on the whole
// Event Grid namespace: Entra roles can't be narrowed to one topic, so the narrowing is the edge's command flow.
var grants = [
  { role: 'b7e6dc6d-f1e8-4753-8033-0f276bb0955b', on: 'storage' } // Storage Blob Data Owner (the Functions host needs it)
  { role: 'a638d3c7-ab3a-418d-83e6-5f17a39d4fde', on: 'hub' } // Azure Event Hubs Data Receiver
  { role: 'a12b0b94-b317-4dcd-84a8-502ce99884c6', on: 'grid' } // EventGrid TopicSpaces Publisher
]
module roles 'br/public:avm/ptn/authorization/resource-role-assignment:0.1.2' = [for g in grants: {
  name: 'rules-fn-${g.on}'
  params: {
    name: guid(resourceGroup().id, 'rules-fn', g.on)
    resourceId: g.on == 'storage' ? sa.id : g.on == 'hub' ? eh::hub.id : eg.id
    principalId: fn.identity.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: g.role
    enableTelemetry: false
  }
}]

output functionName string = fn.name
