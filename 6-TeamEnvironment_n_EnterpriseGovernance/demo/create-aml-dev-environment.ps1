param(
    [Parameter(Mandatory = $true)]
    [string]$randomString,

    [int]$MaxTrials = 6,
    [string]$JobName
)

## Builds the DEV (team) environment by re-using the Step 5 scripts:
##   workspace -> data asset -> compute cluster -> AutoML job (waits) -> register best model
## Skip this if you still have the Step 5 workspace with a registered loan-approval-<n> model.
## Takes ~30-40 minutes (mostly the AutoML job).

$Step5Folder = Join-Path $PSScriptRoot "..\..\5-Deploying_n_OperatingModels\demo"
if (-not (Test-Path $Step5Folder)) {
    throw "Step 5 demo folder not found: $Step5Folder"
}
$Step5Folder = (Resolve-Path $Step5Folder).Path

if (-not $JobName) { $JobName = "automl-classification-$randomString" }

Write-Host "Building DEV environment from Step 5 scripts in $Step5Folder" -ForegroundColor Cyan

# The Step 5 scripts use relative paths (.\data_train) and write their YAML files to the current folder
Push-Location $Step5Folder
try {
    Write-Host "`n[1/5] Workspace (Step 1)" -ForegroundColor Cyan
    .\create-aml-workspace.ps1 $randomString

    Write-Host "`n[2/5] Training data asset (Step 2)" -ForegroundColor Cyan
    .\create-aml-data-asset.ps1 $randomString -DataFolderPath .\data_train

    Write-Host "`n[3/5] Compute cluster (Step 3)" -ForegroundColor Cyan
    .\create-aml-compute-cluster.ps1 $randomString

    Write-Host "`n[4/5] AutoML job (Step 4) - waiting for it to finish..." -ForegroundColor Cyan
    .\create-aml-automl-job.ps1 $randomString -TargetColumnName LoanApproved -JobName $JobName -MaxTrials $MaxTrials -Stream

    Write-Host "`n[5/5] Register best model (Step 5)" -ForegroundColor Cyan
    .\register-best-automl-model.ps1 $randomString -ParentJobName $JobName
}
finally {
    Pop-Location
}

Write-Host "`nDEV environment ready: rg-azureml-$randomString / ws-azureml-$randomString with model loan-approval-$randomString" -ForegroundColor Green
