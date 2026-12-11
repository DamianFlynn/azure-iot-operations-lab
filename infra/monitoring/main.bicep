// Monitoring for parts 1 and 2 (lab session 2):
//  - Part 1: Azure Monitor agent on the Arc-enabled SERVER as an Arc extension (not a VM extension),
//    a data collection rule (perf + syslog -> Log Analytics) and its association.
//  - Part 2: Azure Monitor workspace (managed Prometheus) and Azure Managed Grafana, STANDARD tier
//    (Essential is deprecated: SkuIsNotSupported for new instances, retires 2027-03-31), linked to the workspace. The cluster-side extensions (Prometheus metrics, Container insights) are
//    `az k8s-extension create` (docs/cli-only-steps.md).
// Module sources (docs/module-sources.md): Managed Grafana from the public Innofactor Verified
// Solutions (IVS) registry; AMA extension and RG role assignment from AVM; the Azure Monitor
// workspace, the DCR association and the AMW-scoped role are hand-written (no AVM/IVS module).
targetScope = 'resourceGroup'

param location string = resourceGroup().location
param arcMachineName string = 'edge01'
param logAnalyticsWorkspaceName string = 'law-iot-lab-ne'
@description('Object id of the operator (Grafana Admin).')
param operatorPrincipalId string
param expires string = '2027-03-12'
@description('Managed Grafana (Standard X1, about EUR 0.90/day around the clock, VM up or not). OFF by default: turn on for a screenshot session, then off + scripts/grafana-off.sh (incremental mode never deletes).')
param deployManagedGrafana bool = false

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
module ama 'br/public:avm/res/hybrid-compute/machine/extension:0.2.0' = {
  name: 'mon-ama-edge01'
  params: {
    arcMachineName: arcMachineName
    name: 'AzureMonitorLinuxAgent'
    location: location
    publisher: 'Microsoft.Azure.Monitor'
    type: 'AzureMonitorLinuxAgent'
    typeHandlerVersion: '1.47' // match the installed version (AVM requires one); automatic upgrade still applies
    autoUpgradeMinorVersion: true
    enableAutomaticUpgrade: true
    enableTelemetry: false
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

var grafanaName = 'grafana-iotlab-${take(uniqueString(resourceGroup().id), 6)}'

// Innofactor Verified Solutions resource module, public registry, anonymous pull (bicepconfig alias 'ivs').
// IVS 0.2.0 does not expose grafanaIntegrations, so the Azure Monitor workspace link is a CLI step
// (scripts/grafana-on.sh) - listed as an IVS gap in docs/module-sources.md.
module grafana 'br/ivs:avm/res/dashboard/grafana:0.2.0' = if (deployManagedGrafana) {
  name: 'mon-grafana'
  params: {
    name: grafanaName
    location: location
    tags: tags
    enableTelemetry: false
    grafanaSku: 'Standard' // Essential: SkuIsNotSupported for new instances (retires 2027-03-31)
    zoneRedundancy: 'Disabled'
    publicNetworkAccess: 'Enabled'
    enableApiKey: false
    managedIdentities: {
      systemAssigned: true
    }
    roleAssignments: [
      {
        principalId: operatorPrincipalId
        principalType: 'User'
        roleDefinitionIdOrName: roles.grafanaAdmin
      }
    ]
  }
}

// Grafana's identity reads Prometheus data from the AMW (AVM resource-scoped role-assignment pattern).
module grafanaReadsPrometheus 'br/public:avm/ptn/authorization/resource-role-assignment:0.1.2' = if (deployManagedGrafana) {
  name: 'mon-grafana-amw-reader'
  params: {
    name: guid(amw.id, grafanaName, roles.monitoringDataReader)
    resourceId: amw.id
    principalId: grafana!.outputs.systemAssignedMIPrincipalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.monitoringDataReader)
    enableTelemetry: false
  }
}

// ...and Log Analytics through the resource group (AVM rg-scope role-assignment module).
module grafanaReadsRg 'br/public:avm/res/authorization/role-assignment/rg-scope:0.1.1' = if (deployManagedGrafana) {
  name: 'mon-grafana-rg-reader'
  params: {
    name: guid(resourceGroup().id, grafanaName, roles.monitoringReader)
    principalId: grafana!.outputs.systemAssignedMIPrincipalId
    principalType: 'ServicePrincipal'
    roleDefinitionIdOrName: roles.monitoringReader
    enableTelemetry: false
  }
}

output azureMonitorWorkspaceId string = amw.id
output grafanaId string = deployManagedGrafana ? grafana!.outputs.resourceId : ''
output grafanaName string = deployManagedGrafana ? grafanaName : ''
output dataCollectionRuleId string = dcr.outputs.resourceId
