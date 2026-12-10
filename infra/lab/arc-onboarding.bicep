// The Entra application + service principal the Arc agent uses ONCE to onboard the server,
// and its role assignment: Azure Connected Machine Onboarding on this resource group only.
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

resource onboardingRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(resourceGroup().id, appUniqueName, onboardingRoleId)
  properties: {
    principalId: sp.id
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', onboardingRoleId)
    description: 'Arc server onboarding for the IoT blog lab'
  }
}

output appId string = app.appId
output servicePrincipalObjectId string = sp.id
