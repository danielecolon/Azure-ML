param(
    [Parameter(Mandatory = $true)]
    [string]$randomString,

    [string]$RegistryModelName = "loan-approval",
    [string]$RegistryModelVersion,
    [string]$Environment = "prod",
    [string]$EndpointName,
    [string]$DeploymentName = "blue",
    [string]$InstanceType = "Standard_DS3_v2",
    [int]$InstanceCount = 1,
    [string]$RequestFile = ".\sample-loan-request.json"
)

## Deploys the model FROM THE REGISTRY to an online endpoint in the PROD workspace, then tests it.
## PROD never sees the DEV workspace - it only uses what was promoted to the registry.
## NOTE: an online deployment is billed for every hour it exists - run remove-aml-governance.ps1 when finished.

$Project = "azureml-$randomString"
$ResourceGroup = "rg-$Project"
$Workspace = "ws-$Project-$Environment"
$Registry = "reg-ml-$randomString"   # registry names may not contain "azureml", "azure" or "microsoft"

if (-not $EndpointName) { $EndpointName = "loan-$randomString-$Environment" }

# 1. Resolve the model version in the registry
if (-not $RegistryModelVersion) {
    $RegistryModelVersion = az ml model show `
        --name $RegistryModelName `
        --label latest `
        --registry-name $Registry `
        --query version -o tsv 2>$null

    if ([string]::IsNullOrWhiteSpace($RegistryModelVersion)) {
        throw "Model '$RegistryModelName' not found in registry $Registry. Run .\share-aml-assets.ps1 $randomString first."
    }
}

$ModelId = "azureml://registries/$Registry/models/$RegistryModelName/versions/$RegistryModelVersion"

Write-Host "Resource Group: $ResourceGroup"
Write-Host "Workspace: $Workspace"
Write-Host "Endpoint: $EndpointName"
Write-Host "Deployment: $DeploymentName"
Write-Host "Model: $ModelId"

# 2. Endpoint
az ml online-endpoint show --name $EndpointName --resource-group $ResourceGroup --workspace-name $Workspace -o none 2>$null
if ($LASTEXITCODE -ne 0) {

    $EndpointYaml = @"
`$schema: https://azuremlschemas.azureedge.net/latest/managedOnlineEndpoint.schema.json
name: $EndpointName
auth_mode: key
description: PRODUCTION loan approval endpoint - registry models only (Azure ML Step 6 demo)
tags:
  env: $Environment
"@
    $EndpointYamlPath = "prod-endpoint.yml"
    $EndpointYaml | Out-File -FilePath $EndpointYamlPath -Encoding utf8

    Write-Host "Creating online endpoint: $EndpointName (YAML: $EndpointYamlPath)"
    az ml online-endpoint create `
        --file $EndpointYamlPath `
        --resource-group $ResourceGroup `
        --workspace-name $Workspace `
        -o none

    if ($LASTEXITCODE -ne 0) { throw "Online endpoint creation failed." }
}
else {
    Write-Host "Online endpoint already exists: $EndpointName"
}

# 3. Deployment (model referenced by its registry ID)
$DeploymentYaml = @"
`$schema: https://azuremlschemas.azureedge.net/latest/managedOnlineDeployment.schema.json
name: $DeploymentName
endpoint_name: $EndpointName
model: $ModelId
instance_type: $InstanceType
instance_count: $InstanceCount
"@
$DeploymentYamlPath = "prod-deployment-$DeploymentName.yml"
$DeploymentYaml | Out-File -FilePath $DeploymentYamlPath -Encoding utf8

az ml online-deployment show --name $DeploymentName --endpoint-name $EndpointName --resource-group $ResourceGroup --workspace-name $Workspace -o none 2>$null
$Action = if ($LASTEXITCODE -eq 0) { "update" } else { "create" }

Write-Host "Running 'online-deployment $Action' for '$DeploymentName' (YAML: $DeploymentYamlPath). This usually takes 10-15 minutes..."
az ml online-deployment $Action `
    --file $DeploymentYamlPath `
    --resource-group $ResourceGroup `
    --workspace-name $Workspace `
    -o none

if ($LASTEXITCODE -ne 0) {
    Write-Host "See the container logs with:" -ForegroundColor Yellow
    Write-Host "  az ml online-deployment get-logs --name $DeploymentName --endpoint-name $EndpointName --resource-group $ResourceGroup --workspace-name $Workspace"
    throw "Online deployment $Action failed."
}

# 4. All traffic to this deployment (single quoted argument - see Step 5)
az ml online-endpoint update `
    --name $EndpointName `
    --traffic "$DeploymentName=100" `
    --resource-group $ResourceGroup `
    --workspace-name $Workspace `
    -o none

if ($LASTEXITCODE -ne 0) { throw "Traffic update failed." }

# 5. Smoke test (full path so az also understands it on Linux, e.g. in the CI/CD pipeline)
if (Test-Path $RequestFile) {
    $RequestFile = (Resolve-Path $RequestFile).Path
    Write-Host "Smoke test with $RequestFile"
    az ml online-endpoint invoke `
        --name $EndpointName `
        --request-file $RequestFile `
        --resource-group $ResourceGroup `
        --workspace-name $Workspace
}

az ml online-endpoint show `
    --name $EndpointName `
    --resource-group $ResourceGroup `
    --workspace-name $Workspace `
    --query "{name:name, traffic:traffic, scoring_uri:scoring_uri}" -o json

Write-Host "PROD endpoint ready, serving $ModelId" -ForegroundColor Green
