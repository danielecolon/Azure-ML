param(
    [Parameter(Mandatory = $true)]
    [string]$randomString,

    # Used only if the model is not registered yet (calls register-best-automl-model.ps1 for you)
    [string]$ParentJobName,

    [string]$ModelName,
    [string]$ModelVersion,
    [string]$EndpointName,

    # Blue/green: first run creates "blue" with 100% traffic.
    # Run again with -DeploymentName green -TrafficPercent 10 to send 10% of traffic to a new deployment.
    [string]$DeploymentName = "blue",
    [ValidateRange(0, 100)]
    [int]$TrafficPercent = 100,
    [string]$ExistingDeploymentName = "blue",

    # Only change the traffic split - skip creating/updating the deployment (e.g. to promote green)
    [switch]$TrafficOnly,

    [string]$InstanceType = "Standard_DS3_v2",
    [int]$InstanceCount = 1
)

## Creates a managed ONLINE (real-time) endpoint and deploys the registered MLflow model to it.
## MLflow models are "no-code" deployments: no scoring script or environment is needed.
## NOTE: an online deployment is billed for every hour it exists - run remove-aml-endpoints.ps1 when finished.

$Project = "azureml-$randomString"
$ResourceGroup = "rg-$Project"
$Workspace = "ws-$Project"

if (-not $ModelName)     { $ModelName     = "loan-approval-$randomString" }
if (-not $EndpointName)  { $EndpointName  = "loan-$randomString-rt" }
if (-not $ParentJobName) { $ParentJobName = "automl-classification-$randomString" }

function Get-LatestModelVersion {
    az ml model show `
        --name $ModelName `
        --label latest `
        --resource-group $ResourceGroup `
        --workspace-name $Workspace `
        --query version -o tsv 2>$null
}

if (-not $TrafficOnly) {

    # 1. Make sure the model is registered
    if (-not $ModelVersion) {
        $ModelVersion = Get-LatestModelVersion

        if ([string]::IsNullOrWhiteSpace($ModelVersion)) {
            Write-Host "Model '$ModelName' is not registered yet. Registering best model from job '$ParentJobName'..." -ForegroundColor Yellow
            & (Join-Path $PSScriptRoot "register-best-automl-model.ps1") -randomString $randomString -ParentJobName $ParentJobName -ModelName $ModelName
            $ModelVersion = Get-LatestModelVersion
        }

        if ([string]::IsNullOrWhiteSpace($ModelVersion)) {
            throw "Model '$ModelName' not found. Run .\register-best-automl-model.ps1 $randomString first."
        }
    }

    Write-Host "Resource Group: $ResourceGroup"
    Write-Host "Workspace: $Workspace"
    Write-Host "Endpoint: $EndpointName"
    Write-Host "Deployment: $DeploymentName"
    Write-Host "Model: azureml:${ModelName}:$ModelVersion"
    Write-Host "Instance Type: $InstanceType x $InstanceCount"

    # 2. Create the endpoint (if it does not exist)
    az ml online-endpoint show --name $EndpointName --resource-group $ResourceGroup --workspace-name $Workspace -o none 2>$null
    if ($LASTEXITCODE -ne 0) {

        $EndpointYaml = @"
`$schema: https://azuremlschemas.azureedge.net/latest/managedOnlineEndpoint.schema.json
name: $EndpointName
auth_mode: key
description: Real-time loan approval endpoint (Azure ML Step 5 demo)
tags:
  env: demo
"@
        $EndpointYamlPath = "realtime-endpoint.yml"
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

    # 3. Create or update the deployment
    $DeploymentYaml = @"
`$schema: https://azuremlschemas.azureedge.net/latest/managedOnlineDeployment.schema.json
name: $DeploymentName
endpoint_name: $EndpointName
model: azureml:${ModelName}:$ModelVersion
instance_type: $InstanceType
instance_count: $InstanceCount
"@
    $DeploymentYamlPath = "realtime-deployment-$DeploymentName.yml"
    $DeploymentYaml | Out-File -FilePath $DeploymentYamlPath -Encoding utf8

    az ml online-deployment show --name $DeploymentName --endpoint-name $EndpointName --resource-group $ResourceGroup --workspace-name $Workspace -o none 2>$null
    $DeploymentExists = ($LASTEXITCODE -eq 0)
    $Action = if ($DeploymentExists) { "update" } else { "create" }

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
}

# 4. Route traffic
#    Both deployments are always listed (e.g. "blue=0 green=100") so the split is explicit.
if ($DeploymentName -eq $ExistingDeploymentName) {
    $Traffic = @("$DeploymentName=$TrafficPercent")
}
else {
    az ml online-deployment show --name $ExistingDeploymentName --endpoint-name $EndpointName --resource-group $ResourceGroup --workspace-name $Workspace -o none 2>$null
    if ($LASTEXITCODE -eq 0) {
        $Traffic = @("$ExistingDeploymentName=$(100 - $TrafficPercent)", "$DeploymentName=$TrafficPercent")
    }
    else {
        $Traffic = @("$DeploymentName=$TrafficPercent")
    }
}

# --traffic takes the whole split as ONE argument: "blue=90 green=10"
$TrafficArg = $Traffic -join ' '
Write-Host "Setting traffic: $TrafficArg"
az ml online-endpoint update `
    --name $EndpointName `
    --traffic "$TrafficArg" `
    --resource-group $ResourceGroup `
    --workspace-name $Workspace `
    -o none

if ($LASTEXITCODE -ne 0) { throw "Traffic update failed." }

az ml online-endpoint show `
    --name $EndpointName `
    --resource-group $ResourceGroup `
    --workspace-name $Workspace `
    --query "{name:name, state:provisioning_state, traffic:traffic, scoring_uri:scoring_uri}" -o json

Write-Host "Real-time endpoint ready. Test it with:" -ForegroundColor Green
Write-Host "  .\test-aml-realtime-endpoint.ps1 $randomString"
