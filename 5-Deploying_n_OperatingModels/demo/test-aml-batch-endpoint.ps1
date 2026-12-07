param(
    [Parameter(Mandatory = $true)]
    [string]$randomString,

    [string]$EndpointName,
    [string]$BatchDataFolderPath = ".\data_batch",
    [string]$InputDataAssetName,
    [string]$DownloadPath = ".\batch-output",
    [switch]$NoWait,

    # Upload .\data_batch again as a NEW version of the input data asset (use after editing the CSV files)
    [switch]$RefreshInput
)

## 1. Uploads .\data_batch (CSV files WITHOUT the LoanApproved column) as a uri_folder data asset
##    NOTE: ExistingCustomer must be True/False - the model was trained with it as a boolean
## 2. Invokes the batch endpoint - this starts a scoring job on the compute cluster
## 3. Waits for the job and downloads predictions.csv

$Project = "azureml-$randomString"
$ResourceGroup = "rg-$Project"
$Workspace = "ws-$Project"

if (-not $EndpointName)       { $EndpointName       = "loan-$randomString-batch" }
if (-not $InputDataAssetName) { $InputDataAssetName = "loan-batch-input-$randomString" }

# 1. Create the input data asset if it does not exist yet (or a new version with -RefreshInput)
$InputVersion = az ml data show `
    --name $InputDataAssetName `
    --label latest `
    --resource-group $ResourceGroup `
    --workspace-name $Workspace `
    --query version -o tsv 2>$null

if ([string]::IsNullOrWhiteSpace($InputVersion) -or $RefreshInput) {
    if (-not (Test-Path $BatchDataFolderPath)) {
        throw "Batch data folder not found: $BatchDataFolderPath"
    }

    $ParsedVersion = 0
    if ([int]::TryParse($InputVersion, [ref]$ParsedVersion)) { $InputVersion = "$($ParsedVersion + 1)" } else { $InputVersion = "1" }

    Write-Host "Creating batch input data asset: ${InputDataAssetName}:$InputVersion from $BatchDataFolderPath"

    az ml data create `
        --name $InputDataAssetName `
        --version $InputVersion `
        --type uri_folder `
        --path $BatchDataFolderPath `
        --description "Unlabeled loan applications for batch scoring" `
        --resource-group $ResourceGroup `
        --workspace-name $Workspace `
        -o none

    if ($LASTEXITCODE -ne 0) { throw "Batch input data asset creation failed." }
}
else {
    Write-Host "Using existing batch input data asset: ${InputDataAssetName}:$InputVersion (use -RefreshInput to upload .\data_batch again)"
}

# 2. Invoke the batch endpoint
Write-Host "Invoking batch endpoint: $EndpointName"

$JobName = az ml batch-endpoint invoke `
    --name $EndpointName `
    --input "azureml:${InputDataAssetName}:$InputVersion" `
    --resource-group $ResourceGroup `
    --workspace-name $Workspace `
    --query name -o tsv

if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($JobName)) { throw "Batch endpoint invoke failed." }

Write-Host "Batch scoring job started: $JobName" -ForegroundColor Green

if ($NoWait) {
    Write-Host "Check it later with:"
    Write-Host "  az ml job show --name $JobName --resource-group $ResourceGroup --workspace-name $Workspace --query status -o tsv"
    Write-Host "  az ml job download --name $JobName --output-name score --download-path $DownloadPath --resource-group $ResourceGroup --workspace-name $Workspace"
    return
}

# 3. Wait for the job (the cluster may need a few minutes to scale up from 0 nodes)
Write-Host "Waiting for job to finish (cluster may need to scale up from 0 nodes)..."
az ml job stream --name $JobName --resource-group $ResourceGroup --workspace-name $Workspace

$Status = az ml job show --name $JobName --resource-group $ResourceGroup --workspace-name $Workspace --query status -o tsv
Write-Host "Job status: $Status"

if ($Status -ne "Completed") { throw "Batch scoring job did not complete. Check the job in Azure ML Studio." }

# 4. Download predictions
az ml job download `
    --name $JobName `
    --output-name score `
    --download-path $DownloadPath `
    --resource-group $ResourceGroup `
    --workspace-name $Workspace

$Predictions = Get-ChildItem -Path $DownloadPath -Recurse -Filter "predictions.csv" | Select-Object -First 1
if ($Predictions) {
    Write-Host "Predictions: $($Predictions.FullName)" -ForegroundColor Green
    Get-Content $Predictions.FullName
}
