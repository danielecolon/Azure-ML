param(
    [Parameter(Mandatory = $true)]
    [string]$randomString,

    [Parameter(Mandatory = $true)]
    [string]$TargetColumnName,

    [string]$DataAssetName,
    [string]$DataAssetVersion,
    [string]$JobName,
    [string]$ComputeCluster,
    [string]$ExperimentName = "loan-approval-automl",
    [string]$PrimaryMetric = "accuracy",
    [int]$MaxTrials = 10,
    [int]$MaxConcurrentTrials = 3,
    [int]$TimeoutMinutes = 60,
    [int]$TrialTimeoutMinutes = 20,
    [switch]$Stream
)

## Submits an AutoML CLASSIFICATION job (same idea as Step 4, but from the CLI)
## Prerequisites: create-aml-compute-cluster.ps1 and create-aml-data-asset.ps1

$Project = "azureml-$randomString"
$ResourceGroup = "rg-$Project"
$Workspace = "ws-$Project"

if (-not $DataAssetName)  { $DataAssetName  = "data-$randomString" }
if (-not $JobName)        { $JobName        = "automl-classification-$randomString" }
if (-not $ComputeCluster) { $ComputeCluster = "compute-$randomString-cluster" }

# Concurrent trials cannot exceed the number of nodes in the cluster (max 3 in create-aml-compute-cluster.ps1)
if ($MaxConcurrentTrials -gt $MaxTrials) { $MaxConcurrentTrials = $MaxTrials }

# Job names must be unique in a workspace
az ml job show --name $JobName --resource-group $ResourceGroup --workspace-name $Workspace -o none 2>$null
if ($LASTEXITCODE -eq 0) {
    throw "A job named '$JobName' already exists. Use -JobName to pick a new name (e.g. -JobName automl-classification-$randomString-v2)."
}

# Resolve the latest version of the data asset if none was supplied
if (-not $DataAssetVersion) {
    $DataAssetVersion = az ml data show `
        --name $DataAssetName `
        --label latest `
        --resource-group $ResourceGroup `
        --workspace-name $Workspace `
        --query version -o tsv 2>$null

    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($DataAssetVersion)) {
        throw "Data asset '$DataAssetName' not found. Run .\create-aml-data-asset.ps1 $randomString -DataFolderPath .\data_train first."
    }
}

$JobYaml = @"
`$schema: https://azuremlschemas.azureedge.net/latest/autoMLJob.schema.json
type: automl
task: classification
name: $JobName
experiment_name: $ExperimentName
description: AutoML classification job - predict $TargetColumnName
compute: azureml:$ComputeCluster

primary_metric: $PrimaryMetric
target_column_name: $TargetColumnName
log_verbosity: info

training_data:
  path: azureml:${DataAssetName}:$DataAssetVersion
  type: mltable

limits:
  timeout_minutes: $TimeoutMinutes
  trial_timeout_minutes: $TrialTimeoutMinutes
  max_trials: $MaxTrials
  max_concurrent_trials: $MaxConcurrentTrials
  enable_early_termination: true

featurization:
  mode: auto

tags:
  env: demo
  step: "5"
"@

$YamlPath = "automl-job.yml"

$JobYaml | Out-File -FilePath $YamlPath -Encoding utf8

Write-Host "Submitting Azure ML AutoML Job: $JobName"
Write-Host "Resource Group: $ResourceGroup"
Write-Host "Workspace: $Workspace"
Write-Host "Compute Cluster: $ComputeCluster"
Write-Host "Training Data: azureml:${DataAssetName}:$DataAssetVersion"
Write-Host "Target Column: $TargetColumnName"
Write-Host "Primary Metric: $PrimaryMetric"
Write-Host "Max Trials: $MaxTrials (concurrent: $MaxConcurrentTrials)"
Write-Host "Timeout: $TimeoutMinutes minutes"
Write-Host "YAML File: $YamlPath"

az ml job create `
    --file $YamlPath `
    --resource-group $ResourceGroup `
    --workspace-name $Workspace `
    --query "{name:name, status:status, studio:services.Studio.endpoint}" -o json

if ($LASTEXITCODE -ne 0) { throw "AutoML job submission failed." }

Write-Host "AutoML job submitted. Open the Studio link above to watch the trials." -ForegroundColor Green
Write-Host "Check status:"
Write-Host "  az ml job show --name $JobName --resource-group $ResourceGroup --workspace-name $Workspace --query status -o tsv"

if ($Stream) {
    az ml job stream --name $JobName --resource-group $ResourceGroup --workspace-name $Workspace
}
