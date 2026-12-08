param(
    # Optional: a new 4-digit number is generated when you leave it out (same rule as create-aml-workspace.ps1)
    [string]$suffix = (-join ((0..9) | Get-Random -Count 4)),

    [int]$MaxTrials = 6,
    [string]$JobName
)

## Builds the DEV (team) environment by re-using the Step 5 scripts:
##   workspace -> data asset -> compute cluster -> AutoML job (waits) -> register best model
## Skip this if you still have the Step 5 workspace with a registered loan-approval-<n> model.
## Takes ~30-40 minutes (mostly the AutoML job).
##
## The number is also saved in $suffix in your PowerShell session, so the next scripts can use it:
##   .\create-aml-registry.ps1 $suffix

# Make the number available to the other scripts after this one finishes (only lasts for this terminal session)
$global:suffix = $suffix
Write-Host "suffix: $suffix  (saved in `$suffix for the other scripts)" -ForegroundColor Yellow

$Step5Folder = Join-Path $PSScriptRoot "..\..\5-Deploying_n_OperatingModels\demo"
if (-not (Test-Path $Step5Folder)) {
    throw "Step 5 demo folder not found: $Step5Folder"
}
$Step5Folder = (Resolve-Path $Step5Folder).Path

if (-not $JobName) { $JobName = "automl-classification-$suffix" }

Write-Host "Building DEV environment from Step 5 scripts in $Step5Folder" -ForegroundColor Cyan

# The Step 5 scripts use relative paths (.\data_train) and write their YAML files to the current folder
Push-Location $Step5Folder
try {
    Write-Host "`n[1/5] Workspace (Step 1)" -ForegroundColor Cyan
    .\create-aml-workspace.ps1 $suffix

    Write-Host "`n[2/5] Training data asset (Step 2)" -ForegroundColor Cyan
    .\create-aml-data-asset.ps1 $suffix -DataFolderPath .\data_train

    Write-Host "`n[3/5] Compute cluster (Step 3)" -ForegroundColor Cyan
    .\create-aml-compute-cluster.ps1 $suffix

    Write-Host "`n[4/5] AutoML job (Step 4) - waiting for it to finish..." -ForegroundColor Cyan
    .\create-aml-automl-job.ps1 $suffix -TargetColumnName LoanApproved -JobName $JobName -MaxTrials $MaxTrials -Stream

    Write-Host "`n[5/5] Register best model (Step 5)" -ForegroundColor Cyan
    .\register-best-automl-model.ps1 $suffix -ParentJobName $JobName
}
finally {
    Pop-Location
}

Write-Host "`nDEV environment ready: rg-azureml-$suffix / ws-azureml-$suffix with model loan-approval-$suffix" -ForegroundColor Green
Write-Host "suffix: $suffix" -ForegroundColor Yellow
Write-Host "Use it in the next scripts, e.g.  .\create-aml-registry.ps1 `$suffix"
Write-Host "In a new terminal, set it again first:  `$suffix = `"$suffix`""
