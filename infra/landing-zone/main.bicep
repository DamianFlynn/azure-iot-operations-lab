// Landing zone for the Azure IoT Operations blog lab.
// Subscription scope: the resource group (with its tags) and a monthly budget on it.
// Resource provider registration is NOT here: Bicep has no resource type for it
// (see docs/cli-only-steps.md and scripts/register-providers.sh).
targetScope = 'subscription'

@description('Region for the lab resource group.')
param location string = 'northeurope'

@description('Name of the lab resource group.')
param resourceGroupName string = 'rg-iot-lab-ne'

@description('Date the lab is torn down (yyyy-MM-dd). Goes into the expires tag.')
param expires string = '2027-03-05'

@description('Monthly budget, in the billing currency of the subscription (EUR here: about USD 150 at the 2026-12-10 retail-price ratio).')
param budgetAmount int = 137

@description('Azure roles on the subscription whose members receive budget alerts. Roles, not addresses: no email address is needed in the repo or in CI.')
param budgetContactRoles array = ['Owner']

@description('First day of the budget period (must be the first of a month, not in the past month).')
param budgetStartDate string = '2026-12-01T00:00:00Z'

var tags = {
  purpose: 'blog-lab'
  series: 'azure-iot-operations'
  expires: expires
  owner: 'damian'
  'managed-by': 'bicep'
}

module rg 'br/public:avm/res/resources/resource-group:0.4.4' = {
  name: 'lz-rg'
  params: {
    name: resourceGroupName
    location: location
    tags: tags
    enableTelemetry: false
  }
}

// Budget on the WHOLE subscription (the lab's credit is per subscription, rolling monthly).
// A budget alerts; it never stops spend.
module budget 'br/public:avm/res/consumption/budget:0.3.8' = {
  name: 'lz-budget'
  params: {
    name: 'budget-iot-lab-ne'
    amount: budgetAmount
    category: 'Cost'
    resetPeriod: 'Monthly'
    startDate: budgetStartDate
    thresholds: [50, 80, 100]
    thresholdType: 'Actual'
    contactRoles: budgetContactRoles
    enableTelemetry: false
    location: location
  }
  dependsOn: [rg]
}

output resourceGroupId string = rg.outputs.resourceId
