// SSH over Azure Arc for the Arc-enabled server (part 1): the default connectivity endpoint and
// its SSH service configuration (port 22). Learn shows these as `az rest` PUTs; they are plain ARM
// extension resources, so Bicep can own them. Deploy AFTER the agent has created the machine.
targetScope = 'resourceGroup'

param arcMachineName string = 'edge01'
param sshPort int = 22
param location string = resourceGroup().location

@description('Object id of the user allowed to sign in over SSH with Entra ID (Virtual Machine Administrator Login on this RG). Empty = skip Entra SSH.')
param entraSshAdminPrincipalId string = ''

var vmAdminLoginRoleId = '1c0163c0-47e6-4577-8991-ea5c82e286e4' // Virtual Machine Administrator Login

resource machine 'Microsoft.HybridCompute/machines@2024-07-10' existing = {
  name: arcMachineName
}

resource endpoint 'Microsoft.HybridConnectivity/endpoints@2023-03-15' = {
  name: 'default'
  scope: machine
  properties: {
    type: 'default'
  }
}

resource sshConfig 'Microsoft.HybridConnectivity/endpoints/serviceConfigurations@2023-03-15' = {
  parent: endpoint
  name: 'SSH'
  properties: {
    serviceName: 'SSH'
    port: sshPort
  }
}

// Entra ID sign-in over SSH: the AADSSHLoginForLinux extension through the Arc agent
// (Learn shows `az connectedmachine extension create`; it is a plain ARM child resource).
module aadSshLogin 'br/public:avm/res/hybrid-compute/machine/extension:0.2.0' = if (!empty(entraSshAdminPrincipalId)) {
  name: 'arc-ssh-aadsshlogin'
  params: {
    arcMachineName: arcMachineName
    name: 'AADSSHLogin'
    location: location
    publisher: 'Microsoft.Azure.ActiveDirectory'
    type: 'AADSSHLoginForLinux'
    typeHandlerVersion: '1.0'
    autoUpgradeMinorVersion: true
    enableAutomaticUpgrade: true
    enableTelemetry: false
  }
}

// Owner/Contributor do NOT grant Entra SSH login; this data-action role does. RG scope, as Learn
// recommends. AVM rg-scope module; the name is kept so the existing assignment is not recreated.
module vmAdminLogin 'br/public:avm/res/authorization/role-assignment/rg-scope:0.1.1' = if (!empty(entraSshAdminPrincipalId)) {
  name: 'arc-ssh-vm-admin-login'
  params: {
    name: guid(resourceGroup().id, entraSshAdminPrincipalId, vmAdminLoginRoleId)
    principalId: entraSshAdminPrincipalId
    principalType: 'User'
    roleDefinitionIdOrName: vmAdminLoginRoleId
    description: 'Entra ID SSH to the Arc lab server'
    enableTelemetry: false
  }
}
