param(
    # 4-digit number used for every resource name. Leave it out to create a new one.
    # Required with -FromStep > 1 (to continue a run that already created the workspace).
    [string]$Suffix,

    # Run only part of the Quick run (step numbers are listed below / in test\README.md)
    [ValidateRange(1, 10)]
    [int]$FromStep = 1,
    [ValidateRange(1, 10)]
    [int]$ToStep = 10,

    # Always    : delete the resource group at the end, even if a step failed (default - avoids paying for a forgotten endpoint)
    # OnSuccess : delete it only if every step passed (keep resources to debug a failure)
    # Never     : never delete it (step 10 is skipped)
    [ValidateSet("Always", "OnSuccess", "Never")]
    [string]$Cleanup = "Always",

    # How long to wait for the AutoML job to reach Completed
    [int]$AutoMLTimeoutMinutes = 90
)

## Runs every command of the README "Quick run" section, in order, from the demo folder.
## After each command it checks in Azure that the step really worked, and waits where a step
## finishes in the background (workspace, compute cluster, AutoML job, resource group delete).
##
##  1  create-aml-workspace.ps1
##  2  create-aml-data-asset.ps1 -DataFolderPath .\data_train
##  3  create-aml-compute-cluster.ps1
##  4  create-aml-automl-job.ps1 -TargetColumnName LoanApproved -JobName automl-classification-<suffix>   (+ wait until Completed)
##  5  register-best-automl-model.ps1 -ParentJobName automl-classification-<suffix>
##  6  create-aml-realtime-endpoint.ps1
##  7  test-aml-realtime-endpoint.ps1
##  8  create-aml-batch-endpoint.ps1
##  9  test-aml-batch-endpoint.ps1   (predictions downloaded to test\output\batch-output-<suffix>)
## 10  remove-aml-endpoints.ps1 -DeleteResourceGroup   (+ wait until the resource group is gone)

# Do NOT use "Stop": in Windows PowerShell 5.1 it turns "az ... 2>$null" in the demo scripts into errors.
# Failures are detected with throw (the demo scripts throw too) and with the checks below.
$ErrorActionPreference = "Continue"

$TestDir = $PSScriptRoot
$DemoDir = Split-Path $TestDir -Parent

if ($FromStep -gt $ToStep) { throw "-FromStep ($FromStep) is after -ToStep ($ToStep)." }

if (-not $Suffix) {
    if ($FromStep -gt 1) { throw "-Suffix is required with -FromStep $FromStep (use the number of the workspace you created)." }
    $Suffix = -join ((0..9) | Get-Random -Count 4)
}

$ResourceGroup = "rg-azureml-$Suffix"
$Workspace     = "ws-azureml-$Suffix"
$DataAsset     = "data-$Suffix"
$ComputeName   = "compute-$Suffix-cluster"
$JobName       = "automl-classification-$Suffix"
$ModelName     = "loan-approval-$Suffix"
$OnlineName    = "loan-$Suffix-rt"
$BatchName     = "loan-$Suffix-batch"
$WsArgs        = @("--resource-group", $ResourceGroup, "--workspace-name", $Workspace)
$BatchDownload = ".\test\output\batch-output-$Suffix"   # relative to the demo folder (the scripts run there)

$LogDir = Join-Path $TestDir "logs"
New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
$LogFile = Join-Path $LogDir ("quick-run-{0}-{1}.log" -f $Suffix, (Get-Date).ToString("yyyyMMdd-HHmmss"))
Start-Transcript -Path $LogFile | Out-Null

$RunStart = Get-Date
$Results  = New-Object System.Collections.Generic.List[object]
$Failed   = $false
$PreflightPassed = $false

# ---------------------------------------------------------------- helpers

function Write-Section([string]$Text) {
    Write-Host ""
    Write-Host ("=" * 78) -ForegroundColor Cyan
    Write-Host ("{0}   [{1}]" -f $Text, (Get-Date).ToString("HH:mm:ss")) -ForegroundColor Cyan
    Write-Host ("=" * 78) -ForegroundColor Cyan
}

# Runs az, returns its trimmed output, or $null if az failed.
# Adds "-o tsv" when no output format is given: the user's az config may default to table/json output.
# SilentlyContinue keeps az's error output ("not found" while waiting, warnings) out of the transcript log.
function Invoke-Az {
    $ErrorActionPreference = "SilentlyContinue"
    $AzArgs = @($args)
    if (-not ($AzArgs -contains "-o" -or $AzArgs -contains "--output")) { $AzArgs += @("-o", "tsv") }
    $Out = & az @AzArgs 2>$null
    if ($LASTEXITCODE -ne 0) { return $null }
    return (($Out | Out-String).Trim())
}

function Assert-That([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw "CHECK FAILED: $Message" }
    Write-Host "  [OK] $Message" -ForegroundColor Green
}

# Calls $Probe every $IntervalSeconds until it returns $true. $Probe can throw to stop early (e.g. job Failed).
function Wait-Until {
    param(
        [string]$What,
        [scriptblock]$Probe,
        [int]$TimeoutMinutes,
        [int]$IntervalSeconds = 30
    )
    $Start    = Get-Date
    $Deadline = $Start.AddMinutes($TimeoutMinutes)
    Write-Host "  Waiting for: $What (timeout $TimeoutMinutes min, checking every $IntervalSeconds s)"
    while ($true) {
        $Done = @(& $Probe)
        if ($Done.Count -gt 0 -and $Done[-1] -eq $true) {
            Write-Host ("  Done after {0:mm\:ss}" -f ((Get-Date) - $Start))
            return
        }
        if ((Get-Date) -gt $Deadline) { throw "Timed out after $TimeoutMinutes minutes waiting for: $What" }
        Start-Sleep -Seconds $IntervalSeconds
    }
}

# Runs one of the demo scripts from the demo folder, like the README does
function Invoke-DemoScript([string]$Name, [hashtable]$Params) {
    $Path = Join-Path $DemoDir $Name
    $Shown = ($Params.GetEnumerator() | ForEach-Object {
        if ($_.Value -is [switch] -or $_.Value -is [bool]) { "-$($_.Key)" } else { "-$($_.Key) $($_.Value)" }
    }) -join " "
    Write-Host "> .\$Name $Shown" -ForegroundColor Yellow
    # Windows PowerShell 5.1: Start-Transcript logs az's error output even when a script hides it with 2>$null,
    # so every "does it exist yet?" lookup shows up in the log as "az : ERROR ... NativeCommandError".
    # SilentlyContinue drops those records. Failures still surface: the demo scripts throw, and every step is checked in Azure.
    & { $ErrorActionPreference = "SilentlyContinue"; & $Path @Params } | Out-Host
}

function Invoke-Step {
    param(
        [int]$Number,
        [string]$Name,
        [scriptblock]$Run,
        [scriptblock]$Check,
        [switch]$Force   # run even if outside -FromStep..-ToStep (cleanup after a failure)
    )
    if (-not $Force -and ($Number -lt $FromStep -or $Number -gt $ToStep)) {
        $Results.Add([pscustomobject]@{ Step = $Number; Name = $Name; Result = "Skipped"; Minutes = ""; Detail = "" })
        return
    }

    Write-Section "STEP $Number - $Name"
    $Start = Get-Date
    try {
        & $Run
        Write-Host ""
        Write-Host "Checking step $Number..." -ForegroundColor Cyan
        & $Check
        $Minutes = "{0:N1}" -f ((Get-Date) - $Start).TotalMinutes
        $Results.Add([pscustomobject]@{ Step = $Number; Name = $Name; Result = "Passed"; Minutes = $Minutes; Detail = "" })
        Write-Host "STEP $Number PASSED ($Minutes min)" -ForegroundColor Green
    }
    catch {
        $Minutes = "{0:N1}" -f ((Get-Date) - $Start).TotalMinutes
        $Results.Add([pscustomobject]@{ Step = $Number; Name = $Name; Result = "FAILED"; Minutes = $Minutes; Detail = $_.Exception.Message })
        Write-Host "STEP $Number FAILED ($Minutes min): $($_.Exception.Message)" -ForegroundColor Red
        throw
    }
}

# ---------------------------------------------------------------- the steps

$Steps = @(
    @{
        Number = 1; Name = "Create workspace"
        Run    = { Invoke-DemoScript "create-aml-workspace.ps1" @{ suffix = $Suffix } }
        Check  = {
            Assert-That ((Invoke-Az group exists --name $ResourceGroup) -eq "true") "Resource group $ResourceGroup exists"
            Wait-Until "workspace $Workspace provisioning_state = Succeeded" -TimeoutMinutes 10 -IntervalSeconds 20 -Probe {
                # "az ml workspace show" has no provisioning state, so ask ARM for it
                $State = Invoke-Az resource show --resource-group $ResourceGroup --name $Workspace `
                    --resource-type Microsoft.MachineLearningServices/workspaces --query properties.provisioningState -o tsv
                Write-Host "    workspace state: $State"
                if ($State -eq "Failed") { throw "Workspace provisioning failed." }
                $State -eq "Succeeded"
            }
            Assert-That $true "Workspace $Workspace is Succeeded"
        }
    },
    @{
        Number = 2; Name = "Create training data asset"
        Run    = { Invoke-DemoScript "create-aml-data-asset.ps1" @{ suffix = $Suffix; DataFolderPath = ".\data_train" } }
        Check  = {
            $Version = Invoke-Az ml data show --name $DataAsset --label latest @WsArgs --query version -o tsv
            Assert-That (-not [string]::IsNullOrWhiteSpace($Version)) "Data asset $DataAsset exists (latest version: $Version)"
            $Type = Invoke-Az ml data show --name $DataAsset --version $Version @WsArgs --query type -o tsv
            Assert-That ($Type -eq "mltable") "Data asset type is mltable (got '$Type')"
        }
    },
    @{
        Number = 3; Name = "Create compute cluster"
        Run    = { Invoke-DemoScript "create-aml-compute-cluster.ps1" @{ suffix = $Suffix } }
        Check  = {
            Wait-Until "compute $ComputeName provisioning_state = Succeeded" -TimeoutMinutes 15 -IntervalSeconds 20 -Probe {
                $State = Invoke-Az ml compute show --name $ComputeName @WsArgs --query provisioning_state -o tsv
                Write-Host "    compute state: $State"
                if ($State -eq "Failed") { throw "Compute cluster provisioning failed." }
                $State -eq "Succeeded"
            }
            $Max = Invoke-Az ml compute show --name $ComputeName @WsArgs --query max_instances -o tsv
            Assert-That ($Max -eq "3") "Compute cluster $ComputeName is Succeeded with max 3 nodes (got $Max)"
        }
    },
    @{
        Number = 4; Name = "Submit AutoML job and wait until Completed"
        Run    = { Invoke-DemoScript "create-aml-automl-job.ps1" @{ suffix = $Suffix; TargetColumnName = "LoanApproved"; JobName = $JobName } }
        Check  = {
            $Status = Invoke-Az ml job show --name $JobName @WsArgs --query status -o tsv
            Assert-That (-not [string]::IsNullOrWhiteSpace($Status)) "AutoML job $JobName was submitted (status: $Status)"
            $Studio = Invoke-Az ml job show --name $JobName @WsArgs --query services.Studio.endpoint -o tsv
            if ($Studio) { Write-Host "  Studio: $Studio" }

            # ... wait for the AutoML job to be Completed ...  (README: ~15-30 minutes)
            $JobStart = Get-Date
            Wait-Until "AutoML job $JobName status = Completed" -TimeoutMinutes $AutoMLTimeoutMinutes -IntervalSeconds 60 -Probe {
                $Status = Invoke-Az ml job show --name $JobName @WsArgs --query status -o tsv
                Write-Host ("    [{0:hh\:mm\:ss}] job status: {1}" -f ((Get-Date) - $JobStart), $Status)
                if ($Status -in @("Failed", "Canceled", "CancelRequested", "NotResponding")) {
                    throw "AutoML job ended with status '$Status'. Open it in Studio to see why."
                }
                $Status -eq "Completed"
            }
            $Best = Invoke-Az ml job show --name $JobName @WsArgs --query "tags.automl_best_child_run_id" -o tsv
            if (-not $Best) { $Best = Invoke-Az ml job show --name $JobName @WsArgs --query "properties.automl_best_child_run_id" -o tsv }
            Assert-That (-not [string]::IsNullOrWhiteSpace($Best)) "AutoML job is Completed and recorded a best trial ($Best)"
        }
    },
    @{
        Number = 5; Name = "Register best model"
        Run    = { Invoke-DemoScript "register-best-automl-model.ps1" @{ suffix = $Suffix; ParentJobName = $JobName } }
        Check  = {
            $Version = Invoke-Az ml model show --name $ModelName --label latest @WsArgs --query version -o tsv
            Assert-That (-not [string]::IsNullOrWhiteSpace($Version)) "Model $ModelName is registered (latest version: $Version)"
            $Type = Invoke-Az ml model show --name $ModelName --version $Version @WsArgs --query type -o tsv
            Assert-That ($Type -eq "mlflow_model") "Model type is mlflow_model (got '$Type')"
            $Source = Invoke-Az ml model show --name $ModelName --version $Version @WsArgs --query tags.source_job -o tsv
            Assert-That ($Source -eq $JobName) "Latest model version comes from job $JobName (tag source_job = '$Source')"
            $Fix = Invoke-Az ml model show --name $ModelName --version $Version @WsArgs --query tags.env_fix -o tsv
            if ($Fix) { Write-Host "  Latest version has the environment fix (env_fix=$Fix)" }
            else      { Write-Host "  Latest version has no env_fix tag (the script found nothing to fix)" -ForegroundColor Yellow }
        }
    },
    @{
        Number = 6; Name = "Create real-time endpoint"
        Run    = { Invoke-DemoScript "create-aml-realtime-endpoint.ps1" @{ suffix = $Suffix } }
        Check  = {
            Wait-Until "online endpoint $OnlineName and deployment blue = Succeeded" -TimeoutMinutes 10 -IntervalSeconds 20 -Probe {
                $Ep  = Invoke-Az ml online-endpoint show --name $OnlineName @WsArgs --query provisioning_state -o tsv
                $Dep = Invoke-Az ml online-deployment show --name blue --endpoint-name $OnlineName @WsArgs --query provisioning_state -o tsv
                Write-Host "    endpoint: $Ep   deployment blue: $Dep"
                if ($Ep -eq "Failed" -or $Dep -eq "Failed") { throw "Online endpoint/deployment is in state Failed." }
                ($Ep -eq "Succeeded" -and $Dep -eq "Succeeded")
            }
            Assert-That $true "Online endpoint $OnlineName and deployment blue are Succeeded"
            $Traffic = Invoke-Az ml online-endpoint show --name $OnlineName @WsArgs --query traffic.blue -o tsv
            Assert-That ($Traffic -eq "100") "Deployment blue gets 100% of traffic (got '$Traffic')"
        }
    },
    @{
        Number = 7; Name = "Test real-time endpoint"
        Run    = { Invoke-DemoScript "test-aml-realtime-endpoint.ps1" @{ suffix = $Suffix } }
        Check  = {
            # The test script throws if either call fails. Call once more and check the answer is [true] or [false].
            $Response = $null
            for ($Try = 1; $Try -le 3; $Try++) {
                $Response = Invoke-Az ml online-endpoint invoke --name $OnlineName --request-file (Join-Path $DemoDir "sample-loan-request.json") @WsArgs
                if ($Response) { break }
                Write-Host "    invoke attempt $Try failed, retrying in 20 s..." -ForegroundColor Yellow
                Start-Sleep -Seconds 20
            }
            Write-Host "  Response: $Response"
            Assert-That ($Response -match '\[\s*(true|false)\s*\]') "Endpoint returned a prediction ([true] or [false])"
        }
    },
    @{
        Number = 8; Name = "Create batch endpoint"
        Run    = { Invoke-DemoScript "create-aml-batch-endpoint.ps1" @{ suffix = $Suffix } }
        Check  = {
            Wait-Until "batch endpoint $BatchName and deployment blue = Succeeded" -TimeoutMinutes 10 -IntervalSeconds 20 -Probe {
                $Ep  = Invoke-Az ml batch-endpoint show --name $BatchName @WsArgs --query provisioning_state -o tsv
                $Dep = Invoke-Az ml batch-deployment show --name blue --endpoint-name $BatchName @WsArgs --query provisioning_state -o tsv
                Write-Host "    endpoint: $Ep   deployment blue: $Dep"
                if ($Ep -eq "Failed" -or $Dep -eq "Failed") { throw "Batch endpoint/deployment is in state Failed." }
                ($Ep -eq "Succeeded" -and $Dep -eq "Succeeded")
            }
            Assert-That $true "Batch endpoint $BatchName and deployment blue are Succeeded"
            $Default = Invoke-Az ml batch-endpoint show --name $BatchName @WsArgs --query defaults.deployment_name -o tsv
            Assert-That ($Default -eq "blue") "Default batch deployment is blue (got '$Default')"
        }
    },
    @{
        Number = 9; Name = "Test batch endpoint (first run also builds the image: 20-30 min)"
        Run    = {
            $Full = Join-Path $DemoDir $BatchDownload
            if (Test-Path $Full) { Remove-Item $Full -Recurse -Force }   # only this test's own folder
            Invoke-DemoScript "test-aml-batch-endpoint.ps1" @{ suffix = $Suffix; DownloadPath = $BatchDownload }
        }
        Check  = {
            $Full = Join-Path $DemoDir $BatchDownload
            $File = Get-ChildItem -Path $Full -Recurse -Filter "predictions.csv" -ErrorAction SilentlyContinue | Select-Object -First 1
            Assert-That ($null -ne $File) "predictions.csv was downloaded to $BatchDownload"

            $InputRows = 0
            Get-ChildItem (Join-Path $DemoDir "data_batch") -Filter *.csv | ForEach-Object {
                $InputRows += @(Get-Content $_.FullName | Where-Object { $_.Trim() }).Count - 1   # minus header
            }
            $Rows = @(Get-Content $File.FullName | Where-Object { $_.Trim() })
            Assert-That ($Rows.Count -eq $InputRows) "predictions.csv has one row per input row ($($Rows.Count) of $InputRows)"
            $Bad = @($Rows | Where-Object { ($_ -split ",")[1] -notmatch '^(True|False)$' })
            Assert-That ($Bad.Count -eq 0) "Every prediction is True or False"
            $Rows | ForEach-Object { Write-Host "    $_" }
        }
    },
    @{
        Number = 10; Name = "Remove everything (delete resource group)"
        Run    = { Invoke-DemoScript "remove-aml-endpoints.ps1" @{ suffix = $Suffix; DeleteResourceGroup = $true } }
        Check  = {
            Wait-Until "resource group $ResourceGroup to be deleted" -TimeoutMinutes 30 -IntervalSeconds 30 -Probe {
                $Exists = Invoke-Az group exists --name $ResourceGroup
                Write-Host "    resource group exists: $Exists"
                $Exists -eq "false"
            }
            Assert-That $true "Resource group $ResourceGroup is deleted"
        }
    }
)

# ---------------------------------------------------------------- run

Push-Location $DemoDir
try {
    Write-Section "PRE-FLIGHT"
    Write-Host "Suffix: $Suffix   Steps: $FromStep..$ToStep   Cleanup: $Cleanup"
    Write-Host "Demo folder: $DemoDir"
    Write-Host "Log file: $LogFile"

    Assert-That ($null -ne (Get-Command az -ErrorAction SilentlyContinue)) "Azure CLI (az) is installed"
    $Account = Invoke-Az account show --query "{name:name, id:id}" -o tsv
    Assert-That (-not [string]::IsNullOrWhiteSpace($Account)) "Signed in to Azure (subscription: $Account)"
    foreach ($Name in @("create-aml-workspace.ps1", "create-aml-data-asset.ps1", "create-aml-compute-cluster.ps1",
                        "create-aml-automl-job.ps1", "register-best-automl-model.ps1", "create-aml-realtime-endpoint.ps1",
                        "test-aml-realtime-endpoint.ps1", "create-aml-batch-endpoint.ps1", "test-aml-batch-endpoint.ps1",
                        "remove-aml-endpoints.ps1", "sample-loan-request.json", "data_train\MLTable")) {
        if (-not (Test-Path (Join-Path $DemoDir $Name))) { throw "Missing file: $Name" }
    }
    Assert-That $true "All demo scripts and data files are present"

    if ($FromStep -gt 1) {
        Assert-That ((Invoke-Az group exists --name $ResourceGroup) -eq "true") "Resource group $ResourceGroup exists (continuing an earlier run)"
    }
    else {
        $Exists = Invoke-Az group exists --name $ResourceGroup
        Assert-That ($Exists -eq "false") "Resource group $ResourceGroup does not exist yet (az group exists: '$Exists')"
    }

    $PreflightPassed = $true

    foreach ($Step in $Steps) {
        if ($Step.Number -eq 10 -and $Cleanup -eq "Never") {
            $Results.Add([pscustomobject]@{ Step = 10; Name = $Step.Name; Result = "Skipped"; Minutes = ""; Detail = "-Cleanup Never" })
            continue
        }
        Invoke-Step @Step
    }
}
catch {
    $Failed = $true
    if (-not ($Results | Where-Object { $_.Result -eq "FAILED" })) {
        $Results.Add([pscustomobject]@{ Step = 0; Name = "Pre-flight"; Result = "FAILED"; Minutes = ""; Detail = $_.Exception.Message })
    }

    # Clean up after a failure so a forgotten online endpoint does not keep billing
    # (never after a pre-flight failure: the resource group may belong to something else)
    $RgExists = $PreflightPassed -and ((Invoke-Az group exists --name $ResourceGroup) -eq "true")
    $CleanupFailed = [bool]($Results | Where-Object { $_.Step -eq 10 -and $_.Result -eq "FAILED" })
    if ($Cleanup -eq "Always" -and $RgExists -and -not $CleanupFailed) {
        Write-Host ""
        Write-Host "Cleaning up after the failure (-Cleanup Always). Use -Cleanup OnSuccess to keep resources for debugging." -ForegroundColor Yellow
        $CleanupStep = $Steps[-1]
        try { Invoke-Step @CleanupStep -Force } catch { Write-Host "Cleanup failed: $($_.Exception.Message)" -ForegroundColor Red }
    }
    elseif ($RgExists) {
        Write-Host ""
        Write-Host "Resources were KEPT for debugging (-Cleanup $Cleanup). Online endpoints are billed while they exist." -ForegroundColor Yellow
        Write-Host "  Continue from the failed step:  .\test\run-quick-run.ps1 -Suffix $Suffix -FromStep <step>" -ForegroundColor Yellow
        Write-Host "  Delete everything:              .\remove-aml-endpoints.ps1 $Suffix -DeleteResourceGroup" -ForegroundColor Yellow
    }
}
finally {
    Pop-Location

    Write-Section ("SUMMARY  (suffix $Suffix, total {0:N1} min)" -f ((Get-Date) - $RunStart).TotalMinutes)
    $Results | Sort-Object Step | Format-Table Step, Name, Result, Minutes, Detail -AutoSize -Wrap | Out-Host
    if (-not $Failed -and $ToStep -lt 10 -and $PreflightPassed) {
        Write-Host "Resources were kept (-ToStep $ToStep). Delete them with: .\remove-aml-endpoints.ps1 $Suffix -DeleteResourceGroup" -ForegroundColor Yellow
    }
    if ($Failed) { Write-Host "QUICK RUN TEST FAILED" -ForegroundColor Red }
    else         { Write-Host "QUICK RUN TEST PASSED" -ForegroundColor Green }
    Write-Host "Log: $LogFile"
    Stop-Transcript | Out-Null
}

if ($Failed) { exit 1 }
exit 0
