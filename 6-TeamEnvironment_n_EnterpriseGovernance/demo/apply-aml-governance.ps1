param(
    [Parameter(Mandatory = $true)]
    [string]$suffix,

    # Default: cc-<suffix>
    [string]$CostCenter,
    [string]$Owner,
    [string]$Location = "eastus",

    # Also put a CanNotDelete lock on the PROD workspace
    [switch]$AddDeleteLock
)

## Governance for the project resource group:
##   1. Standard tags on the resource group (env, project, costCenter, owner) - used for cost reports / FinOps
##   2. Azure Policy:
##        - Inherit costCenter + project tags from the resource group  (Modify - tags new resources automatically;
##          resources that already exist are tagged by this script)
##        - Audit Azure ML security settings                         (Audit  - reports, never blocks)
##        - Deployments may only use registry models from OUR registry (Deny  - preview policy)
##   3. Optional: delete lock on the PROD workspace
## Nothing here blocks the Step 1-6 scripts.

$Project = "azureml-$suffix"
$ResourceGroup = "rg-$Project"
$Registry = "reg-ml-$suffix"   # registry names may not contain "azureml", "azure" or "microsoft"
$ProdWorkspace = "ws-$Project-prod"

if (-not $CostCenter) { $CostCenter = "cc-$suffix" }
if (-not $Owner) { $Owner = az account show --query user.name -o tsv }

$ResourceGroupId = az group show --name $ResourceGroup --query id -o tsv
if ([string]::IsNullOrWhiteSpace($ResourceGroupId)) { throw "Resource group $ResourceGroup not found." }

# 1. Tags on the resource group (Merge keeps existing tags)
Write-Host "[1/3] Tagging resource group $ResourceGroup" -ForegroundColor Cyan
az tag update `
    --resource-id $ResourceGroupId `
    --operation Merge `
    --tags "project=$Project" "costCenter=$CostCenter" "owner=$Owner" `
    --query "properties.tags" -o json

if ($LASTEXITCODE -ne 0) { throw "Tagging failed." }

# 2. Policy assignments (built-in definitions, scoped to the resource group)
Write-Host "[2/3] Assigning Azure Policy to $ResourceGroup" -ForegroundColor Cyan

function New-PolicyAssignment {
    param(
        [string]$Name,
        [string]$DisplayName,
        [string]$DefinitionId,
        [hashtable]$Parameters,
        [switch]$NeedsIdentity
    )

    # Uses the ARM REST API: "az policy assignment create --scope" fails with
    # "usage error: --scope SCOPE | --resource-group NAME" when an az default resource group is configured
    $AssignmentUrl = "https://management.azure.com$ResourceGroupId/providers/Microsoft.Authorization/policyAssignments/${Name}?api-version=2023-04-01"

    $Existing = az rest --method get --url $AssignmentUrl --query name -o tsv 2>$null
    if ($LASTEXITCODE -eq 0 -and $Existing) {
        Write-Host "  =  $DisplayName (already assigned)"
        return
    }

    $Properties = @{
        displayName        = $DisplayName
        policyDefinitionId = "/providers/Microsoft.Authorization/policyDefinitions/$DefinitionId"
    }
    if ($Parameters) {
        $Wrapped = @{}
        foreach ($Key in $Parameters.Keys) { $Wrapped[$Key] = @{ value = $Parameters[$Key] } }
        $Properties.parameters = $Wrapped
    }

    $Body = @{ properties = $Properties }
    if ($NeedsIdentity) {
        # Modify policies need a managed identity (granted Contributor below) to fix resources
        $Body.location = $Location
        $Body.identity = @{ type = "SystemAssigned" }
    }

    # Pass the body through a file - JSON on the command line gets mangled by az.cmd on Windows
    $BodyFile = Join-Path ([System.IO.Path]::GetTempPath()) "$Name.json"
    $Body | ConvertTo-Json -Depth 8 | Out-File -FilePath $BodyFile -Encoding ascii

    $PrincipalId = az rest --method put --url $AssignmentUrl --body "@$BodyFile" --query identity.principalId -o tsv
    $ExitCode = $LASTEXITCODE
    Remove-Item $BodyFile -ErrorAction SilentlyContinue
    if ($ExitCode -ne 0) { throw "Policy assignment failed: $DisplayName" }

    if ($NeedsIdentity) {
        # A new identity can take a moment to replicate in Entra ID - retry the role assignment
        for ($i = 1; $i -le 6; $i++) {
            az role assignment create `
                --assignee-object-id $PrincipalId `
                --assignee-principal-type ServicePrincipal `
                --role Contributor `
                --scope $ResourceGroupId `
                -o none 2>$null
            if ($LASTEXITCODE -eq 0) { break }
            Start-Sleep -Seconds 10
        }
        if ($LASTEXITCODE -ne 0) { throw "Could not grant Contributor to the identity of $Name ($PrincipalId)." }
    }

    Write-Host "  +  $DisplayName" -ForegroundColor Green
}

# Built-in policy definition IDs (az policy definition show --name <id>)
$InheritTag        = "ea3f2387-9b95-492a-a190-fcdc54f7b070"   # Inherit a tag from the resource group if missing
$NoPublicAccess    = "438c38d2-3772-465a-a9cc-7a6666a275ce"   # Azure ML workspaces should disable public network access
$NoLocalAuth       = "e96a9a5f-07ca-471b-9bc5-6a0f33cbd68f"   # Azure ML computes should have local authentication disabled
$IdleShutdown      = "679ddf89-ab8f-48a5-9029-e76054077449"   # Azure ML compute instance should have idle shutdown
$AllowedRegistry   = "19539b54-c61e-4196-9a38-67598701be90"   # [Preview] Registry model deployments restricted to the allowed registry

New-PolicyAssignment -Name "aml-$suffix-inherit-costcenter" -DisplayName "Inherit costCenter tag from resource group" `
    -DefinitionId $InheritTag -Parameters @{ tagName = "costCenter" } -NeedsIdentity
New-PolicyAssignment -Name "aml-$suffix-inherit-project" -DisplayName "Inherit project tag from resource group" `
    -DefinitionId $InheritTag -Parameters @{ tagName = "project" } -NeedsIdentity
New-PolicyAssignment -Name "aml-$suffix-audit-public" -DisplayName "Audit: Azure ML workspaces should disable public network access" `
    -DefinitionId $NoPublicAccess
New-PolicyAssignment -Name "aml-$suffix-audit-localauth" -DisplayName "Audit: Azure ML computes should disable local authentication" `
    -DefinitionId $NoLocalAuth
New-PolicyAssignment -Name "aml-$suffix-audit-idle" -DisplayName "Audit: Azure ML compute instances should have idle shutdown" `
    -DefinitionId $IdleShutdown
New-PolicyAssignment -Name "aml-$suffix-allowed-registry" -DisplayName "Deny: deploy registry models only from $Registry" `
    -DefinitionId $AllowedRegistry -Parameters @{ allowedRegistryName = $Registry; effect = "Deny" }

# Tag the resources that already exist. The inherit-tag policies (Modify) only tag resources when they are created
# or updated, so anything created before this script (workspaces, registry, endpoints) is tagged here directly.
# This takes seconds. A policy remediation task does the same job but re-checks compliance first (~15-20 minutes per
# policy, and the two must not run at the same time) - see the README for the optional commands.
Write-Host "  Tagging existing resources that are missing costCenter or project..."
$Resources = az resource list --resource-group $ResourceGroup `
    --query "[].{id:id, name:name, costCenter:tags.costCenter, project:tags.project}" -o json | ConvertFrom-Json
$Tagged = 0
$Failed = 0
foreach ($Resource in $Resources) {
    # Same rule as the policy: only add a tag when it is missing, never overwrite an existing value
    $Missing = @()
    if (-not $Resource.costCenter) { $Missing += "costCenter=$CostCenter" }
    if (-not $Resource.project)    { $Missing += "project=$Project" }
    if ($Missing.Count -eq 0) { continue }

    for ($i = 1; $i -le 3; $i++) {
        az tag update --resource-id $Resource.id --operation Merge --tags $Missing -o none 2>$null
        if ($LASTEXITCODE -eq 0) { break }
        # Some types (e.g. online deployments) return InternalServerError from the tags API - update the resource itself
        az resource tag --ids $Resource.id --tags $Missing --is-incremental -o none 2>$null
        if ($LASTEXITCODE -eq 0) { break }
        Start-Sleep -Seconds 20   # online endpoints/deployments reject changes while an earlier update is still running
    }
    if ($LASTEXITCODE -eq 0) {
        $Tagged++
        Write-Host "  +  $($Resource.name): $($Missing -join ', ')"
    }
    else {
        $Failed++
        Write-Host "  !  $($Resource.name): could not add $($Missing -join ', ') - re-run this script" -ForegroundColor Yellow
    }
}
$Color = if ($Failed -eq 0) { "Green" } else { "Yellow" }
Write-Host "  Tagged $Tagged resource(s), $Failed failed. New resources are tagged automatically by the policies." -ForegroundColor $Color

# 3. Optional delete lock
if ($AddDeleteLock) {
    Write-Host "[3/3] Adding CanNotDelete lock to $ProdWorkspace" -ForegroundColor Cyan
    az lock create `
        --name "lock-$ProdWorkspace" `
        --lock-type CanNotDelete `
        --resource-group $ResourceGroup `
        --resource $ProdWorkspace `
        --resource-type "Microsoft.MachineLearningServices/workspaces" `
        --notes "Production workspace - remove the lock before deleting" `
        -o none

    if ($LASTEXITCODE -ne 0) { throw "Lock creation failed (does $ProdWorkspace exist?)." }
    Write-Host "  +  lock-$ProdWorkspace" -ForegroundColor Green
}
else {
    Write-Host "[3/3] Delete lock skipped (use -AddDeleteLock)" -ForegroundColor Cyan
}

# Ask Azure Policy to evaluate now (normally runs every ~24h)
az policy state trigger-scan --resource-group $ResourceGroup --no-wait

Write-Host "`nGovernance applied. Compliance results appear in 15-30 minutes:" -ForegroundColor Green
Write-Host "  .\show-aml-governance.ps1 $suffix"
