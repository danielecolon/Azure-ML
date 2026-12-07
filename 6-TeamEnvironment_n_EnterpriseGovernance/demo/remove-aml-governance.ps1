param(
    [Parameter(Mandatory = $true)]
    [string]$randomString,

    # Delete the whole resource group (workspaces, registry, data, models, endpoints - everything)
    [switch]$DeleteResourceGroup,

    # Also delete the Entra ID security groups created by assign-aml-roles.ps1 (grp-azureml-<n>-*)
    [switch]$DeleteGroups
)

## Cleans up the Step 6 demo.
## Default: removes the costly / sticky parts (PROD endpoint, locks, policy assignments, budget)
## and keeps the workspaces, registry and assets.

$Project = "azureml-$randomString"
$ResourceGroup = "rg-$Project"
$ProdWorkspace = "ws-$Project-prod"
$ProdEndpoint = "loan-$randomString-prod"
$BudgetName = "budget-$Project"

$ResourceGroupId = az group show --name $ResourceGroup --query id -o tsv 2>$null

if ($ResourceGroupId) {

    # 1. Locks first - they block deletes
    $LockIds = az lock list --resource-group $ResourceGroup --query "[].id" -o tsv
    foreach ($LockId in $LockIds) {
        if ([string]::IsNullOrWhiteSpace($LockId)) { continue }
        Write-Host "Deleting lock: $LockId"
        az lock delete --ids $LockId -o none
    }

    if ($DeleteResourceGroup) {
        # Policy assignments, role assignments and the budget are scoped to the group and go with it
        Write-Host "Deleting resource group $ResourceGroup (runs in the background)..." -ForegroundColor Yellow
        az group delete --name $ResourceGroup --yes --no-wait
        Write-Host "Delete submitted. Check with: az group exists --name $ResourceGroup"
    }
    else {
        # 2. PROD endpoint (billed hourly)
        Write-Host "Deleting PROD online endpoint: $ProdEndpoint"
        az ml online-endpoint delete --name $ProdEndpoint --resource-group $ResourceGroup --workspace-name $ProdWorkspace --yes 2>$null

        # 3. Policy assignments (+ the role assignments of their managed identities)
        # (REST instead of "az policy assignment --scope": that fails when an az default resource group is configured)
        $PolicyBase = "https://management.azure.com$ResourceGroupId/providers/Microsoft.Authorization/policyAssignments"
        $Assignments = az rest --method get `
            --url "${PolicyBase}?api-version=2023-04-01&`$filter=atScope()" `
            --query "value[?starts_with(name, 'aml-$randomString-')].{name:name, principalId:identity.principalId}" -o json | ConvertFrom-Json
        foreach ($Assignment in $Assignments) {
            if ($Assignment.principalId) {
                az role assignment delete --assignee $Assignment.principalId --scope $ResourceGroupId -o none 2>$null
            }
            Write-Host "Deleting policy assignment: $($Assignment.name)"
            az rest --method delete --url "$PolicyBase/$($Assignment.name)?api-version=2023-04-01" -o none
        }

        # 4. Budget
        Write-Host "Deleting budget: $BudgetName"
        az rest --method delete `
            --url "https://management.azure.com$ResourceGroupId/providers/Microsoft.Consumption/budgets/${BudgetName}?api-version=2023-11-01" `
            -o none 2>$null

        Write-Host "Done. Workspaces, registry and assets were kept." -ForegroundColor Green
        Write-Host "To delete everything: .\remove-aml-governance.ps1 $randomString -DeleteResourceGroup -DeleteGroups"
    }
}
else {
    Write-Host "Resource group $ResourceGroup not found - nothing to remove in Azure."
}

# 5. Entra ID groups (tenant level - not inside the resource group)
if ($DeleteGroups) {
    $Groups = az ad group list --display-name "grp-$Project-" --query "[].{id:id, name:displayName}" -o json | ConvertFrom-Json
    foreach ($Group in $Groups) {
        Write-Host "Deleting group: $($Group.name)"
        az ad group delete --group $Group.id
    }
}
