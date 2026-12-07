param(
    [Parameter(Mandatory = $true)]
    [string]$randomString
)

## One-page report of the team environment and its governance:
## workspaces, registry assets, tags, policy compliance, locks, role assignments, budget and month-to-date cost.

$Project = "azureml-$randomString"
$ResourceGroup = "rg-$Project"
$Registry = "reg-ml-$randomString"   # registry names may not contain "azureml", "azure" or "microsoft"

$ResourceGroupId = az group show --name $ResourceGroup --query id -o tsv
if ([string]::IsNullOrWhiteSpace($ResourceGroupId)) { throw "Resource group $ResourceGroup not found." }

function Write-Section([string]$Title) { Write-Host "`n== $Title ==" -ForegroundColor Cyan }

Write-Section "Workspaces (kind: default / hub / project)"
az ml workspace list --resource-group $ResourceGroup --query "[].{name:name, kind:kind, env:tags.env, costCenter:tags.costCenter}" -o table

Write-Section "Registry $Registry - shared assets"
az ml model list --registry-name $Registry --query "[].{model:name, latest_version:latest_version}" -o table 2>$null
az ml data list --registry-name $Registry --query "[].{data:name, latest_version:latest_version}" -o table 2>$null

Write-Section "Resource group tags"
az group show --name $ResourceGroup --query tags -o json

Write-Section "Tags on resources (costCenter inherited by policy?)"
az resource list --resource-group $ResourceGroup --query "[].{name:name, type:type, costCenter:tags.costCenter, project:tags.project}" -o table

Write-Section "Policy compliance (evaluated every ~24h; trigger: az policy state trigger-scan -g $ResourceGroup)"
az policy state summarize `
    --resource-group $ResourceGroup `
    --query "policyAssignments[].{assignment:policyAssignmentId, nonCompliantResources:results.nonCompliantResources}" -o table

Write-Section "Non-compliant resources"
az policy state list `
    --resource-group $ResourceGroup `
    --filter "complianceState eq 'NonCompliant'" `
    --query "[].{resource:resourceId, policy:policyDefinitionName}" -o table

Write-Section "Locks"
az lock list --resource-group $ResourceGroup --query "[].{name:name, level:level, notes:notes}" -o table

Write-Section "Role assignments in $ResourceGroup"
az role assignment list `
    --resource-group $ResourceGroup `
    --query "[?principalType!='ServicePrincipal'].{principal:principalName, type:principalType, role:roleDefinitionName, scope:scope}" -o table

Write-Section "Budget"
az rest --method get `
    --url "https://management.azure.com$ResourceGroupId/providers/Microsoft.Consumption/budgets?api-version=2023-11-01" `
    --query "value[].{name:name, amount:properties.amount, spent:properties.currentSpend.amount, currency:properties.currentSpend.unit}" -o table 2>$null

Write-Section "Month-to-date cost by resource type (Cost Management data lags 8-24h)"
$QueryFile = Join-Path ([System.IO.Path]::GetTempPath()) "aml-cost-query-$randomString.json"
@{
    type      = "ActualCost"
    timeframe = "MonthToDate"
    dataset   = @{
        granularity = "None"
        aggregation = @{ totalCost = @{ name = "Cost"; function = "Sum" } }
        grouping    = @( @{ type = "Dimension"; name = "ResourceType" } )
    }
} | ConvertTo-Json -Depth 6 | Out-File -FilePath $QueryFile -Encoding ascii

$CostJson = az rest --method post `
    --url "https://management.azure.com$ResourceGroupId/providers/Microsoft.CostManagement/query?api-version=2023-11-01" `
    --body "@$QueryFile" -o json 2>$null
Remove-Item $QueryFile -ErrorAction SilentlyContinue

if ($CostJson) {
    $Cost = ($CostJson | ConvertFrom-Json).properties
    if ($Cost.rows.Count -eq 0) {
        Write-Host "No cost data yet."
    }
    else {
        $Cost.rows | ForEach-Object {
            [pscustomobject]@{ ResourceType = $_[1]; Cost = [math]::Round([double]$_[0], 2); Currency = $_[2] }
        } | Sort-Object Cost -Descending | Format-Table -AutoSize
    }
}
else {
    Write-Host "Cost data not available (needs Cost Management Reader on the subscription or resource group)."
}
