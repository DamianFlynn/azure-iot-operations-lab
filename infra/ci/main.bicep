// CI identity for GitHub Actions (OIDC, no secret): a user-assigned managed identity with federated
// credentials for this repository's main branch and its pull requests, and the least roles the
// Bicep layers need. Deployed ONCE by a human Owner (it grants roles); CI never deploys this file.
//   az deployment sub create -l northeurope -f infra/ci/main.bicep -p githubRepository=<owner>/<repo> \
//     githubOwnerId=<id> githubRepositoryId=<id>
targetScope = 'subscription'

param location string = 'northeurope'
param resourceGroupName string = 'rg-iot-lab-ne'
@description('owner/repo of the GitHub repository allowed to sign in.')
param githubRepository string
param identityName string = 'id-iot-lab-github-ci'
@description('GitHub numeric owner id (gh api users/<owner> --jq .id). GitHub now issues OIDC subjects with immutable ids: repo:<owner>@<ownerId>/<repo>@<repoId>:... Leave empty for the classic repo:<owner>/<repo>:... form.')
param githubOwnerId string = ''
@description('GitHub numeric repository id (gh api repos/<owner>/<repo> --jq .id).')
param githubRepositoryId string = ''

// What the subscription-scope landing-zone deployment truly needs:
//  - run deployments at subscription scope (incl. what-if), read the resource group;
//  - write the subscription budget (Cost Management Contributor covers Microsoft.Consumption/*).
// Updating the existing resource group's tags is covered by Contributor on the resource group itself.
resource subDeployer 'Microsoft.Authorization/roleDefinitions@2022-04-01' = {
  name: guid(subscription().id, 'iot-lab-subscription-deployer')
  properties: {
    roleName: 'IoT lab subscription deployer'
    description: 'Run subscription-scope deployments and what-if for the IoT blog lab landing zone.'
    type: 'CustomRole'
    assignableScopes: [subscription().id]
    permissions: [
      {
        actions: [
          'Microsoft.Resources/deployments/*'
          'Microsoft.Resources/subscriptions/read'
          'Microsoft.Resources/subscriptions/resourceGroups/read'
          'Microsoft.Resources/subscriptions/operationresults/read'
        ]
        notActions: []
      }
    ]
  }
}

module identity 'identity.bicep' = {
  name: 'ci-identity'
  scope: resourceGroup(resourceGroupName)
  params: {
    location: location
    identityName: identityName
    githubRepository: githubRepository
    githubOwnerId: githubOwnerId
    githubRepositoryId: githubRepositoryId
  }
}

var costManagementContributor = '434105ed-43f6-45c7-a02f-909b2ba83430'

// The custom role definition above is hand-written: no AVM role-definition module is published (MCR, 2026-12-10).
module subDeployerAssignment 'br/public:avm/res/authorization/role-assignment/sub-scope:0.1.1' = {
  name: 'ci-sub-deployer'
  params: {
    name: guid(subscription().id, identityName, 'iot-lab-subscription-deployer')
    principalId: identity.outputs.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionIdOrName: subDeployer.id
    description: 'GitHub CI: landing-zone deployment'
    location: location
    enableTelemetry: false
  }
}

module costAssignment 'br/public:avm/res/authorization/role-assignment/sub-scope:0.1.1' = {
  name: 'ci-sub-cost'
  params: {
    name: guid(subscription().id, identityName, costManagementContributor)
    principalId: identity.outputs.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionIdOrName: costManagementContributor
    description: 'GitHub CI: subscription budget'
    location: location
    enableTelemetry: false
  }
}

output clientId string = identity.outputs.clientId
output principalId string = identity.outputs.principalId
