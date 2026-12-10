// Lab resources for the Azure IoT Operations blog series, deployed into rg-iot-lab-ne.
// One Ubuntu 24.04 VM standing in for an edge server, its network, a Key Vault for
// lab secrets, a capped Log Analytics workspace, and the Arc onboarding identity.
targetScope = 'resourceGroup'

param location string = resourceGroup().location

@description('Public IPv4 address allowed to SSH to the VM. Empty string = no inbound rule at all (the state after `az ssh arc` is proven).')
param sshAllowedSourceIp string = ''

@description('SSH public key for the lab admin user.')
param sshPublicKey string

param adminUsername string = 'labadmin'

@allowed(['Standard_D8s_v5', 'Standard_D8as_v5'])
param vmSize string = 'Standard_D8s_v5'

@description('Object id of the person who manages lab secrets (Key Vault Secrets Officer).')
param vaultAdminPrincipalId string

@description('Attach the public IP to the NIC. In a private subnet (defaultOutboundAccess false) the public IP is also the VM\'s only outbound path.')
param attachPublicIp bool = true

@description('Create the Entra application + service principal used once to onboard the Arc agent.')
param deployArcOnboardingIdentity bool = true

param expires string = '2027-03-05'

var tags = {
  purpose: 'blog-lab'
  series: 'azure-iot-operations'
  expires: expires
  owner: 'damian'
  'managed-by': 'bicep'
}
var nameSuffix = 'iot-lab-ne'
var kvName = 'kv-iotlab-${take(uniqueString(resourceGroup().id), 8)}'

module nsg 'br/public:avm/res/network/network-security-group:0.5.4' = {
  name: 'lab-nsg'
  params: {
    name: 'nsg-${nameSuffix}'
    location: location
    tags: tags
    enableTelemetry: false
    securityRules: empty(sshAllowedSourceIp)
      ? []
      : [
          {
            name: 'allow-ssh-from-operator'
            properties: {
              priority: 100
              direction: 'Inbound'
              access: 'Allow'
              protocol: 'Tcp'
              sourceAddressPrefix: '${sshAllowedSourceIp}/32'
              sourcePortRange: '*'
              destinationAddressPrefix: '*'
              destinationPortRange: '22'
            }
          }
        ]
  }
}

module vnet 'br/public:avm/res/network/virtual-network:0.10.2' = {
  name: 'lab-vnet'
  params: {
    name: 'vnet-${nameSuffix}'
    location: location
    tags: tags
    enableTelemetry: false
    addressPrefixes: ['10.50.0.0/24']
    subnets: [
      {
        name: 'snet-edge'
        addressPrefix: '10.50.0.0/26'
        networkSecurityGroupResourceId: nsg.outputs.resourceId
        // Private subnet (the platform default for new VNets): outbound only through the public IP.
        defaultOutboundAccess: false
      }
    ]
  }
}

module pip 'br/public:avm/res/network/public-ip-address:0.13.0' = {
  name: 'lab-pip'
  params: {
    name: 'pip-${nameSuffix}-edge01'
    location: location
    tags: tags
    enableTelemetry: false
    skuName: 'Standard'
    publicIPAllocationMethod: 'Static'
    availabilityZones: []
  }
}

module vm 'br/public:avm/res/compute/virtual-machine:0.23.0' = {
  name: 'lab-vm'
  params: {
    name: 'vm-${nameSuffix}-edge01'
    computerName: 'edge01'
    location: location
    tags: tags
    enableTelemetry: false
    osType: 'Linux'
    vmSize: vmSize
    availabilityZone: -1
    securityType: 'TrustedLaunch'
    secureBootEnabled: true
    vTpmEnabled: true
    encryptionAtHost: false
    imageReference: {
      publisher: 'Canonical'
      offer: 'ubuntu-24_04-lts'
      sku: 'server'
      version: 'latest'
    }
    osDisk: {
      diskSizeGB: 128
      caching: 'ReadWrite'
      deleteOption: 'Delete'
      managedDisk: {
        storageAccountType: 'Premium_LRS'
      }
    }
    adminUsername: adminUsername
    disablePasswordAuthentication: true
    publicKeys: [
      {
        keyData: sshPublicKey
        path: '/home/${adminUsername}/.ssh/authorized_keys'
      }
    ]
    // Managed boot diagnostics: keeps the serial console usable after the guest agent is disabled.
    bootDiagnostics: true
    nicConfigurations: [
      {
        nicSuffix: '-nic-01'
        deleteOption: 'Delete'
        ipConfigurations: [
          {
            name: 'ipconfig01'
            subnetResourceId: vnet.outputs.subnetResourceIds[0]
            pipConfiguration: attachPublicIp
              ? {
                  publicIPAddressResourceId: pip.outputs.resourceId
                }
              : null
          }
        ]
      }
    ]
    // Built-in auto-shutdown (Microsoft.DevTestLab/schedules); works without the guest agent.
    autoShutdownConfig: {
      status: 'Enabled'
      timeZone: 'GMT Standard Time' // Windows time zone id for Europe/Dublin
      dailyRecurrenceTime: '1900'
    }
  }
}

module kv 'br/public:avm/res/key-vault/vault:0.15.0' = {
  name: 'lab-kv'
  params: {
    name: kvName
    location: location
    tags: tags
    enableTelemetry: false
    sku: 'standard'
    enableRbacAuthorization: true
    enablePurgeProtection: false // lab: let teardown purge the vault
    softDeleteRetentionInDays: 7
    enableVaultForDeployment: false
    enableVaultForDiskEncryption: false
    enableVaultForTemplateDeployment: false
    publicNetworkAccess: 'Enabled'
    roleAssignments: [
      {
        principalId: vaultAdminPrincipalId
        principalType: 'User'
        roleDefinitionIdOrName: 'Key Vault Secrets Officer'
      }
    ]
  }
}

module law 'br/public:avm/res/operational-insights/workspace:0.16.2' = {
  name: 'lab-law'
  params: {
    name: 'law-${nameSuffix}'
    location: location
    tags: tags
    enableTelemetry: false
    skuName: 'PerGB2018'
    dailyQuotaGb: '1'
    dataRetention: 30
  }
}

module arcOnboarding 'arc-onboarding.bicep' = if (deployArcOnboardingIdentity) {
  name: 'lab-arc-onboarding'
}

output vmResourceId string = vm.outputs.resourceId
output publicIpAddress string = pip.outputs.ipAddress
output keyVaultName string = kv.outputs.name
output logAnalyticsWorkspaceId string = law.outputs.resourceId
output arcOnboardingAppId string = deployArcOnboardingIdentity ? arcOnboarding!.outputs.appId : ''
