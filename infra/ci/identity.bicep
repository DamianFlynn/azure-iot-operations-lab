// Resource-group part of the CI identity (AVM identity + AVM role-assignment modules): the managed identity, its two federated credentials,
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

// AVM user-assigned identity with its federated credentials (written one at a time: @batchSize(1)).
// GitHub OIDC subjects: pushes to main, and pull requests (same-repo only: GitHub doesn't issue
// OIDC tokens to workflows from forks).
module ci 'br/public:avm/res/managed-identity/user-assigned-identity:0.6.0' = {
  name: 'ci-uami'
  params: {
    name: identityName
    location: location
    enableTelemetry: false
    tags: {
      purpose: 'blog-lab'
      series: 'azure-iot-operations'
      'managed-by': 'bicep'
    }
    federatedIdentityCredentials: [
      {
        name: 'github-main'
        issuer: 'https://token.actions.githubusercontent.com'
        subject: '${subjectPrefix}:ref:refs/heads/main'
        audiences: ['api://AzureADTokenExchange']
      }
      {
        name: 'github-pull-request'
        issuer: 'https://token.actions.githubusercontent.com'
        subject: '${subjectPrefix}:pull_request'
        audiences: ['api://AzureADTokenExchange']
      }
    ]
  }
}

var contributor = 'b24988ac-6180-42a0-ab88-20f7382dd24c'
var rbacAdmin = 'f58310d9-a9f6-439a-9e8d-f62e7b41a168'
// Roles the lab templates assign: Key Vault Secrets Officer, Azure Connected Machine Onboarding,
// Virtual Machine Administrator Login, Grafana Admin, Monitoring Data Reader, Monitoring Reader,
// Storage Blob Data Contributor, AcrPull; data flows (session 5): Azure Event Hubs Data Sender and Receiver,
// EventGrid TopicSpaces Publisher and Subscriber, Storage Blob Data Reader (operator reads the Delta table).
var assignable = 'b86a8fe4-44ce-4948-aee5-eccb2c155cd7, b64e21ea-ac4e-4cdf-9dc9-5b892992bee7, 1c0163c0-47e6-4577-8991-ea5c82e286e4, 22926164-76b3-42b3-bc55-97df8dab3e41, b0d8363b-8ddd-447d-831f-62ca05bff136, 43d0d8ad-25c7-4714-9337-8ba259a9fe05, ba92f5b4-2d11-453d-a403-e96b0029c9fe, 7f951dda-4ed3-4680-a7ca-43fe172d538d, 2b629674-e913-4c01-ae53-ef4638d8f975, a638d3c7-ab3a-418d-83e6-5f17a39d4fde, a12b0b94-b317-4dcd-84a8-502ce99884c6, 4b0f2fd7-60b4-4eca-896f-4435034f8bf5, 2a2b9908-6ea1-4ae2-8e65-a410df84e7d1'

module rgContributor 'br/public:avm/res/authorization/role-assignment/rg-scope:0.1.1' = {
  name: 'ci-rg-contributor'
  params: {
    name: guid(resourceGroup().id, identityName, contributor)
    principalId: ci.outputs.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionIdOrName: contributor
    description: 'GitHub CI: lab resources'
    enableTelemetry: false
  }
}

module rgRbacAdmin 'br/public:avm/res/authorization/role-assignment/rg-scope:0.1.1' = {
  name: 'ci-rg-rbac-admin'
  params: {
    name: guid(resourceGroup().id, identityName, rbacAdmin)
    principalId: ci.outputs.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionIdOrName: rbacAdmin
    description: 'GitHub CI: only the role assignments the lab templates write'
    conditionVersion: '2.0'
    condition: '((!(ActionMatches{\'Microsoft.Authorization/roleAssignments/write\'})) OR (@Request[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {${assignable}})) AND ((!(ActionMatches{\'Microsoft.Authorization/roleAssignments/delete\'})) OR (@Resource[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {${assignable}}))'
    enableTelemetry: false
  }
}

output clientId string = ci.outputs.clientId
output principalId string = ci.outputs.principalId
