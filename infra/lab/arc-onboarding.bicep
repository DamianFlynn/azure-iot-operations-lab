// The Entra application + service principal the Arc agent uses ONCE to onboard the server,
// and its role assignment: Azure Connected Machine Onboarding on this resource group only.
// Module sources: the app and SP are Microsoft Graph Bicep extension resources (no AVM/IVS module).
// Bicep (Microsoft Graph extension) can create the app and the service principal, but not a
// client secret: passwordCredentials can't be set through the Graph Bicep extension.
// The secret is made by `az ad app credential reset` (docs/cli-only-steps.md).
extension microsoftGraphV1

var appUniqueName = 'iot-lab-ne-arc-onboarding'
var onboardingRoleId = 'b64e21ea-ac4e-4cdf-9dc9-5b892992bee7' // Azure Connected Machine Onboarding

resource app 'Microsoft.Graph/applications@v1.0' = {
  uniqueName: appUniqueName
  displayName: 'iot-lab-ne Arc server onboarding'
  notes: 'Blog lab (rg-iot-lab-ne). Onboards the Arc agent once. Delete at teardown.'
}

resource sp 'Microsoft.Graph/servicePrincipals@v1.0' = {
  appId: app.appId
}

// AVM rg-scope role-assignment module; the name is kept so the existing assignment is not recreated.
module onboardingRole 'br/public:avm/res/authorization/role-assignment/rg-scope:0.1.1' = {
  name: 'lab-arc-onboarding-role'
  params: {
    name: guid(resourceGroup().id, appUniqueName, onboardingRoleId)
    principalId: sp.id
    principalType: 'ServicePrincipal'
    roleDefinitionIdOrName: onboardingRoleId
    description: 'Arc server onboarding for the IoT blog lab'
    enableTelemetry: false
  }
}

output appId string = app.appId
output servicePrincipalObjectId string = sp.id
