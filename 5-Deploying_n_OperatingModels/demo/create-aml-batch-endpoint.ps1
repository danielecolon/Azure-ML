param(
    [Parameter(Mandatory = $true)]
    [string]$randomString,

    [string]$ModelName,
    [string]$ModelVersion,
    [string]$EndpointName,
    [string]$DeploymentName = "blue",
    [string]$ComputeCluster,
    [int]$InstanceCount = 1,
    [int]$MiniBatchSize = 10
)

## Creates a BATCH endpoint and deploys the registered MLflow model to it.
## Batch deployments run on the compute cluster (scales to 0 when idle), so there is no cost while idle.

$Project = "azureml-$randomString"
$ResourceGroup = "rg-$Project"
$Workspace = "ws-$Project"

if (-not $ModelName)      { $ModelName      = "loan-approval-$randomString" }
if (-not $EndpointName)   { $EndpointName   = "loan-$randomString-batch" }
if (-not $ComputeCluster) { $ComputeCluster = "compute-$randomString-cluster" }

if (-not $ModelVersion) {
    $ModelVersion = az ml model show `
        --name $ModelName `
        --label latest `
        --resource-group $ResourceGroup `
        --workspace-name $Workspace `
        --query version -o tsv 2>$null

    if ([string]::IsNullOrWhiteSpace($ModelVersion)) {
        throw "Model '$ModelName' not found. Run .\register-best-automl-model.ps1 $randomString first."
    }
}

Write-Host "Resource Group: $ResourceGroup"
Write-Host "Workspace: $Workspace"
Write-Host "Batch Endpoint: $EndpointName"
Write-Host "Deployment: $DeploymentName"
Write-Host "Model: azureml:${ModelName}:$ModelVersion"
Write-Host "Compute Cluster: $ComputeCluster"

# 1. Create the batch endpoint (if it does not exist)
az ml batch-endpoint show --name $EndpointName --resource-group $ResourceGroup --workspace-name $Workspace -o none 2>$null
if ($LASTEXITCODE -ne 0) {

    $EndpointYaml = @"
`$schema: https://azuremlschemas.azureedge.net/latest/batchEndpoint.schema.json
name: $EndpointName
description: Batch loan approval endpoint (Azure ML Step 5 demo)
tags:
  env: demo
"@
    $EndpointYamlPath = "batch-endpoint.yml"
    $EndpointYaml | Out-File -FilePath $EndpointYamlPath -Encoding utf8

    Write-Host "Creating batch endpoint: $EndpointName (YAML: $EndpointYamlPath)"
    az ml batch-endpoint create `
        --file $EndpointYamlPath `
        --resource-group $ResourceGroup `
        --workspace-name $Workspace `
        -o none

    if ($LASTEXITCODE -ne 0) { throw "Batch endpoint creation failed." }
}
else {
    Write-Host "Batch endpoint already exists: $EndpointName"
}

# 2. Create or update the batch deployment
$DeploymentYaml = @"
`$schema: https://azuremlschemas.azureedge.net/latest/modelBatchDeployment.schema.json
name: $DeploymentName
endpoint_name: $EndpointName
type: model
model: azureml:${ModelName}:$ModelVersion
compute: azureml:$ComputeCluster
resources:
  instance_count: $InstanceCount
settings:
  max_concurrency_per_instance: 2
  mini_batch_size: $MiniBatchSize
  output_action: append_row
  output_file_name: predictions.csv
  retry_settings:
    max_retries: 3
    timeout: 300
  error_threshold: -1
  logging_level: info
"@
$DeploymentYamlPath = "batch-deployment-$DeploymentName.yml"
$DeploymentYaml | Out-File -FilePath $DeploymentYamlPath -Encoding utf8

az ml batch-deployment show --name $DeploymentName --endpoint-name $EndpointName --resource-group $ResourceGroup --workspace-name $Workspace -o none 2>$null
$Action = if ($LASTEXITCODE -eq 0) { "update" } else { "create" }

Write-Host "Running 'batch-deployment $Action' for '$DeploymentName' (YAML: $DeploymentYamlPath)..."
az ml batch-deployment $Action `
    --file $DeploymentYamlPath `
    --resource-group $ResourceGroup `
    --workspace-name $Workspace `
    -o none

if ($LASTEXITCODE -ne 0) { throw "Batch deployment $Action failed." }

# 3. Make it the default deployment so invoke does not need --deployment-name
az ml batch-endpoint update `
    --name $EndpointName `
    --set defaults.deployment_name=$DeploymentName `
    --resource-group $ResourceGroup `
    --workspace-name $Workspace `
    -o none

if ($LASTEXITCODE -ne 0) { throw "Setting default deployment failed." }

az ml batch-endpoint show `
    --name $EndpointName `
    --resource-group $ResourceGroup `
    --workspace-name $Workspace `
    --query "{name:name, state:provisioning_state, default_deployment:defaults.deployment_name, scoring_uri:scoring_uri}" -o json

Write-Host "Batch endpoint ready. Test it with:" -ForegroundColor Green
Write-Host "  .\test-aml-batch-endpoint.ps1 $randomString"
