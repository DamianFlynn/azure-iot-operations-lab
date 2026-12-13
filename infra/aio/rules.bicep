// Automations: the two house rules inside Azure IoT Operations (docs/automations.md), as data flow graphs.
// Learn, read 2026-12-12: Data flow graphs (2026-11-11), Expressions reference (2026-07-31), Alarm hysteresis
// (2026-11-04), Understand WebAssembly modules (2026-11-11), Configure registry endpoints (2026-10-20).
//
//  engine `graph` (built-in transforms only, no code): two graphs
//    rule-dusk          light sensor                    -> .../light-02/set            (the memory is an open window)
//    rule-cold          room sensor + the valve's state -> .../thermostat-trv-02/set   (the memory is the valve itself)
//  engine `flow` (a plain data flow, no graph): rule 2 only    -> .../thermostat-trv-05/set   (the memory is the valve itself)
//                       (rule 1 is out of reach: no window, no date functions in a plain data flow)
//  engine `wasm` (operators/houserules, our own module): one graph
//    rule-wasm          both sensors + both devices     -> .../light-03/set or .../thermostat-trv-03/set
//                       (the memory is the state store, keys lab_rules/wasm/*)
//  engine `cloud`: only the way up (the rules run in an Azure Function) -> event hub `rules`: rule-cloud-up-dusk, a graph
//    that stamps the edge's own clock, and rule-cloud-up-cold, a plain data flow that trusts the device's last_seen. Needs the Event Hubs endpoint (deploy.sh dataflows, LAB_EVENTHUBS).
//
// All of them in their own profile, so a mistake here can't stop the flows of the other parts, and a restart test only
// restarts the rules. One instance: `? $last`, window and throttle keep their state per instance.
// Not deployed by CI: rules switch things, so they run only when somebody turns them on (scripts/rules-off.sh ends it).
targetScope = 'resourceGroup'

param aioInstanceName string = 'aio-iot-lab-ne'
param customLocationName string = 'cl-iot-lab-edge01'
param site string = 'edge01'
param clusterName string = 'k3s-iot-lab-edge01'
@description('Name of the Azure IoT Operations Arc extension : its identity pulls the WASM module. The name ends in a random suffix, different on every cluster; scripts/deploy.sh rules looks it up.')
param aioExtensionName string
param enableGraph bool = true
param enableWasm bool = false
param enableCloudUp bool = false
@description('Tag of lab/graph-houserules in the lab registry (scripts/rules-wasm-build.sh).')
param wasmTag string = '0.1.1'

var cfg = loadJsonContent('../../rules/house-rules.json')
var house = 'lab/${site}/house/zigbee2mqtt'

resource instance 'Microsoft.IoTOperations/instances@2026-10-01' existing = {
  name: aioInstanceName
}
resource customLocation 'Microsoft.ExtendedLocation/customLocations@2021-08-31-preview' existing = {
  name: customLocationName
}
var extendedLocation = {
  name: customLocation.id
  type: 'CustomLocation'
}

resource profile 'Microsoft.IoTOperations/instances/dataflowProfiles@2026-10-01' = {
  parent: instance
  name: 'lab-rules'
  extendedLocation: extendedLocation
  properties: {
    instanceCount: 1
  }
}

// The time condition, from the message's own last_seen (always $2): half an hour before a rough sunset for 53 degrees north, UTC.
var afterDusk = '(hour_of_day($2) + minute_of_hour($2) / 60.0 >= 18.04 + 2.4 * math::cos(6.2832 * (30.4 * (month_of($2) - 1) + day_of_month($2) - 172.0) / 365.0))'

func filterNode(name string, drop object) object => {
  name: name
  nodeType: 'Graph'
  graphSettings: {
    registryEndpointRef: 'default' // mcr.microsoft.com, there since the instance was created
    artifact: 'azureiotoperations/graph-dataflow-filter:1.1.0' // 1.0.0 has no date functions: "hour_of_day" is "not bound to anything"
    configuration: [{ key: 'rules', value: string({ filter: [drop] }) }]
  }
}
func mapNode(name string, rules array) object => {
  name: name
  nodeType: 'Graph'
  graphSettings: {
    registryEndpointRef: 'default'
    artifact: 'azureiotoperations/graph-dataflow-map:1.1.0'
    configuration: [{ key: 'rules', value: string({ map: rules }) }]
  }
}
func mqttSource(topics array) object => {
  name: 'in'
  nodeType: 'Source'
  sourceSettings: { endpointRef: 'default', dataSources: topics }
}
func mqttSink(topic string) object => {
  name: 'out'
  nodeType: 'Destination'
  destinationSettings: { endpointRef: 'default', dataDestination: topic }
}

// ---------- engine `graph`: built-in transforms ----------
// Rule 1, dusk. One window that stays open until it has seen a bright reading AND, after that, a dark one after dusk: the
// open window is the rule's memory ("armed since it was last bright"), and closing it is the rule firing. It can't fire
// twice: a new window starts empty, so it needs a bright reading first. Between the thresholds nothing happens.
//  - `delay` can't be left out (the default closes every window after 60 s). A day is as good as never; what a timeout
//    lets through is dropped by the next node, which asks the same question of the closed window.
//  - A graph that reads a topic it also writes is refused ("contains a cyclical topic loop"): a loop can't be the memory.
var isDark = '$1 < ${cfg.dusk.fireBelow} && $3 > ${cfg.dusk.resetAbove} && ${afterDusk}'
resource dusk 'Microsoft.IoTOperations/instances/dataflowProfiles/dataflowGraphs@2026-10-01' = if (enableGraph) {
  parent: profile
  name: 'rule-dusk'
  extendedLocation: extendedLocation
  properties: {
    mode: 'Enabled'
    nodes: [
      mqttSource(['${house}/${cfg.dusk.sensor}'])
      {
        name: 'latch'
        nodeType: 'Graph'
        graphSettings: {
          registryEndpointRef: 'default'
          artifact: 'azureiotoperations/graph-dataflow-window:1.1.0' // triggers need 1.1.0
          configuration: [
            { key: 'delay', value: string({ type: 'duration', delaySeconds: 86400 }) }
            {
              key: 'triggers'
              value: string({
                type: 'expression'
                rules: [
                  {
                    inputs: [cfg.dusk.field, 'last_seen']
                    trigger: '$1 < ${cfg.dusk.fireBelow} && running_max($1) > ${cfg.dusk.resetAbove} && ${afterDusk}'
                    boundaryMessage: 'messageInCurrent'
                  }
                ]
              })
            }
            {
              key: 'rules'
              value: string({
                accumulate: [
                  { inputs: [cfg.dusk.field], output: 'lux', expression: 'last($1)' }
                  { inputs: ['last_seen'], output: 'last_seen', expression: 'last($1)' }
                  { inputs: [cfg.dusk.field], output: 'brightest', expression: 'max($1)' }
                ]
              })
            }
          ]
        }
      }
      filterNode('when', { inputs: ['lux', 'last_seen', 'brightest'], expression: '!(${isDark})' })
      mapNode('then', [
        { inputs: ['lux'], output: 'state', expression: '"${cfg.dusk.fire.state}"' }
        { inputs: ['lux'], output: 'brightness', expression: '${cfg.dusk.fire.brightness}' }
      ])
      mqttSink('${house}/${cfg.targets.graph.dusk}/set')
    ]
    nodeConnections: [
      { from: { name: 'in' }, to: { name: 'latch' } }
      { from: { name: 'latch' }, to: { name: 'when' } }
      { from: { name: 'when' }, to: { name: 'then' } }
      { from: { name: 'then' }, to: { name: 'out' } }
    ]
  }
}

// Rule 2, cold. Two topics joined by `? $last`: the room's temperature, and the set point the valve last reported. The
// valve's own state is the memory, so a command that would change nothing is never sent. A filter expression says what to
// DROP, hence the !( ). `x ?? d` = d when this message has no x; `x ? $last ?? d` = the last x seen on any source, else d.
resource cold 'Microsoft.IoTOperations/instances/dataflowProfiles/dataflowGraphs@2026-10-01' = if (enableGraph) {
  parent: profile
  name: 'rule-cold'
  extendedLocation: extendedLocation
  properties: {
    mode: 'Enabled'
    nodes: [
      mqttSource(['${house}/${cfg.cold.sensor}', '${house}/${cfg.targets.graph.cold}'])
      filterNode('when', {
        inputs: ['${cfg.cold.field} ?? 999.0', 'occupied_heating_setpoint ? $last ?? ${cfg.cold.reset.occupied_heating_setpoint}']
        expression: '!(($1 < ${cfg.cold.fireBelow} && $2 < ${cfg.cold.fire.occupied_heating_setpoint}) || ($1 < 900 && $1 > ${cfg.cold.resetAbove} && $2 > ${cfg.cold.reset.occupied_heating_setpoint}))'
      })
      mapNode('then', [
        {
          inputs: [cfg.cold.field]
          output: 'occupied_heating_setpoint'
          expression: 'if($1 < ${cfg.cold.fireBelow}, ${cfg.cold.fire.occupied_heating_setpoint}, ${cfg.cold.reset.occupied_heating_setpoint})'
        }
      ])
      mqttSink('${house}/${cfg.targets.graph.cold}/set')
    ]
    nodeConnections: [
      { from: { name: 'in' }, to: { name: 'when' } }
      { from: { name: 'when' }, to: { name: 'then' } }
      { from: { name: 'then' }, to: { name: 'out' } }
    ]
  }
}

// Rule 2 again, as a plain data flow: same two topics, same `? $last`. No `??` here, so a message without a temperature (the
// valve's own) fails the filter and is dropped, which is what we want, at the price of a warning line in the log each time;
// and the rule sleeps until the valve has reported its set point once. A graph holds a message until the next one comes or
// 2 s pass; a data flow doesn't.
resource coldFlow 'Microsoft.IoTOperations/instances/dataflowProfiles/dataflows@2026-10-01' = if (enableGraph) {
  parent: profile
  name: 'rule-cold-flow'
  extendedLocation: extendedLocation
  properties: {
    mode: 'Enabled'
    operations: [
      {
        operationType: 'Source'
        sourceSettings: { endpointRef: 'default', dataSources: ['${house}/${cfg.cold.sensor}', '${house}/${cfg.targets.flow.cold}'] }
      }
      {
        operationType: 'BuiltInTransformation'
        builtInTransformationSettings: {
          filter: [
            {
              inputs: [cfg.cold.field, 'occupied_heating_setpoint ? $last']
              expression: '!(($1 < ${cfg.cold.fireBelow} && $2 < ${cfg.cold.fire.occupied_heating_setpoint}) || ($1 > ${cfg.cold.resetAbove} && $2 > ${cfg.cold.reset.occupied_heating_setpoint}))'
            }
          ]
          map: [
            {
              inputs: [cfg.cold.field]
              output: 'occupied_heating_setpoint'
              expression: 'if($1 < ${cfg.cold.fireBelow}, ${cfg.cold.fire.occupied_heating_setpoint}, ${cfg.cold.reset.occupied_heating_setpoint})'
            }
          ]
        }
      }
      {
        operationType: 'Destination'
        destinationSettings: { endpointRef: 'default', dataDestination: '${house}/${cfg.targets.flow.cold}/set' }
      }
    ]
  }
}

// ---------- engine `wasm`: our own operators ----------
// Who pulls: the pod aio-wasm-graph-controller, with the Arc extension's own identity. (The user-assigned identity of the
// cloud endpoints didn't work here: its federated credential is for the service account aio-dataflow only, and the pull
// failed with AADSTS700213 in that pod's log while the graph said "Succeeded".)
resource cluster 'Microsoft.Kubernetes/connectedClusters@2024-01-01' existing = {
  name: clusterName
}
resource aioExtension 'Microsoft.KubernetesConfiguration/extensions@2023-05-01' existing = {
  scope: cluster
  name: aioExtensionName
}
var acrName = 'acriotlab${take(uniqueString(resourceGroup().id), 6)}'
resource acr 'Microsoft.ContainerRegistry/registries@2023-07-01' existing = {
  name: acrName
}
module pull 'br/public:avm/ptn/authorization/resource-role-assignment:0.1.2' = if (enableWasm) {
  name: 'rules-aio-acrpull'
  params: {
    name: guid(acr.id, aioExtensionName, 'acrpull')
    resourceId: acr.id
    principalId: aioExtension.identity.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: '7f951dda-4ed3-4680-a7ca-43fe172d538d' // AcrPull
    enableTelemetry: false
  }
}
resource registry 'Microsoft.IoTOperations/instances/registryEndpoints@2026-10-01' = if (enableWasm) {
  parent: instance
  name: 'lab-acr'
  extendedLocation: extendedLocation
  properties: {
    host: '${acrName}${environment().suffixes.acrLoginServer}'
    authentication: {
      method: 'SystemAssignedManagedIdentity'
      systemAssignedManagedIdentitySettings: {
        audience: 'https://containerregistry.azure.net'
      }
    }
  }
  dependsOn: [pull]
}
resource wasm 'Microsoft.IoTOperations/instances/dataflowProfiles/dataflowGraphs@2026-10-01' = if (enableWasm) {
  parent: profile
  name: 'rule-wasm'
  extendedLocation: extendedLocation
  properties: {
    mode: 'Enabled'
    nodes: [
      mqttSource([
        '${house}/${cfg.dusk.sensor}'
        '${house}/${cfg.cold.sensor}'
        '${house}/${cfg.targets.wasm.dusk}'
        '${house}/${cfg.targets.wasm.cold}'
      ])
      {
        name: 'rules'
        nodeType: 'Graph'
        graphSettings: {
          registryEndpointRef: registry.name
          artifact: 'lab/graph-houserules:${wasmTag}'
          configuration: [
            { key: 'rules', value: loadTextContent('../../rules/house-rules.json') }
            { key: 'engine', value: 'wasm' }
          ]
        }
      }
      mqttSink('\${outputTopic}') // the operator sets the topic: <device>/set
    ]
    nodeConnections: [
      { from: { name: 'in' }, to: { name: 'rules' } }
      { from: { name: 'rules' }, to: { name: 'out' } }
    ]
  }
}

// ---------- engine `cloud`: the way up ----------
resource cloudUp 'Microsoft.IoTOperations/instances/dataflowProfiles/dataflowGraphs@2026-10-01' = if (enableCloudUp) {
  parent: profile
  name: 'rule-cloud-up-dusk'
  extendedLocation: extendedLocation
  properties: {
    mode: 'Enabled'
    nodes: [
      mqttSource([
        '${house}/${cfg.dusk.sensor}'
        '${house}/${cfg.targets.cloud.dusk}'
      ])
      mapNode('then', [
        { inputs: ['$metadata.topic'], output: 'topic' }
        { inputs: ['$metadata.topic'], output: 'edgeTime', expression: 'now()' }
        { inputs: ['last_seen'], output: 'last_seen' }
        { inputs: ['${cfg.dusk.field} ?? null'], output: cfg.dusk.field }
        { inputs: ['state ?? null'], output: 'state' }
        { inputs: ['brightness ?? null'], output: 'brightness' }
      ])
      {
        name: 'out'
        nodeType: 'Destination'
        destinationSettings: { endpointRef: 'eventhubs', dataDestination: 'rules' }
      }
    ]
    nodeConnections: [
      { from: { name: 'in' }, to: { name: 'then' } }
      { from: { name: 'then' }, to: { name: 'out' } }
    ]
  }
}
resource cloudUpCold 'Microsoft.IoTOperations/instances/dataflowProfiles/dataflows@2026-10-01' = if (enableCloudUp) {
  parent: profile
  name: 'rule-cloud-up-cold'
  extendedLocation: extendedLocation
  properties: {
    mode: 'Enabled'
    operations: [
      {
        operationType: 'Source'
        sourceSettings: { endpointRef: 'default', dataSources: ['${house}/${cfg.cold.sensor}', '${house}/${cfg.targets.cloud.cold}'] }
      }
      {
        operationType: 'BuiltInTransformation'
        builtInTransformationSettings: {
          map: [
            { inputs: ['$metadata.topic'], output: 'topic' }
            { inputs: ['last_seen'], output: 'edgeTime' } // the device's clock: a plain data flow has no now()
            { inputs: [cfg.cold.field], output: cfg.cold.field }
            { inputs: ['occupied_heating_setpoint'], output: 'occupied_heating_setpoint' }
          ]
        }
      }
      { operationType: 'Destination', destinationSettings: { endpointRef: 'eventhubs', dataDestination: 'rules' } }
    ]
  }
}
