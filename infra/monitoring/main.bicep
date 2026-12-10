// Monitoring for parts 1 and 2 (lab session 2):
//  - Part 1: Azure Monitor agent on the Arc-enabled SERVER as an Arc extension (not a VM extension),
//    a data collection rule (perf + syslog -> Log Analytics) and its association.
//  - Part 2: Azure Monitor workspace (managed Prometheus) and Azure Managed Grafana, STANDARD tier
//    (Essential is deprecated: SkuIsNotSupported for new instances, retires 2027-03-31), linked to the workspace. The cluster-side extensions (Prometheus metrics, Container insights) are
//    `az k8s-extension create` (docs/cli-only-steps.md).
// No AVM module exists for Microsoft.Monitor/accounts or Microsoft.Dashboard/grafana (MCR, 2026-12-10).
targetScope = 'resourceGroup'

param location string = resourceGroup().location
param arcMachineName string = 'edge01'
param logAnalyticsWorkspaceName string = 'law-iot-lab-ne'
@description('Object id of the operator (Grafana Admin).')
param operatorPrincipalId string
param expires string = '2027-03-05'
@description('Managed Grafana runs (and bills, about EUR 0.90/day for Standard X1) around the clock, VM up or not. Set false and delete the resource (incremental mode does not) to stop the charge between screenshot sessions.')
param deployManagedGrafana bool = true

var tags = {
  purpose: 'blog-lab'
  series: 'azure-iot-operations'
  expires: expires
  owner: 'damian'
  'managed-by': 'bicep'
}
var roles = {
  grafanaAdmin: '22926164-76b3-42b3-bc55-97df8dab3e41'
  monitoringDataReader: 'b0d8363b-8ddd-447d-831f-62ca05bff136'
  monitoringReader: '43d0d8ad-25c7-4714-9337-8ba259a9fe05'
}

resource law 'Microsoft.OperationalInsights/workspaces@2025-07-01' existing = {
  name: logAnalyticsWorkspaceName
}

resource machine 'Microsoft.HybridCompute/machines@2024-07-10' existing = {
  name: arcMachineName
}

// ---------- Part 1: AMA through Arc ----------
resource ama 'Microsoft.HybridCompute/machines/extensions@2024-07-10' = {
  parent: machine
  name: 'AzureMonitorLinuxAgent'
  location: location
  properties: {
    publisher: 'Microsoft.Azure.Monitor'
    type: 'AzureMonitorLinuxAgent'
    enableAutomaticUpgrade: true
    autoUpgradeMinorVersion: true
  }
}

module dcr 'br/public:avm/res/insights/data-collection-rule:0.11.0' = {
  name: 'mon-dcr-edge01'
  params: {
    name: 'dcr-iot-lab-edge01-linux'
    location: location
    tags: tags
    enableTelemetry: false
    dataCollectionRuleProperties: {
      kind: 'Linux'
      description: 'edge01 (Arc server): perf every 60 s and syslog warning+ to law-iot-lab-ne'
      dataSources: {
        performanceCounters: [
          {
            name: 'perfBasic'
            streams: ['Microsoft-Perf']
            samplingFrequencyInSeconds: 60
            counterSpecifiers: [
              '\\Processor(*)\\% Processor Time'
              '\\Memory(*)\\% Used Memory'
              '\\Memory(*)\\Available MBytes Memory'
              '\\Logical Disk(*)\\% Used Space'
              '\\Network(*)\\Total Bytes'
            ]
          }
        ]
        syslog: [
          {
            name: 'syslogWarn'
            streams: ['Microsoft-Syslog']
            facilityNames: ['auth', 'authpriv', 'daemon', 'kern', 'syslog', 'user']
            logLevels: ['Warning', 'Error', 'Critical', 'Alert', 'Emergency']
          }
        ]
      }
      destinations: {
        logAnalytics: [
          {
            name: 'law'
            workspaceResourceId: law.id
          }
        ]
      }
      dataFlows: [
        {
          streams: ['Microsoft-Perf', 'Microsoft-Syslog']
          destinations: ['law']
        }
      ]
    }
  }
}

resource dcra 'Microsoft.Insights/dataCollectionRuleAssociations@2023-03-11' = {
  name: 'dcra-edge01-linux'
  scope: machine
  properties: {
    dataCollectionRuleId: dcr.outputs.resourceId
    description: 'edge01 perf + syslog'
  }
  dependsOn: [ama]
}

// ---------- Part 2: Prometheus store and Grafana ----------
resource amw 'Microsoft.Monitor/accounts@2025-10-03' = {
  name: 'amw-iot-lab-ne'
  location: location
  tags: tags
}

resource grafana 'Microsoft.Dashboard/grafana@2024-10-01' = if (deployManagedGrafana) {
  name: 'grafana-iotlab-${take(uniqueString(resourceGroup().id), 6)}'
  location: location
  tags: tags
  sku: {
    name: 'Standard' // cheapest tier that can still be created (Essential: SkuIsNotSupported)
  }
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    zoneRedundancy: 'Disabled'
    publicNetworkAccess: 'Enabled'
    apiKey: 'Disabled'
    grafanaIntegrations: {
      azureMonitorWorkspaceIntegrations: [
        {
          azureMonitorWorkspaceResourceId: amw.id
        }
      ]
    }
  }
}

resource grafanaAdmin 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (deployManagedGrafana) {
  name: guid(resourceId('Microsoft.Dashboard/grafana', 'grafana-iotlab-${take(uniqueString(resourceGroup().id), 6)}'), operatorPrincipalId, roles.grafanaAdmin)
  scope: grafana
  properties: {
    principalId: operatorPrincipalId
    principalType: 'User'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.grafanaAdmin)
  }
}

resource grafanaReadsPrometheus 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (deployManagedGrafana) {
  name: guid(amw.id, grafana.name, roles.monitoringDataReader)
  scope: amw
  properties: {
    principalId: grafana!.identity.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.monitoringDataReader)
  }
}

resource grafanaReadsRg 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (deployManagedGrafana) {
  name: guid(resourceGroup().id, grafana.name, roles.monitoringReader)
  properties: {
    principalId: grafana!.identity.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.monitoringReader)
  }
}

output azureMonitorWorkspaceId string = amw.id
output grafanaId string = deployManagedGrafana ? grafana.id : ''
output grafanaEndpoint string = deployManagedGrafana ? grafana!.properties.endpoint : ''
output dataCollectionRuleId string = dcr.outputs.resourceId
