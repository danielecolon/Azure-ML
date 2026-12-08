param(
    [Parameter(Mandatory = $true)]
    [string]$suffix
)

## One-page report of the team environment and its governance:
## workspaces, registry assets, tags, policy compliance, locks, role assignments, budget and month-to-date cost.

$Project = "azureml-$suffix"
$ResourceGroup = "rg-$Project"
$Registry = "reg-ml-$suffix"   # registry names may not contain "azureml", "azure" or "microsoft"

$ResourceGroupId = az group show --name $ResourceGroup --query id -o tsv
if ([string]::IsNullOrWhiteSpace($ResourceGroupId)) { throw "Resource group $ResourceGroup not found." }

function Write-Section([string]$Title) { Write-Host "`n== $Title ==" -ForegroundColor Cyan }

# Short resource path for the tables: everything after ".../providers/<namespace>/", e.g. workspaces/ws-azureml-1234
function Get-ShortId([string]$Id) { $Id -replace '(?i)^.*?/resourcegroups/[^/]+/providers/[^/]+/', '' }

Write-Section "Workspaces (kind: default / hub / project)"
# "|| '-'" keeps a column even when no workspace has the value (az drops empty columns)
az ml workspace list --resource-group $ResourceGroup --query "[].{name:name, kind:kind || 'default', env:tags.env || '-', costCenter:tags.costCenter || '-'}" -o table

Write-Section "Registry $Registry - shared assets"
# az does not return latest_version for registry models - look up each model's versions instead
$ModelNames = az ml model list --registry-name $Registry --query "[].name" -o tsv 2>$null
$ModelNames | Where-Object { $_ } | ForEach-Object {
    $Versions = az ml model list --registry-name $Registry --name $_ --query "[].version" -o tsv 2>$null
    $Latest = $Versions | Where-Object { $_ } | Sort-Object { [int]$_ } | Select-Object -Last 1
    [pscustomobject]@{ Model = $_; Latest_version = $Latest }
} | Format-Table -AutoSize
az ml data list --registry-name $Registry --query "[].{data:name, latest_version:latest_version}" -o table 2>$null

Write-Section "Resource group tags"
az group show --name $ResourceGroup --query tags -o json

Write-Section "Tags on resources (costCenter inherited by policy?)"
az resource list --resource-group $ResourceGroup --query "[].{name:name, costCenter:tags.costCenter || '-', project:tags.project || '-'}" -o table

Write-Section "Policy compliance - this demo's assignments (evaluated every ~24h; trigger: az policy state trigger-scan -g $ResourceGroup)"
# Only aml-<suffix>-* assignments: subscription-wide policies (e.g. Defender for Cloud) are left out
$Summary = az policy state summarize --resource-group $ResourceGroup -o json | ConvertFrom-Json
$Summary.policyAssignments |
    Where-Object { $_.policyAssignmentId -match "/aml-$suffix-" } |
    ForEach-Object {
        [pscustomobject]@{
            Assignment            = ($_.policyAssignmentId -split '/')[-1]
            NonCompliantResources = $_.results.nonCompliantResources
        }
    } | Sort-Object Assignment | Format-Table -AutoSize

Write-Section "Non-compliant resources - this demo's assignments"
$States = az policy state list `
    --resource-group $ResourceGroup `
    --filter "complianceState eq 'NonCompliant'" `
    --query "[?starts_with(policyAssignmentName, 'aml-$suffix-')].{resourceId:resourceId, assignment:policyAssignmentName}" -o json | ConvertFrom-Json
if (-not $States) {
    Write-Host "None."
}
else {
    $States | ForEach-Object {
        [pscustomobject]@{ Resource = Get-ShortId $_.resourceId; Assignment = $_.assignment }
    } | Sort-Object Resource, Assignment -Unique | Format-Table -AutoSize
}

Write-Section "Locks"
az lock list --resource-group $ResourceGroup --query "[].{name:name, level:level, notes:notes}" -o table

Write-Section "Role assignments in $ResourceGroup (resource group and the resources in it, users and groups)"
# The personas are assigned on the workspaces and the registry, not on the resource group, so list every scope inside it
$Roles = az role assignment list --all `
    --query "[?starts_with(scope, '$ResourceGroupId') && principalType != 'ServicePrincipal'].{principal:principalName, type:principalType, role:roleDefinitionName, scope:scope}" `
    -o json | ConvertFrom-Json
if (-not $Roles) {
    Write-Host "None (run assign-aml-roles.ps1)."
}
else {
    $Roles | ForEach-Object {
        $Scope = if ($_.scope -eq $ResourceGroupId) { "(resource group)" } else { Get-ShortId $_.scope }
        [pscustomobject]@{ Principal = $_.principal; Type = $_.type; Role = $_.role; Scope = $Scope }
    } | Sort-Object Principal, Scope, Role | Format-Table -AutoSize
}

Write-Section "Budget"
az rest --method get `
    --url "https://management.azure.com$ResourceGroupId/providers/Microsoft.Consumption/budgets?api-version=2023-11-01" `
    --query "value[].{name:name, amount:properties.amount, spent:properties.currentSpend.amount, currency:properties.currentSpend.unit}" -o table 2>$null

Write-Section "Month-to-date cost by resource type (Cost Management data lags 8-24h)"
$QueryFile = Join-Path ([System.IO.Path]::GetTempPath()) "aml-cost-query-$suffix.json"
@{
    type      = "ActualCost"
    timeframe = "MonthToDate"
    dataset   = @{
        granularity = "None"
        aggregation = @{ totalCost = @{ name = "Cost"; function = "Sum" } }
        grouping    = @( @{ type = "Dimension"; name = "ResourceType" } )
    }
} | ConvertTo-Json -Depth 6 | Out-File -FilePath $QueryFile -Encoding ascii

# Cost Management limits how often it can be queried (429 Too Many Requests) - wait and retry before giving up.
# The error text goes to a file so the real reason can be shown instead of guessing.
$ErrorFile = Join-Path ([System.IO.Path]::GetTempPath()) "aml-cost-query-$suffix.err"
$CostJson = $null
$CostError = ""
$MaxTries = 4
for ($Try = 1; $Try -le $MaxTries; $Try++) {
    $CostJson = az rest --method post `
        --url "https://management.azure.com$ResourceGroupId/providers/Microsoft.CostManagement/query?api-version=2023-11-01" `
        --body "@$QueryFile" -o json 2>$ErrorFile
    if ($LASTEXITCODE -eq 0) { $CostError = ""; break }

    $CostError = Get-Content $ErrorFile -Raw -ErrorAction SilentlyContinue
    if ($CostError -notmatch "429|Too Many Requests") { break }
    if ($Try -lt $MaxTries) {
        $Wait = 15 * $Try
        Write-Host "Cost Management is busy (429 Too Many Requests) - retrying in $Wait seconds ($Try/$($MaxTries - 1))..."
        Start-Sleep -Seconds $Wait
    }
}
Remove-Item $QueryFile, $ErrorFile -ErrorAction SilentlyContinue

if ($CostError -match "429|Too Many Requests") {
    Write-Host "Cost data not available right now: Cost Management is limiting requests (429 Too Many Requests). Run the report again in a few minutes."
}
elseif ($CostError -match "AuthorizationFailed|AuthorizationRequired|Forbidden|RBACAccessDenied|does not have authorization") {
    Write-Host "Cost data not available: you need Cost Management Reader (or Reader) on the subscription or resource group."
}
elseif ($CostError) {
    $Reason = ($CostError -split "`r?`n" | Where-Object { $_ -match "ERROR" } | Select-Object -First 1) -replace '^.*?ERROR:\s*', ''
    if (-not $Reason) { $Reason = "az rest failed" }
    Write-Host "Cost data not available: $Reason"
}
elseif ($CostJson) {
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
    Write-Host "Cost data not available: Cost Management returned no data."
}
