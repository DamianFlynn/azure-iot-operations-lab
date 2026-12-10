// Resource-group part of the CI identity: the managed identity, its two federated credentials,
// Contributor on the lab resource group, and Role Based Access Control Administrator on the resource
// group CONDITIONED to the roles the lab templates assign (nothing else can be granted).
targetScope = 'resourceGroup'

param location string
param identityName string
param githubRepository string
param githubOwnerId string = ''
param githubRepositoryId string = ''

var owner = split(githubRepository, '/')[0]
var repo = split(githubRepository, '/')[1]
// Immutable-id subject (what GitHub issued for this repository, 2026-12-10) or the classic one.
var subjectPrefix = empty(githubOwnerId) ? 'repo:${githubRepository}' : 'repo:${owner}@${githubOwnerId}/${repo}@${githubRepositoryId}'

resource ci 'Microsoft.ManagedIdentity/userAssignedIdentities@2024-11-30' = {
  name: identityName
  location: location
  tags: {
    purpose: 'blog-lab'
    series: 'azure-iot-operations'
    'managed-by': 'bicep'
  }
}

// GitHub OIDC subjects: pushes to main, and pull requests (same-repo only: GitHub doesn't issue
// OIDC tokens to workflows from forks).
resource ficMain 'Microsoft.ManagedIdentity/userAssignedIdentities/federatedIdentityCredentials@2024-11-30' = {
  parent: ci
  name: 'github-main'
  properties: {
    issuer: 'https://token.actions.githubusercontent.com'
    subject: '${subjectPrefix}:ref:refs/heads/main'
    audiences: ['api://AzureADTokenExchange']
  }
}

resource ficPr 'Microsoft.ManagedIdentity/userAssignedIdentities/federatedIdentityCredentials@2024-11-30' = {
  parent: ci
  name: 'github-pull-request'
  properties: {
    issuer: 'https://token.actions.githubusercontent.com'
    subject: '${subjectPrefix}:pull_request'
    audiences: ['api://AzureADTokenExchange']
  }
  dependsOn: [ficMain] // federated credentials on one identity can't be written concurrently
}

var contributor = 'b24988ac-6180-42a0-ab88-20f7382dd24c'
var rbacAdmin = 'f58310d9-a9f6-439a-9e8d-f62e7b41a168'
// Roles the lab templates assign: Key Vault Secrets Officer, Azure Connected Machine Onboarding,
// Virtual Machine Administrator Login, Grafana Admin, Monitoring Data Reader, Monitoring Reader,
// Storage Blob Data Contributor.
var assignable = 'b86a8fe4-44ce-4948-aee5-eccb2c155cd7, b64e21ea-ac4e-4cdf-9dc9-5b892992bee7, 1c0163c0-47e6-4577-8991-ea5c82e286e4, 22926164-76b3-42b3-bc55-97df8dab3e41, b0d8363b-8ddd-447d-831f-62ca05bff136, 43d0d8ad-25c7-4714-9337-8ba259a9fe05, ba92f5b4-2d11-453d-a403-e96b0029c9fe'

resource rgContributor 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(resourceGroup().id, identityName, contributor)
  properties: {
    principalId: ci.properties.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', contributor)
    description: 'GitHub CI: lab resources'
  }
}

resource rgRbacAdmin 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(resourceGroup().id, identityName, rbacAdmin)
  properties: {
    principalId: ci.properties.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', rbacAdmin)
    description: 'GitHub CI: only the role assignments the lab templates write'
    conditionVersion: '2.0'
    condition: '((!(ActionMatches{\'Microsoft.Authorization/roleAssignments/write\'})) OR (@Request[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {${assignable}})) AND ((!(ActionMatches{\'Microsoft.Authorization/roleAssignments/delete\'})) OR (@Resource[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {${assignable}}))'
  }
}

output clientId string = ci.properties.clientId
output principalId string = ci.properties.principalId
