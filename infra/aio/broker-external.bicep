// Part 4: a broker listener for clients OUTSIDE the cluster (lab session 3).
// Learn, read 2026-12-10: "Secure MQTT broker communication by using BrokerListener" (updated 2026-09-23),
// "Configure MQTT broker authentication" (2026-09-23), "Configure MQTT broker authorization" (2026-10-30).
//
//  - BrokerAuthentication `authn-external`: X.509 client certificates chained to the lab's device CA
//    (ConfigMap `lab-client-ca`, created by scripts/broker-pki.sh BEFORE this layer: the broker
//    reconciles silently into a broken listener if the ConfigMap is missing) and Kubernetes service
//    account tokens with an audience of their own, so a token minted for the internal listener
//    (`aio-internal`) is not accepted here.
//  - BrokerAuthorization `authz-external`: allow-only rules. Devices may connect only with a client id
//    equal to their certificate CN, publish only their own telemetry topic and subscribe only to their
//    own command topic. Readers (a service account annotated aio-broker-auth/role=reader) may only
//    subscribe.
//  - BrokerListener `lab-external`: service type LoadBalancer, port 8883, TLS from the cert-manager
//    ClusterIssuer AIO ships (azure-iot-operations-aio-certificate-issuer). On K3s the LoadBalancer is
//    ServiceLB (klipper): the node's own address, no Azure load balancer and no public IP.
//
// The default listener (ClusterIp 18883) is left untouched, as Learn asks.
targetScope = 'resourceGroup'

param aioInstanceName string = 'aio-iot-lab-ne'
param customLocationName string = 'cl-iot-lab-edge01'
@description('Node address on the lab subnet that ServiceLB publishes; goes into the server certificate SANs.')
param nodeIp string = '10.50.0.4'
@description('ConfigMap (azure-iot-operations namespace) holding the trusted device CA in PEM. RFC 1123 name.')
param trustedClientCaConfigMap string = 'lab-client-ca'
@description('Subject of the device CA as the broker writes it ("CN = ..."). A single RDN avoids any doubt about RDN order.')
param deviceCaSubject string = 'CN = iot-lab device CA'
@description('Site attribute given to every certificate issued by the device CA.')
param site string = 'edge01'
param port int = 8883
@description('Audience a service account token must carry to use this listener.')
param satAudience string = 'lab-external-mqtt'

resource instance 'Microsoft.IoTOperations/instances@2026-10-01' existing = {
  name: aioInstanceName
}

resource customLocation 'Microsoft.ExtendedLocation/customLocations@2021-08-31-preview' existing = {
  name: customLocationName
}

resource broker 'Microsoft.IoTOperations/instances/brokers@2026-10-01' existing = {
  parent: instance
  name: 'default'
}

var extendedLocation = {
  name: customLocation.id
  type: 'CustomLocation'
}

resource authn 'Microsoft.IoTOperations/instances/brokers/authentications@2026-10-01' = {
  parent: broker
  name: 'authn-external'
  extendedLocation: extendedLocation
  properties: {
    authenticationMethods: [
      {
        method: 'X509'
        x509Settings: {
          trustedClientCaCert: trustedClientCaConfigMap
          authorizationAttributes: {
            // Part 5: the home broker's bridge. A leaf match wins over the CA match (Learn: matching starts at
            // the leaf and stops at the first match), so home-bridge gets role=bridge, not role=device.
            homebridge: {
              subject: 'CN = home-bridge'
              attributes: {
                role: 'bridge'
                site: site
              }
            }
            // Parts 7 and 8: Node-RED, the site gateway that polls the (simulated) inverter over Modbus and publishes it.
            nodered: {
              subject: 'CN = nodered'
              attributes: {
                role: 'gateway'
                site: site
              }
            }
            // Parts 7 and 8: the Telegraf exporter that turns solar telemetry into Prometheus metrics (subscribe only).
            telegraf: {
              subject: 'CN = telegraf'
              attributes: {
                role: 'metrics'
                site: site
              }
            }
            deviceca: {
              subject: deviceCaSubject
              attributes: {
                role: 'device'
                site: site
              }
            }
          }
        }
      }
      {
        method: 'ServiceAccountToken'
        serviceAccountTokenSettings: {
          audiences: [satAudience]
        }
      }
    ]
  }
}

resource authz 'Microsoft.IoTOperations/instances/brokers/authorizations@2026-10-01' = {
  parent: broker
  name: 'authz-external'
  extendedLocation: extendedLocation
  properties: {
    authorizationPolicies: {
      cache: 'Enabled'
      rules: [
        {
          // X.509 devices: the username is the certificate CN, which the broker verified.
          principals: {
            attributes: [
              {
                role: 'device'
              }
            ]
          }
          brokerResources: [
            {
              method: 'Connect'
              clientIds: ['{principal.username}'] // no session takeover: client id must equal the CN
            }
            {
              method: 'Publish'
              topics: ['lab/{principal.attributes.site}/{principal.username}/telemetry']
            }
            {
              method: 'Subscribe'
              topics: ['lab/{principal.attributes.site}/{principal.username}/commands']
            }
          ]
        }
        {
          // Part 5: a home broker bridged in (Mosquitto). It speaks for many home devices, so it gets a subtree:
          // ESPHome-style state and availability topics out, command topics in. Client id must equal the CN.
          principals: {
            attributes: [
              {
                role: 'bridge'
              }
            ]
          }
          brokerResources: [
            {
              method: 'Connect'
              clientIds: ['{principal.username}']
            }
            {
              method: 'Publish'
              topics: [
                'lab/{principal.attributes.site}/home/+/+/+/state'
                'lab/{principal.attributes.site}/home/+/status'
                // Part 9 (house, step 0): Zigbee2MQTT topics as the house publishes them
                'lab/{principal.attributes.site}/house/zigbee2mqtt/#'
                // Step 6: C-Bus (cbus2-mqtt) state and trigger events
                'lab/{principal.attributes.site}/house/cbus/#'
              ]
            }
            {
              method: 'Subscribe'
              topics: [
                'lab/{principal.attributes.site}/home/+/+/+/command'
                // Step 4: cloud-to-device commands for Zigbee2MQTT devices, this shape only
                'lab/{principal.attributes.site}/house/zigbee2mqtt/+/set'
                // Step 6: C-Bus group switch and level, these two shapes only
                'lab/{principal.attributes.site}/house/cbus/light/+/+/set'
                'lab/{principal.attributes.site}/house/cbus/light/+/+/brightness/set'
              ]
            }
          ]
        }
        {
          // Service accounts annotated aio-broker-auth/role=operator: send commands to home devices, read all.
          principals: {
            attributes: [
              {
                role: 'operator'
              }
            ]
          }
          brokerResources: [
            {
              method: 'Connect'
            }
            {
              method: 'Publish'
              // + the state store request topic (session 7a: loads the enrichment dataset, tools/mqtt5_probe.py)
              topics: ['lab/+/home/+/+/+/command', 'statestore/v1/FA9AE35F-2F64-47CD-9BFF-08E2B32A0FE8/command/invoke']
            }
            {
              method: 'Subscribe'
              topics: ['lab/#', 'clients/{principal.clientId}/services/statestore/#']
            }
          ]
          // Reference datasets for data flow enrichment, and nothing else in the state store.
          stateStoreResources: [
            {
              method: 'ReadWrite'
              keyType: 'Pattern'
              keys: ['lab_*']
            }
          ]
        }
        {
          // Parts 7 and 8: the gateway (Node-RED) publishes only under its site's solar tree; client id = CN.
          principals: {
            attributes: [
              {
                role: 'gateway'
              }
            ]
          }
          brokerResources: [
            {
              method: 'Connect'
              clientIds: ['{principal.username}']
            }
            {
              method: 'Publish'
              // + part 10 (house step 3): the house stream after the change-only filter (nodered/, "House: change-only")
              // + automations (docs/automations.md): commands to the two devices its rules drive, by name, no wildcard
              topics: [
                'lab/{principal.attributes.site}/solar/#'
                'lab/{principal.attributes.site}/house-edge/#'
                'lab/{principal.attributes.site}/house/zigbee2mqtt/light-01/set'
                'lab/{principal.attributes.site}/house/zigbee2mqtt/thermostat-trv-01/set'
              ]
            }
            {
              method: 'Subscribe'
              topics: ['lab/{principal.attributes.site}/house/#']
            }
          ]
        }
        {
          // Parts 7 and 8: the metrics exporter (Telegraf) only subscribes; client id = CN.
          principals: {
            attributes: [
              {
                role: 'metrics'
              }
            ]
          }
          brokerResources: [
            {
              method: 'Connect'
              clientIds: ['{principal.username}']
            }
            {
              method: 'Subscribe'
              // + camera events, not the snapshots (they are on lab/<site>/cameras/<camera>/snapshot)
              topics: ['lab/{principal.attributes.site}/solar/#', 'lab/{principal.attributes.site}/cameras/+/events/+']
            }
          ]
        }
        {
          // Service accounts annotated aio-broker-auth/role=reader: read-only.
          principals: {
            attributes: [
              {
                role: 'reader'
              }
            ]
          }
          brokerResources: [
            {
              method: 'Connect'
            }
            {
              method: 'Subscribe'
              topics: ['lab/#']
            }
          ]
        }
      ]
    }
  }
}

resource listener 'Microsoft.IoTOperations/instances/brokers/listeners@2026-10-01' = {
  parent: broker
  name: 'lab-external'
  extendedLocation: extendedLocation
  properties: {
    serviceType: 'LoadBalancer'
    ports: [
      {
        port: port
        protocol: 'Mqtt'
        authenticationRef: authn.name
        authorizationRef: authz.name
        tls: {
          mode: 'Automatic'
          certManagerCertificateSpec: {
            issuerRef: {
              name: 'azure-iot-operations-aio-certificate-issuer'
              kind: 'ClusterIssuer'
              group: 'cert-manager.io'
            }
            privateKey: {
              algorithm: 'Ec256'
              rotationPolicy: 'Always'
            }
            san: {
              dns: ['lab-external', 'lab-external.azure-iot-operations.svc.cluster.local', 'localhost']
              ip: [nodeIp, '127.0.0.1']
            }
          }
        }
      }
    ]
  }
}

output listenerName string = listener.name
