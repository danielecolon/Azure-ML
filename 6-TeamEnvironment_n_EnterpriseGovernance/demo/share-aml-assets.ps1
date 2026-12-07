param(
    [Parameter(Mandatory = $true)]
    [string]$randomString,

    # Workspace model to promote (default: loan-approval-<n>, latest version)
    [string]$ModelName,
    [string]$ModelVersion,

    # Name the model gets in the registry (one name for all teams/environments)
    [string]$RegistryModelName = "loan-approval",

    [string]$DataAssetName,
    [string]$RegistryDataName = "loan-training-data",
    [switch]$SkipData
)

## PROMOTE assets from the DEV workspace to the shared REGISTRY.
## Shares the model (and the training data it was built from, for lineage/reproducibility).
## Every share creates a NEW version in the registry - versions in a registry are immutable.

$Project = "azureml-$randomString"
$ResourceGroup = "rg-$Project"
$Workspace = "ws-$Project"
$Registry = "reg-ml-$randomString"   # registry names may not contain "azureml", "azure" or "microsoft"

if (-not $ModelName)     { $ModelName     = "loan-approval-$randomString" }
if (-not $DataAssetName) { $DataAssetName = "data-$randomString" }

function Get-NextRegistryVersion([string]$AssetType, [string]$Name) {
    $Json = az ml $AssetType list --name $Name --registry-name $Registry -o json 2>$null
    $Max = 0
    if (-not [string]::IsNullOrWhiteSpace($Json)) {
        foreach ($Item in @($Json | ConvertFrom-Json)) {
            $Parsed = 0
            if ([int]::TryParse($Item.version, [ref]$Parsed) -and $Parsed -gt $Max) { $Max = $Parsed }
        }
    }
    return $Max + 1
}

function Get-LatestWorkspaceVersion([string]$AssetType, [string]$Name) {
    az ml $AssetType show `
        --name $Name `
        --label latest `
        --resource-group $ResourceGroup `
        --workspace-name $Workspace `
        --query version -o tsv 2>$null
}

Write-Host "DEV Workspace: $Workspace"
Write-Host "Registry: $Registry"

# 1. Model
if (-not $ModelVersion) { $ModelVersion = Get-LatestWorkspaceVersion "model" $ModelName }
if ([string]::IsNullOrWhiteSpace($ModelVersion)) {
    throw "Model '$ModelName' not found in $Workspace. Run .\create-aml-dev-environment.ps1 $randomString (or Step 5 steps 1-5) first."
}

$RegistryModelVersion = Get-NextRegistryVersion "model" $RegistryModelName

Write-Host "Sharing model ${ModelName}:$ModelVersion -> ${Registry}/${RegistryModelName}:$RegistryModelVersion"
az ml model share `
    --name $ModelName `
    --version $ModelVersion `
    --registry-name $Registry `
    --share-with-name $RegistryModelName `
    --share-with-version $RegistryModelVersion `
    --resource-group $ResourceGroup `
    --workspace-name $Workspace `
    -o none

if ($LASTEXITCODE -ne 0) { throw "Model share failed." }

# 2. Training data (optional)
if (-not $SkipData) {
    $DataVersion = Get-LatestWorkspaceVersion "data" $DataAssetName

    if ([string]::IsNullOrWhiteSpace($DataVersion)) {
        Write-Host "Data asset '$DataAssetName' not found - skipping data share." -ForegroundColor Yellow
    }
    else {
        $RegistryDataVersion = Get-NextRegistryVersion "data" $RegistryDataName

        Write-Host "Sharing data ${DataAssetName}:$DataVersion -> ${Registry}/${RegistryDataName}:$RegistryDataVersion"
        az ml data share `
            --name $DataAssetName `
            --version $DataVersion `
            --registry-name $Registry `
            --share-with-name $RegistryDataName `
            --share-with-version $RegistryDataVersion `
            --resource-group $ResourceGroup `
            --workspace-name $Workspace `
            -o none

        if ($LASTEXITCODE -ne 0) { throw "Data share failed." }
    }
}

Write-Host "`nAssets in registry ${Registry}:"
az ml model list --registry-name $Registry --query "[].{model:name, latest_version:latest_version}" -o table
az ml data list --registry-name $Registry --query "[].{data:name, latest_version:latest_version}" -o table

Write-Host "`nModel promoted: azureml://registries/$Registry/models/$RegistryModelName/versions/$RegistryModelVersion" -ForegroundColor Green
Write-Host "Deploy it to PROD with:"
Write-Host "  .\create-aml-prod-endpoint.ps1 $randomString"
