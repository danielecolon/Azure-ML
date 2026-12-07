param(
    [Parameter(Mandatory = $true)]
    [string]$randomString,

    [string]$ParentJobName,
    [string]$ModelName,

    # Optional override: the name of the best child job (copy it from Studio if auto-detection fails)
    [string]$BestChildJobName
)

## Registers the BEST model produced by the AutoML job as an MLflow model in the workspace model registry.
## The registered model is what the real-time and batch endpoints deploy.

$Project = "azureml-$randomString"
$ResourceGroup = "rg-$Project"
$Workspace = "ws-$Project"

if (-not $ParentJobName) { $ParentJobName = "automl-classification-$randomString" }
if (-not $ModelName)     { $ModelName     = "loan-approval-$randomString" }

Write-Host "Looking up AutoML job: $ParentJobName"

$JobJson = az ml job show `
    --name $ParentJobName `
    --resource-group $ResourceGroup `
    --workspace-name $Workspace `
    -o json

if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($JobJson)) {
    throw "AutoML job '$ParentJobName' not found."
}

$Job = $JobJson | ConvertFrom-Json

if ($Job.status -ne "Completed") {
    throw "AutoML job '$ParentJobName' status is '$($Job.status)'. Wait until it is 'Completed' and run this script again."
}

# AutoML records the best trial on the parent job
if (-not $BestChildJobName) {
    $BestChildJobName = $Job.tags.automl_best_child_run_id
}
if (-not $BestChildJobName) {
    $BestChildJobName = $Job.properties.automl_best_child_run_id
}
if (-not $BestChildJobName) {
    throw "Could not find the best child job. In Studio open the job > Models tab, copy the best trial's job name and pass it with -BestChildJobName."
}

# Existing versions of the model (used for the next version number and to avoid re-registering)
$ExistingVersions = @()
$ExistingVersionsJson = az ml model list `
    --name $ModelName `
    --resource-group $ResourceGroup `
    --workspace-name $Workspace `
    -o json 2>$null

if (-not [string]::IsNullOrWhiteSpace($ExistingVersionsJson)) {
    $ExistingVersions = @($ExistingVersionsJson | ConvertFrom-Json)
}

function Get-NextModelVersion {
    $NumericVersions = @()
    foreach ($Version in $script:ExistingVersions) {
        $ParsedVersion = 0
        if ([int]::TryParse($Version.version, [ref]$ParsedVersion)) {
            $NumericVersions += $ParsedVersion
        }
    }
    if ($NumericVersions.Count -eq 0) { return 1 }
    return (($NumericVersions | Measure-Object -Maximum).Maximum) + 1
}

$SameTrialVersions = @($ExistingVersions | Where-Object { $_.tags.best_child_job -eq $BestChildJobName })
$FixedVersion = $SameTrialVersions | Where-Object { $_.tags.env_fix } | Select-Object -First 1
$RawVersion   = $SameTrialVersions | Where-Object { -not $_.tags.env_fix } | Select-Object -First 1

Write-Host "Resource Group: $ResourceGroup"
Write-Host "Workspace: $Workspace"
Write-Host "Parent Job: $ParentJobName"
Write-Host "Best Child Job: $BestChildJobName"
Write-Host "Model Name: $ModelName"

if ($FixedVersion) {
    Write-Host "Model from $BestChildJobName is already registered (with environment fix): azureml:${ModelName}:$($FixedVersion.version)" -ForegroundColor Green
    return
}

# 1. Register the model straight from the AutoML trial output (AutoML saves it under outputs/mlflow-model)
if ($RawVersion) {
    $SourceVersion = $RawVersion.version
    Write-Host "Model from $BestChildJobName is already registered as version $SourceVersion - reusing it."
}
else {
    $SourceVersion = Get-NextModelVersion
    $ModelPath = "azureml://jobs/$BestChildJobName/outputs/artifacts/paths/outputs/mlflow-model/"

    Write-Host "Registering best AutoML model as version $SourceVersion"
    Write-Host "Model Path: $ModelPath"

    az ml model create `
        --name $ModelName `
        --version $SourceVersion `
        --type mlflow_model `
        --path $ModelPath `
        --description "Best model from AutoML job $ParentJobName" `
        --tags "env=demo" "source_job=$ParentJobName" "best_child_job=$BestChildJobName" `
        --resource-group $ResourceGroup `
        --workspace-name $Workspace `
        -o none

    if ($LASTEXITCODE -ne 0) { throw "Model registration failed." }
    $ExistingVersions += [pscustomobject]@{ version = "$SourceVersion" }
}

# 2. Fix the model's environment.
#    AutoML writes a conda.yaml that pins bokeh==3.x while also pinning azureml-train-automl-runtime,
#    which requires bokeh<3.0.0. Online deployments still work, but BATCH deployments fail with
#    "Image build failed ... ResolutionImpossible". Download the model, relax the pin and register it again.
$TempFolder = Join-Path ([System.IO.Path]::GetTempPath()) "aml-model-$ModelName-$SourceVersion"
if (Test-Path $TempFolder) { Remove-Item $TempFolder -Recurse -Force }
New-Item -ItemType Directory -Path $TempFolder | Out-Null

Write-Host "Downloading version $SourceVersion to fix its environment..."
az ml model download `
    --name $ModelName `
    --version $SourceVersion `
    --download-path $TempFolder `
    --resource-group $ResourceGroup `
    --workspace-name $Workspace `
    -o none

if ($LASTEXITCODE -ne 0) { throw "Model download failed." }

$MLmodelFile = Get-ChildItem -Path $TempFolder -Recurse -Filter "MLmodel" | Select-Object -First 1
if (-not $MLmodelFile) { throw "MLmodel file not found in downloaded model ($TempFolder)." }
$LocalModelFolder = $MLmodelFile.DirectoryName

$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$Changed = $false
foreach ($FileName in @("conda.yaml", "requirements.txt")) {
    $FilePath = Join-Path $LocalModelFolder $FileName
    if (-not (Test-Path $FilePath)) { continue }

    $Content = [System.IO.File]::ReadAllText($FilePath)
    if ($Content -match "azureml-train-automl-runtime" -and $Content -match "bokeh==") {
        $Content = $Content -replace "bokeh==[^\s]+", "bokeh<3.0.0"
        [System.IO.File]::WriteAllText($FilePath, $Content, $Utf8NoBom)
        Write-Host "Fixed bokeh pin in $FileName"
        $Changed = $true
    }
}

if (-not $Changed) {
    Write-Host "No environment fix needed." -ForegroundColor Green
    Write-Host "Model registered: azureml:${ModelName}:$SourceVersion" -ForegroundColor Green
    Remove-Item $TempFolder -Recurse -Force
    return
}

$FixedVersionNumber = Get-NextModelVersion
Write-Host "Registering fixed model as version $FixedVersionNumber"

az ml model create `
    --name $ModelName `
    --version $FixedVersionNumber `
    --type mlflow_model `
    --path $LocalModelFolder `
    --description "Best model from AutoML job $ParentJobName (environment fixed: bokeh below 3.0)" `
    --tags "env=demo" "source_job=$ParentJobName" "best_child_job=$BestChildJobName" "env_fix=bokeh-below-3" "fixed_from_version=$SourceVersion" `
    --resource-group $ResourceGroup `
    --workspace-name $Workspace `
    --query "{name:name, version:version, type:type}" -o table

if ($LASTEXITCODE -ne 0) { throw "Fixed model registration failed." }

Remove-Item $TempFolder -Recurse -Force

Write-Host "Model registered: azureml:${ModelName}:$FixedVersionNumber (use this version for deployments)" -ForegroundColor Green
