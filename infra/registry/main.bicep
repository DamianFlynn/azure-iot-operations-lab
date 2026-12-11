// Container registry for images built in the series (lab session 3).
// Module sources: AVM container-registry/registry and managed-identity/user-assigned-identity.
// The IVS pattern avm/ptn/lz/container-registry (0.3.0) was evaluated and not used: it deploys at
// subscription scope into its own resource group, hard-codes a CanNotDelete lock, exposes no outputs
// and no role-assignment input (docs/module-sources.md, "gaps").
//
// Pull from the Arc-enabled K3s cluster WITHOUT an admin user or a long-lived secret:
// the msi-acrpull controller (github.com/Azure/msi-acrpull) exchanges a Kubernetes service-account
// token for an Entra token through the federated credential below (the cluster's Arc OIDC issuer),
// then for a short-lived ACR token, and keeps a refreshed imagePullSecret.
targetScope = 'resourceGroup'

param location string = resourceGroup().location
param expires string = '2027-03-12'
@description('OIDC issuer URL of the Arc-enabled cluster (az connectedk8s show --query oidcIssuerProfile.issuerUrl).')
param clusterOidcIssuerUrl string
@description('Namespace and service account allowed to pull (the AcrPullBinding\'s workload-identity service account).')
param pullNamespace string = 'lab-apps'
param pullServiceAccount string = 'acr-pull'

var tags = {
  purpose: 'blog-lab'
  series: 'azure-iot-operations'
  expires: expires
  owner: 'damian'
  'managed-by': 'bicep'
}
var acrPull = '7f951dda-4ed3-4680-a7ca-43fe172d538d'

module pullIdentity 'br/public:avm/res/managed-identity/user-assigned-identity:0.6.0' = {
  name: 'reg-pull-identity'
  params: {
    name: 'id-iot-lab-acrpull'
    location: location
    tags: tags
    enableTelemetry: false
    federatedIdentityCredentials: [
      {
        name: 'k3s-${pullNamespace}-${pullServiceAccount}'
        issuer: clusterOidcIssuerUrl
        subject: 'system:serviceaccount:${pullNamespace}:${pullServiceAccount}'
        // msi-acrpull mints service-account tokens for THIS audience only (its default
        // --service-account-token-audience); the usual api://AzureADTokenExchange does not work here.
        audiences: ['api://AzureCRTokenExchange']
      }
    ]
  }
}

module acr 'br/public:avm/res/container-registry/registry:0.13.3' = {
  name: 'reg-acr'
  params: {
    name: 'acriotlab${take(uniqueString(resourceGroup().id), 6)}'
    location: location
    tags: tags
    enableTelemetry: false
    acrSku: 'Basic' // cheapest; ACR Tasks (az acr build) work on every tier
    acrAdminUserEnabled: false
    anonymousPullEnabled: false
    publicNetworkAccess: 'Enabled' // Basic has no firewall or private endpoints
    networkRuleSetDefaultAction: 'Allow'
    zoneRedundancy: 'Disabled'
    retentionPolicyStatus: 'disabled' // Premium-only feature
    softDeletePolicyStatus: 'disabled'
    exportPolicyStatus: 'enabled'
    azureADAuthenticationAsArmPolicyStatus: 'enabled'
    roleAssignments: [
      {
        principalId: pullIdentity.outputs.principalId
        principalType: 'ServicePrincipal'
        roleDefinitionIdOrName: acrPull
      }
    ]
  }
}

output registryName string = acr.outputs.name
output loginServer string = acr.outputs.loginServer
output pullIdentityClientId string = pullIdentity.outputs.clientId
output pullIdentityResourceId string = pullIdentity.outputs.resourceId
