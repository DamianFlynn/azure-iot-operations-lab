// Akri connectors: the ONVIF and media connector templates, and the SIMULATED camera as a device in Device Registry.
// Learn, read 2026-12-12: Create and manage connector template instances (updated 2026-11-11), Connector for ONVIF
// (2026-07-31), Media connector (2026-11-11), Media connector storage and retention (2026-11-18).
// A template on its own runs nothing: the Akri operator starts a connector pod when a device with a matching
// inbound endpoint type exists. Needs the edge online (custom-location writes) and `az iot ops enable-rsync` once.
targetScope = 'resourceGroup'

param aioInstanceName string = 'aio-iot-lab-ne'
param customLocationName string = 'cl-iot-lab-edge01'
param adrNamespaceName string = 'adr-iot-lab-ne'
@description('Connector image and metadata version. 1.5.x goes with Azure IoT Operations 1.5.')
param connectorVersion string = '1.5.1'
@description('Service name of the simulated camera (k8s/camera-sim).')
param cameraHost string = 'camera-sim.lab-apps.svc.cluster.local'

resource instance 'Microsoft.IoTOperations/instances@2026-10-01' existing = {
  name: aioInstanceName
}
resource customLocation 'Microsoft.ExtendedLocation/customLocations@2021-08-31-preview' existing = {
  name: customLocationName
}
resource adrNamespace 'Microsoft.DeviceRegistry/namespaces@2026-04-01' existing = {
  name: adrNamespaceName
}
var extendedLocation = {
  name: customLocation.id
  type: 'CustomLocation'
}
var connectors = [
  { name: 'onvif', endpointType: 'Microsoft.Onvif' }
  { name: 'media', endpointType: 'Microsoft.Media' }
]

resource templates 'Microsoft.IoTOperations/instances/akriConnectorTemplates@2026-10-01' = [for c in connectors: {
  parent: instance
  name: 'lab-${c.name}'
  extendedLocation: extendedLocation
  properties: {
    aioMetadata: {
      aioMinVersion: '1.3.38'
    }
    connectorMetadataRef: 'mcr.microsoft.com/azureiotoperations/akri-connectors/${c.name}-metadata:${connectorVersion}'
    deviceInboundEndpointTypes: [
      { endpointType: c.endpointType }
    ]
    diagnostics: {
      logs: {
        level: 'info'
      }
    }
    runtimeConfiguration: {
      runtimeConfigurationType: 'ManagedConfiguration'
      managedConfigurationSettings: {
        managedConfigurationType: 'ImageConfiguration'
        imageConfigurationSettings: {
          imageName: 'azureiotoperations/akri-connectors/${c.name}'
          registrySettings: {
            registrySettingsType: 'ContainerRegistry'
            containerRegistrySettings: {
              registry: 'mcr.microsoft.com'
            }
          }
          replicas: 1
          tagDigestSettings: {
            tagDigestType: 'Tag'
            tag: connectorVersion
          }
        }
      }
    }
  }
}]

// The camera as you would first know it: one address, its ONVIF device service. Everything else is discovered.
// Endpoint names in lower case: upper case breaks the health sync (Learn, Known issues, issue 0202).
resource camera 'Microsoft.DeviceRegistry/namespaces/devices@2026-04-01' = {
  parent: adrNamespace
  name: 'camera-sim'
  location: resourceGroup().location
  extendedLocation: extendedLocation
  properties: {
    enabled: true
    manufacturer: 'Lab'
    model: 'SIMULATED camera'
    endpoints: {
      outbound: {
        assigned: {}
      }
      inbound: {
        'camera-sim-onvif': {
          endpointType: 'Microsoft.Onvif'
          address: 'http://${cameraHost}:8000/onvif/device_service'
          authentication: {
            method: 'Anonymous'
          }
        }
      }
    }
  }
  dependsOn: [templates]
}
