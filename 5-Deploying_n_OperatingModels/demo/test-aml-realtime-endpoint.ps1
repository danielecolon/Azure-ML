param(
    [Parameter(Mandatory = $true)]
    [string]$randomString,

    [string]$EndpointName,
    [string]$RequestFile = ".\sample-loan-request.json",

    # Optional: force the request to a specific deployment (e.g. green) regardless of traffic split
    [string]$DeploymentName
)

## Calls the real-time endpoint two ways:
##   1. Azure CLI  (az ml online-endpoint invoke)
##   2. Plain REST (scoring URI + key) - this is how an application would call the model

$Project = "azureml-$randomString"
$ResourceGroup = "rg-$Project"
$Workspace = "ws-$Project"

if (-not $EndpointName) { $EndpointName = "loan-$randomString-rt" }

if (-not (Test-Path $RequestFile)) {
    throw "Request file not found: $RequestFile"
}

Write-Host "Endpoint: $EndpointName"
Write-Host "Request File: $RequestFile"
Get-Content $RequestFile | Write-Host -ForegroundColor DarkGray

# 1. Azure CLI
Write-Host ""
Write-Host "1) az ml online-endpoint invoke" -ForegroundColor Cyan

$InvokeArgs = @(
    "--name", $EndpointName,
    "--request-file", $RequestFile,
    "--resource-group", $ResourceGroup,
    "--workspace-name", $Workspace
)
if ($DeploymentName) { $InvokeArgs += @("--deployment-name", $DeploymentName) }

az ml online-endpoint invoke @InvokeArgs

if ($LASTEXITCODE -ne 0) { throw "Endpoint invoke failed." }

# 2. REST call
Write-Host ""
Write-Host "2) REST call with Invoke-RestMethod" -ForegroundColor Cyan

$ScoringUri = az ml online-endpoint show `
    --name $EndpointName `
    --resource-group $ResourceGroup `
    --workspace-name $Workspace `
    --query scoring_uri -o tsv

$Key = az ml online-endpoint get-credentials `
    --name $EndpointName `
    --resource-group $ResourceGroup `
    --workspace-name $Workspace `
    --query primaryKey -o tsv

$Headers = @{
    "Authorization" = "Bearer $Key"
    "Content-Type"  = "application/json"
}
if ($DeploymentName) { $Headers["azureml-model-deployment"] = $DeploymentName }

Write-Host "POST $ScoringUri"

$Response = Invoke-RestMethod `
    -Method Post `
    -Uri $ScoringUri `
    -Headers $Headers `
    -Body (Get-Content $RequestFile -Raw)

Write-Host "Prediction (LoanApproved): $($Response | ConvertTo-Json -Compress)" -ForegroundColor Green
