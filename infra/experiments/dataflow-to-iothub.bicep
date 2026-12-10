// Part 5 EXPERIMENT (kept as evidence, not part of the lab): can an Azure IoT Operations data flow use IoT Hub's
// MQTT front end as a "custom MQTT broker" destination? Learn (data flow endpoints, 2026-11-11) lists no IoT Hub
// endpoint type; Event Grid MQTT and Event Hubs/Kafka are the documented cloud targets.
// IoT Hub's MQTT needs client id == device id AND username "<hub>.azure-devices.net/<device>/?api-version=...";
// the data flow endpoint generates its client id (prefix + data flow instance) and has no username field.
// Result: see docs/cli-only-steps.md (part 5) and the lab journal. Deploy with scripts/deploy.sh is NOT wired.
targetScope = 'resourceGroup'

param aioInstanceName string = 'aio-iot-lab-ne'
param customLocationName string = 'cl-iot-lab-edge01'
param iotHubHost string
@description('Kubernetes secret (azure-iot-operations) with client_cert.pem / client_key.pem for device aio-df.')
param x509SecretName string = 'iothub-aio-df'

resource instance 'Microsoft.IoTOperations/instances@2026-10-01' existing = {
  name: aioInstanceName
}
resource customLocation 'Microsoft.ExtendedLocation/customLocations@2021-08-31-preview' existing = {
  name: customLocationName
}
resource profile 'Microsoft.IoTOperations/instances/dataflowProfiles@2026-10-01' existing = {
  parent: instance
  name: 'default'
}

resource endpoint 'Microsoft.IoTOperations/instances/dataflowEndpoints@2026-10-01' = {
  parent: instance
  name: 'iothub-mqtt'
  extendedLocation: {
    name: customLocation.id
    type: 'CustomLocation'
  }
  properties: {
    endpointType: 'Mqtt'
    mqttSettings: {
      host: '${iotHubHost}:8883'
      protocol: 'Mqtt'
      clientIdPrefix: 'aio-df'
      qos: 1
      retain: 'Never'
      tls: {
        mode: 'Enabled'
      }
      authentication: {
        method: 'X509Certificate'
        x509CertificateSettings: {
          secretRef: x509SecretName
        }
      }
    }
  }
}

resource dataflow 'Microsoft.IoTOperations/instances/dataflowProfiles/dataflows@2026-10-01' = {
  parent: profile
  name: 'home-to-iothub'
  extendedLocation: {
    name: customLocation.id
    type: 'CustomLocation'
  }
  properties: {
    mode: 'Enabled'
    operations: [
      {
        operationType: 'Source'
        sourceSettings: {
          endpointRef: 'default'
          dataSources: ['lab/edge01/home/+/sensor/+/state']
        }
      }
      {
        operationType: 'Destination'
        destinationSettings: {
          endpointRef: endpoint.name
          dataDestination: 'devices/aio-df/messages/events/'
        }
      }
    ]
  }
}
