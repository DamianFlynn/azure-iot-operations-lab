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
@description('Site level of the MQTT topics.')
param site string = 'edge01'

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
  { name: 'onvif', endpointType: 'Microsoft.Onvif', settings: {} }
  {
    name: 'media'
    endpointType: 'Microsoft.Media'
    // Files: a local PVC (k8s/camera-sim/media-pvc.yaml) as the connector's "local shared" root. Mounting it is not
    // enough, localSharedPath turns it on. Every value is a string. Files live one hour here, not the default 30 days.
    settings: {
      persistentVolumeClaims: [
        { claimName: 'media-local', mountPath: '/local-shared' }
      ]
      additionalConfiguration: {
        localSharedPath: '/local-shared'
        localSharedSnapshotRetentionMinutes: '60'
        localSharedClipRetentionMinutes: '60'
        localSharedRetentionIntervalMinutes: '60'
      }
    }
  }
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
      managedConfigurationSettings: union(c.settings, {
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
      })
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

// What to take from it. The connector's discovered asset proposes every ONVIF device and media call as a management
// action too, including SystemReboot, SetSystemFactoryDefault and CreateUsers: "Import and create asset" brings them
// along unless you remove them. This asset has the events and nothing else.
resource cameraEvents 'Microsoft.DeviceRegistry/namespaces/assets@2026-04-01' = {
  parent: adrNamespace
  name: 'camera-sim-events'
  location: resourceGroup().location
  extendedLocation: extendedLocation
  properties: {
    displayName: 'SIMULATED camera: events'
    enabled: true
    deviceRef: {
      deviceName: camera.name
      endpointName: 'camera-sim-onvif'
    }
    eventGroups: [
      {
        name: 'Default'
        events: [for e in [
          { name: 'motion', source: 'CellMotionDetector/Motion' }
          { name: 'tamper', source: 'TamperDetector/Tamper' }
        ]: {
          name: e.name
          dataSource: e.source
          destinations: [
            {
              target: 'Mqtt'
              configuration: {
                topic: 'lab/${site}/cameras/camera-sim/events/${e.name}'
                qos: 'Qos1'
                retain: 'Never'
                ttl: 3600
              }
            }
          ]
        }]
      }
    ]
  }
}

// The video: a second device, because the media connector has its own endpoint type. The ONVIF connector discovers
// these addresses (four transports per profile), but on 1.5.45 the discovered device did not reach Azure, so the
// device is written by hand from what was discovered (docs/akri-cameras.md).
resource cameraMedia 'Microsoft.DeviceRegistry/namespaces/devices@2026-04-01' = {
  parent: adrNamespace
  name: 'camera-sim-media'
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
        'camera-sim-main': {
          endpointType: 'Microsoft.Media'
          address: 'rtsp://${cameraHost}:8554/main'
          authentication: {
            method: 'Anonymous'
          }
        }
      }
    }
  }
  dependsOn: [templates]
}

resource cameraVideo 'Microsoft.DeviceRegistry/namespaces/assets@2026-04-01' = {
  parent: adrNamespace
  name: 'camera-sim-video'
  location: resourceGroup().location
  extendedLocation: extendedLocation
  properties: {
    displayName: 'SIMULATED camera: snapshots and clips'
    enabled: true
    deviceRef: {
      deviceName: cameraMedia.name
      endpointName: 'camera-sim-main'
    }
    streams: [
      {
        name: 'snapshot-mqtt' // an image on the broker every 10 s
        streamConfiguration: string({ taskType: 'snapshot-to-mqtt', autostart: true, format: 'jpeg', snapshotsPerSecond: json('0.1') })
        destinations: [
          {
            target: 'Mqtt'
            configuration: {
              topic: 'lab/${site}/cameras/camera-sim/snapshot'
              qos: 'Qos1'
              retain: 'Never'
              ttl: 60
            }
          }
        ]
      }
      {
        name: 'snapshot-fs' // an image on the edge disk every minute
        streamConfiguration: string({ taskType: 'snapshot-to-fs', autostart: true, format: 'jpeg', snapshotsPerSecond: json('0.0167') })
        destinations: [
          { target: 'Storage', configuration: { path: '/local-shared/snapshots' } }
        ]
      }
      {
        name: 'clip-fs' // 30-second clips on the edge disk, back to back
        streamConfiguration: string({ taskType: 'clip-to-fs', autostart: true, format: 'mkv', duration: 30 })
        destinations: [
          { target: 'Storage', configuration: { path: '/local-shared/clips' } }
        ]
      }
    ]
  }
}
