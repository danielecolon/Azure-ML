param(
    [Parameter(Mandatory = $true)]
    [string]$randomString,

    [Parameter(Mandatory = $true)]
    [ValidateSet("DataScientist", "MLOps", "Viewer")]
    [string]$Persona,

    # User (UPN, e.g. jane@contoso.com) or group (name or object id).
    # If omitted, a security group grp-azureml-<n>-<persona> is created and used (best practice: assign roles to groups).
    [string]$Assignee,

    # Remove this persona's role assignments instead of adding them
    [switch]$Remove
)

## Least-privilege access with Azure RBAC, per persona:
##
##   Persona        DEV workspace                                 Registry                PROD workspace
##   DataScientist  AzureML Data Scientist + Compute Operator     AzureML Registry User   Reader
##   MLOps          Reader                                        AzureML Registry User   AzureML Data Scientist
##   Viewer         Reader on the whole resource group
##
## Data Scientists train in DEV and promote models INTO the registry; MLOps deploys FROM the registry to PROD.

$Project = "azureml-$randomString"
$ResourceGroup = "rg-$Project"
$DevWorkspace = "ws-$Project"
$ProdWorkspace = "ws-$Project-prod"
$Registry = "reg-ml-$randomString"   # registry names may not contain "azureml", "azure" or "microsoft"

# 1. Resolve the principal (user or group)
if (-not $Assignee) {
    $GroupName = "grp-$Project-$($Persona.ToLower())"
    $PrincipalId = az ad group show --group $GroupName --query id -o tsv 2>$null

    if ([string]::IsNullOrWhiteSpace($PrincipalId)) {
        if ($Remove) { throw "Group $GroupName not found - nothing to remove." }

        Write-Host "Creating security group: $GroupName"
        $PrincipalId = az ad group create `
            --display-name $GroupName `
            --mail-nickname $GroupName `
            --description "Azure ML $Persona persona for project $Project (Step 6 demo)" `
            --query id -o tsv

        if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($PrincipalId)) {
            throw "Could not create group $GroupName. Pass -Assignee with an existing user or group instead."
        }
    }
    $PrincipalType = "Group"
    $PrincipalLabel = "group $GroupName"
}
elseif ($Assignee -like "*@*") {
    $PrincipalId = az ad user show --id $Assignee --query id -o tsv 2>$null
    if ([string]::IsNullOrWhiteSpace($PrincipalId)) { throw "User not found: $Assignee" }
    $PrincipalType = "User"
    $PrincipalLabel = "user $Assignee"
}
else {
    $PrincipalId = az ad group show --group $Assignee --query id -o tsv 2>$null
    if ([string]::IsNullOrWhiteSpace($PrincipalId)) { throw "Group not found: $Assignee" }
    $PrincipalType = "Group"
    $PrincipalLabel = "group $Assignee"
}

# 2. Scopes
function Get-ScopeId([string]$Kind, [string]$Name) {
    switch ($Kind) {
        "workspace" { az ml workspace show --name $Name --resource-group $ResourceGroup --query id -o tsv 2>$null }
        "registry"  { az ml registry show --name $Name --resource-group $ResourceGroup --query id -o tsv 2>$null }
        "group"     { az group show --name $Name --query id -o tsv 2>$null }
    }
}

$Assignments = switch ($Persona) {
    "DataScientist" {
        @(
            @{ Role = "AzureML Data Scientist";   Kind = "workspace"; Name = $DevWorkspace },
            @{ Role = "AzureML Compute Operator"; Kind = "workspace"; Name = $DevWorkspace },
            @{ Role = "AzureML Registry User";    Kind = "registry";  Name = $Registry },
            @{ Role = "Reader";                   Kind = "workspace"; Name = $ProdWorkspace }
        )
    }
    "MLOps" {
        @(
            @{ Role = "Reader";                   Kind = "workspace"; Name = $DevWorkspace },
            @{ Role = "AzureML Registry User";    Kind = "registry";  Name = $Registry },
            @{ Role = "AzureML Data Scientist";   Kind = "workspace"; Name = $ProdWorkspace }
        )
    }
    "Viewer" {
        @(
            @{ Role = "Reader"; Kind = "group"; Name = $ResourceGroup }
        )
    }
}

$Verb = if ($Remove) { "Removing" } else { "Assigning" }
Write-Host "$Verb $Persona roles for $PrincipalLabel ($PrincipalId)"

foreach ($Item in $Assignments) {
    $Scope = Get-ScopeId $Item.Kind $Item.Name
    if ([string]::IsNullOrWhiteSpace($Scope)) {
        Write-Host "  SKIP  $($Item.Role) on $($Item.Name) - not found (create it first)" -ForegroundColor Yellow
        continue
    }

    if ($Remove) {
        az role assignment delete --assignee $PrincipalId --role $Item.Role --scope $Scope -o none 2>$null
        Write-Host "  -  $($Item.Role) on $($Item.Name)"
    }
    else {
        az role assignment create `
            --assignee-object-id $PrincipalId `
            --assignee-principal-type $PrincipalType `
            --role $Item.Role `
            --scope $Scope `
            -o none

        if ($LASTEXITCODE -ne 0) { throw "Role assignment failed: $($Item.Role) on $($Item.Name)" }
        Write-Host "  +  $($Item.Role) on $($Item.Name)" -ForegroundColor Green
    }
}

Write-Host "`nCurrent role assignments for $PrincipalLabel in ${ResourceGroup}:"
az role assignment list `
    --assignee $PrincipalId `
    --resource-group $ResourceGroup `
    --include-inherited `
    --query "[].{role:roleDefinitionName, scope:scope}" -o table

if ($PrincipalType -eq "Group" -and -not $Remove) {
    Write-Host "`nAdd people to the group to give them these permissions:"
    Write-Host "  az ad group member add --group $PrincipalId --member-id <user object id>"
}
