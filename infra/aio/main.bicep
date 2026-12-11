// Azure IoT Operations dependencies (part 3, lab session 2), all in rg-iot-lab-ne:
//  - storage account for the schema registry (StorageV2, hierarchical namespace, public network access
//    enabled - Learn: "Schema registry requires an Azure Storage account with hierarchical namespace and
//    public network access enabled") and its `schemas` container;
//  - the schema registry (Microsoft.DeviceRegistry/schemaRegistries) with a system identity, and its
//    Storage Blob Data Contributor role on the container (what `az iot ops schema registry create` does);
//  - the Azure Device Registry namespace (Microsoft.DeviceRegistry/namespaces);
//  - two user-assigned identities: secrets (secret sync) and cloud connections (Learn: "Don't use the
//    same managed identity as the one you selected for secrets").
// The instance itself (`az iot ops init` / `create`), secretsync and identity assign are CLI.
targetScope = 'resourceGroup'

param location string = resourceGroup().location
param expires string = '2027-03-12'
@description('Schema registry namespace: unique within the tenant.')
param schemaRegistryNamespace string = 'iotlabne-sr'

var tags = {
  purpose: 'blog-lab'
  series: 'azure-iot-operations'
  expires: expires
  owner: 'damian'
  'managed-by': 'bicep'
}
var suffix = take(uniqueString(resourceGroup().id), 6)
var saName = 'stiotlabsr${suffix}'
var blobDataContributor = 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'

module sa 'br/public:avm/res/storage/storage-account:0.33.4' = {
  name: 'aio-sa'
  params: {
    name: saName
    location: location
    tags: tags
    enableTelemetry: false
    kind: 'StorageV2'
    skuName: 'Standard_LRS'
    enableHierarchicalNamespace: true
    publicNetworkAccess: 'Enabled'
    allowBlobPublicAccess: false
    allowSharedKeyAccess: false
    defaultToOAuthAuthentication: true
    minimumTlsVersion: 'TLS1_2'
    networkAcls: {
      bypass: 'AzureServices'
      defaultAction: 'Allow'
    }
    blobServices: {
      containers: [
        {
          name: 'schemas'
          publicAccess: 'None'
        }
      ]
    }
  }
}

resource saExisting 'Microsoft.Storage/storageAccounts@2025-01-01' existing = {
  name: saName
}
resource blobSvc 'Microsoft.Storage/storageAccounts/blobServices@2025-01-01' existing = {
  parent: saExisting
  name: 'default'
}
resource schemasContainer 'Microsoft.Storage/storageAccounts/blobServices/containers@2025-01-01' existing = {
  parent: blobSvc
  name: 'schemas'
}

resource schemaRegistry 'Microsoft.DeviceRegistry/schemaRegistries@2025-10-01' = {
  name: 'sr-iot-lab-ne'
  location: location
  tags: tags
  identity: {
    type: 'SystemAssigned'
  }
  dependsOn: [sa]
  properties: {
    namespace: schemaRegistryNamespace
    displayName: 'IoT lab schema registry'
    // Built from the name, not the module output: preflight rejects an unresolved value with
    // SchemaRegistryStorageAccountContainerUrlInvalidFormatError.
    storageAccountContainerUrl: 'https://${saName}.blob.${environment().suffixes.storage}/schemas'
  }
}

// Storage Blob Data Contributor for the registry's identity on the container (AVM resource-scoped
// role-assignment pattern; the name is kept so the existing assignment is not recreated).
module srBlobRole 'br/public:avm/ptn/authorization/resource-role-assignment:0.1.2' = {
  name: 'aio-sr-blob-role'
  params: {
    name: guid(saExisting.id, 'schemas', 'sr-iot-lab-ne', blobDataContributor)
    resourceId: schemasContainer.id
    principalId: schemaRegistry.identity.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', blobDataContributor)
    enableTelemetry: false
  }
  dependsOn: [sa]
}

resource adrNamespace 'Microsoft.DeviceRegistry/namespaces@2025-10-01' = {
  name: 'adr-iot-lab-ne'
  location: location
  tags: tags
  properties: {}
}

module idSecrets 'br/public:avm/res/managed-identity/user-assigned-identity:0.6.0' = {
  name: 'aio-id-secrets'
  params: {
    name: 'id-iot-lab-aio-secrets'
    location: location
    tags: tags
    enableTelemetry: false
  }
}

module idCloud 'br/public:avm/res/managed-identity/user-assigned-identity:0.6.0' = {
  name: 'aio-id-cloud'
  params: {
    name: 'id-iot-lab-aio-cloud'
    location: location
    tags: tags
    enableTelemetry: false
  }
}

output storageAccountId string = sa.outputs.resourceId
output schemaRegistryId string = schemaRegistry.id
output adrNamespaceId string = adrNamespace.id
output secretsIdentityId string = idSecrets.outputs.resourceId
output cloudIdentityId string = idCloud.outputs.resourceId
