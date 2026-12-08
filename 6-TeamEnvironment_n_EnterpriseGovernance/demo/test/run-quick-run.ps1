param(
    # 4-digit number used for every resource name. Leave it out to create a new one.
    # Required with -FromStep > 1 (e.g. to start from step 2 with a Step 5 workspace you still have).
    [string]$Suffix,

    # Run only part of the Quick run (step numbers are listed below / in test\README.md)
    [ValidateRange(1, 11)]
    [int]$FromStep = 1,
    [ValidateRange(1, 11)]
    [int]$ToStep = 11,

    # Always    : delete the resource group and the Entra ID groups at the end, even if a step failed (default)
    # OnSuccess : delete them only if every step passed (keep resources to debug a failure)
    # Never     : never delete them (step 11 is skipped)
    [ValidateSet("Always", "OnSuccess", "Never")]
    [string]$Cleanup = "Always",

    # E-mail for the budget alerts (step 9). Default: the account you are signed in to az with.
    [string]$ContactEmail,

    # How long step 10 waits for Azure Policy compliance results (0 = do not wait). A timeout is only a warning.
    [int]$ComplianceWaitMinutes = 30,

    # How long to wait for the AutoML job if step 1 has to wait for it
    [int]$AutoMLTimeoutMinutes = 90
)

## Runs every command of the README "Quick run" section, in order, from the demo folder.
## After each command it checks in Azure that the step really worked, and waits where a step
## finishes in the background (AutoML job, role assignments, policy compliance, resource group delete).
##
##  1  create-aml-dev-environment.ps1               (Step 5 scripts: workspace, data, cluster, AutoML, register)
##  2  create-aml-registry.ps1
##  3  create-aml-prod-workspace.ps1
##  4  share-aml-assets.ps1
##  5  create-aml-prod-endpoint.ps1
##  6  assign-aml-roles.ps1 -Persona DataScientist
##  7  assign-aml-roles.ps1 -Persona MLOps
##  8  apply-aml-governance.ps1 -AddDeleteLock
##  9  create-aml-budget.ps1 -ContactEmail <you>
## 10  show-aml-governance.ps1                       (+ wait for policy compliance, then run it again)
## 11  remove-aml-governance.ps1 -DeleteResourceGroup -DeleteGroups   (+ wait until everything is gone)

# Do NOT use "Stop": in Windows PowerShell 5.1 it turns "az ... 2>$null" in the demo scripts into errors.
# Failures are detected with throw (the demo scripts throw too) and with the checks below.
$ErrorActionPreference = "Continue"

$TestDir  = $PSScriptRoot
$DemoDir  = Split-Path $TestDir -Parent
$Step5Dir = Join-Path $DemoDir "..\..\5-Deploying_n_OperatingModels\demo"

if ($FromStep -gt $ToStep) { throw "-FromStep ($FromStep) is after -ToStep ($ToStep)." }

if (-not $Suffix) {
    if ($FromStep -gt 1) { throw "-Suffix is required with -FromStep $FromStep (use the number of the workspace you created)." }
    $Suffix = -join ((0..9) | Get-Random -Count 4)
}

$Project       = "azureml-$Suffix"
$ResourceGroup = "rg-$Project"
$DevWorkspace  = "ws-$Project"
$ProdWorkspace = "ws-$Project-prod"
$Registry      = "reg-ml-$Suffix"
$JobName       = "automl-classification-$Suffix"
$DevModel      = "loan-approval-$Suffix"
$DevData       = "data-$Suffix"
$RegModel      = "loan-approval"
$RegData       = "loan-training-data"
$ProdEndpoint  = "loan-$Suffix-prod"
$GroupPrefix   = "grp-$Project-"
$BudgetName    = "budget-$Project"
$LockName      = "lock-$ProdWorkspace"
$DevArgs       = @("--resource-group", $ResourceGroup, "--workspace-name", $DevWorkspace)
$ProdArgs      = @("--resource-group", $ResourceGroup, "--workspace-name", $ProdWorkspace)
$PolicyNames   = @("inherit-costcenter", "inherit-project", "audit-public", "audit-localauth", "audit-idle", "allowed-registry") |
                 ForEach-Object { "aml-$Suffix-$_" }

$LogDir = Join-Path $TestDir "logs"
New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
$LogFile = Join-Path $LogDir ("quick-run-{0}-{1}.log" -f $Suffix, (Get-Date).ToString("yyyyMMdd-HHmmss"))
Start-Transcript -Path $LogFile | Out-Null

$RunStart = Get-Date
$Results  = New-Object System.Collections.Generic.List[object]
$Warnings = New-Object System.Collections.Generic.List[string]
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

# Splits tsv output into non-empty lines
function Get-Lines([string]$Text) {
    if (-not $Text) { return @() }
    return @($Text -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}

# Highest numeric version in a list of versions (0 if none)
function Get-MaxVersion([string]$Text) {
    $Max = 0
    foreach ($Line in (Get-Lines $Text)) {
        $Parsed = 0
        if ([int]::TryParse($Line, [ref]$Parsed) -and $Parsed -gt $Max) { $Max = $Parsed }
    }
    return $Max
}

function Get-RegistryVersion([string]$AssetType, [string]$Name) {
    Get-MaxVersion (Invoke-Az ml $AssetType list --name $Name --registry-name $Registry --query "[].version")
}

function Get-ArmState([string]$Type, [string]$Name) {
    Invoke-Az resource show --resource-group $ResourceGroup --name $Name --resource-type $Type --query properties.provisioningState
}

function Assert-That([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw "CHECK FAILED: $Message" }
    Write-Host "  [OK] $Message" -ForegroundColor Green
}

function Write-Warn([string]$Message) {
    $Warnings.Add($Message)
    Write-Host "  [WARN] $Message" -ForegroundColor Yellow
}

# Calls $Probe every $IntervalSeconds until it returns $true. $Probe can throw to stop early (e.g. job Failed).
# With -NoThrow a timeout returns $false instead of failing the step.
function Wait-Until {
    param(
        [string]$What,
        [scriptblock]$Probe,
        [int]$TimeoutMinutes,
        [int]$IntervalSeconds = 30,
        [switch]$NoThrow
    )
    $Start    = Get-Date
    $Deadline = $Start.AddMinutes($TimeoutMinutes)
    Write-Host "  Waiting for: $What (timeout $TimeoutMinutes min, checking every $IntervalSeconds s)"
    while ($true) {
        $Done = @(& $Probe)
        if ($Done.Count -gt 0 -and $Done[-1] -eq $true) {
            Write-Host ("  Done after {0:hh\:mm\:ss}" -f ((Get-Date) - $Start))
            return $true
        }
        if ((Get-Date) -gt $Deadline) {
            if ($NoThrow) { return $false }
            throw "Timed out after $TimeoutMinutes minutes waiting for: $What"
        }
        Start-Sleep -Seconds $IntervalSeconds
    }
}

function Wait-AutoMLJob {
    $JobStart = Get-Date
    [void](Wait-Until "AutoML job $JobName status = Completed" -TimeoutMinutes $AutoMLTimeoutMinutes -IntervalSeconds 60 -Probe {
        $Status = Invoke-Az ml job show --name $JobName @DevArgs --query status
        Write-Host ("    [{0:hh\:mm\:ss}] job status: {1}" -f ((Get-Date) - $JobStart), $Status)
        if ($Status -in @("Failed", "Canceled", "CancelRequested", "NotResponding")) {
            throw "AutoML job ended with status '$Status'. Open it in Studio to see why."
        }
        $Status -eq "Completed"
    })
}

# Runs one of the demo scripts like the README does: .\<script> <suffix> <parameters>
function Invoke-DemoScript([string]$Name, [hashtable]$Params, [string]$Folder = $DemoDir) {
    $Path = Join-Path $Folder $Name
    $Shown = ($Params.GetEnumerator() | Where-Object { $_.Key -ne "suffix" } | ForEach-Object {
        if ($_.Value -is [bool]) { "-$($_.Key)" } else { "-$($_.Key) $($_.Value)" }
    }) -join " "
    Write-Host "> .\$Name $($Params.suffix) $Shown" -ForegroundColor Yellow
    # Windows PowerShell 5.1: Start-Transcript logs az's error output even when a script hides it with 2>$null,
    # so every "does it exist yet?" lookup shows up in the log as "az : ERROR ... NativeCommandError".
    # SilentlyContinue drops those records. Failures still surface: the demo scripts throw, and every step is checked in Azure.
    & { $ErrorActionPreference = "SilentlyContinue"; & $Path @Params } | Out-Host
}

# Checks that a principal has each expected role at a workspace / registry / resource group scope
function Assert-Roles([string]$PrincipalId, [string]$Label, [object[]]$Expected) {
    [void](Wait-Until "role assignments of $Label to show up" -TimeoutMinutes 5 -IntervalSeconds 20 -Probe {
        $Lines = Get-Lines (Invoke-Az role assignment list --assignee $PrincipalId --all --query "[].join('|', [roleDefinitionName, scope])")
        $Missing = @($Expected | Where-Object {
            $Want = $_
            -not ($Lines | Where-Object { ($_ -split '\|')[0] -eq $Want.Role -and ($_ -split '\|')[1] -like "*$($Want.Scope)" })
        })
        Write-Host "    found $($Lines.Count) assignment(s), missing $($Missing.Count)"
        $Missing.Count -eq 0
    })
    foreach ($Want in $Expected) { Assert-That $true "$Label has '$($Want.Role)' on $($Want.Scope)" }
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
    $WarningsBefore = $Warnings.Count
    try {
        & $Run
        Write-Host ""
        Write-Host "Checking step $Number..." -ForegroundColor Cyan
        & $Check
        $Minutes = "{0:N1}" -f ((Get-Date) - $Start).TotalMinutes
        $Result  = if ($Warnings.Count -gt $WarningsBefore) { "Passed (warnings)" } else { "Passed" }
        $Detail  = ($Warnings | Select-Object -Skip $WarningsBefore) -join "; "
        $Results.Add([pscustomobject]@{ Step = $Number; Name = $Name; Result = $Result; Minutes = $Minutes; Detail = $Detail })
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
        Number = 1; Name = "DEV environment (Step 5 scripts, includes AutoML)"
        Run    = {
            try {
                Invoke-DemoScript "create-aml-dev-environment.ps1" @{ suffix = $Suffix }
            }
            catch {
                # The script streams the AutoML job. If the stream drops before the job finishes, registering the
                # model fails with "status is Running". Wait for the job, then run the last Step 5 script again.
                $Status = Invoke-Az ml job show --name $JobName @DevArgs --query status
                if (-not $Status -or $Status -in @("Completed", "Failed", "Canceled", "CancelRequested", "NotResponding")) { throw }
                Write-Host "  create-aml-dev-environment.ps1 stopped while the AutoML job is '$Status': $($_.Exception.Message)" -ForegroundColor Yellow
                Write-Warn "AutoML stream ended early - waited for the job and registered the model again"
                Wait-AutoMLJob
                Push-Location $Step5Dir
                try { Invoke-DemoScript "register-best-automl-model.ps1" @{ suffix = $Suffix; ParentJobName = $JobName } $Step5Dir }
                finally { Pop-Location }
            }
        }
        Check  = {
            Assert-That ((Invoke-Az group exists --name $ResourceGroup) -eq "true") "Resource group $ResourceGroup exists"
            $State = Get-ArmState "Microsoft.MachineLearningServices/workspaces" $DevWorkspace
            Assert-That ($State -eq "Succeeded") "DEV workspace $DevWorkspace is Succeeded (got '$State')"
            $Version = Invoke-Az ml data show --name $DevData --label latest @DevArgs --query version
            Assert-That (-not [string]::IsNullOrWhiteSpace($Version)) "Training data asset $DevData exists (version $Version)"
            $State = Invoke-Az ml compute show --name "compute-$Suffix-cluster" @DevArgs --query provisioning_state
            Assert-That ($State -eq "Succeeded") "Compute cluster compute-$Suffix-cluster is Succeeded (got '$State')"
            $Status = Invoke-Az ml job show --name $JobName @DevArgs --query status
            Assert-That ($Status -eq "Completed") "AutoML job $JobName is Completed (got '$Status')"
            $Version = Invoke-Az ml model show --name $DevModel --label latest @DevArgs --query version
            Assert-That (-not [string]::IsNullOrWhiteSpace($Version)) "Model $DevModel is registered (latest version $Version)"
            $Fix = Invoke-Az ml model show --name $DevModel --version $Version @DevArgs --query tags.env_fix
            if ($Fix) { Write-Host "  Latest model version has the environment fix (env_fix=$Fix)" }
            else      { Write-Warn "Latest $DevModel version has no env_fix tag (README troubleshooting: bokeh image build issue)" }
        }
    },
    @{
        Number = 2; Name = "Create shared registry"
        Run    = { Invoke-DemoScript "create-aml-registry.ps1" @{ suffix = $Suffix } }
        Check  = {
            [void](Wait-Until "registry $Registry to be ready" -TimeoutMinutes 15 -IntervalSeconds 30 -Probe {
                $Name  = Invoke-Az ml registry show --name $Registry --resource-group $ResourceGroup --query name
                $State = Get-ArmState "Microsoft.MachineLearningServices/registries" $Registry
                Write-Host "    registry: '$Name'  ARM state: '$State'"
                if ($State -eq "Failed") { throw "Registry provisioning failed." }
                ($Name -eq $Registry -and ($State -eq "Succeeded" -or -not $State))
            })
            Assert-That $true "Registry $Registry exists"
            # The registry's managed resource group (storage + container registry) is created with it
            $Managed = Get-Lines (Invoke-Az group list --query "[?starts_with(name, 'azureml-rg-${Registry}_')].name")
            Assert-That ($Managed.Count -ge 1) "Managed resource group for the registry exists ($($Managed -join ', '))"
        }
    },
    @{
        Number = 3; Name = "Create PROD workspace"
        Run    = { Invoke-DemoScript "create-aml-prod-workspace.ps1" @{ suffix = $Suffix } }
        Check  = {
            [void](Wait-Until "PROD workspace $ProdWorkspace = Succeeded" -TimeoutMinutes 10 -IntervalSeconds 20 -Probe {
                $State = Get-ArmState "Microsoft.MachineLearningServices/workspaces" $ProdWorkspace
                Write-Host "    workspace state: $State"
                if ($State -eq "Failed") { throw "PROD workspace provisioning failed." }
                $State -eq "Succeeded"
            })
            Assert-That $true "PROD workspace $ProdWorkspace is Succeeded"
            $Env = Invoke-Az ml workspace show --name $ProdWorkspace --resource-group $ResourceGroup --query tags.env
            Assert-That ($Env -eq "prod") "PROD workspace has tag env=prod (got '$Env')"
        }
    },
    @{
        Number = 4; Name = "Promote model + data DEV -> registry"
        Run    = {
            # Each share creates the next version: remember the versions before
            $script:RegModelBefore = Get-RegistryVersion "model" $RegModel
            $script:RegDataBefore  = Get-RegistryVersion "data" $RegData
            Write-Host "  Registry before: $RegModel v$script:RegModelBefore, $RegData v$script:RegDataBefore"
            Invoke-DemoScript "share-aml-assets.ps1" @{ suffix = $Suffix }
        }
        Check  = {
            $ModelAfter = Get-RegistryVersion "model" $RegModel
            Assert-That ($ModelAfter -eq $script:RegModelBefore + 1) "Registry model $RegModel has a new version ($script:RegModelBefore -> $ModelAfter)"
            $DataAfter = Get-RegistryVersion "data" $RegData
            Assert-That ($DataAfter -eq $script:RegDataBefore + 1) "Registry data $RegData has a new version ($script:RegDataBefore -> $DataAfter)"
            $Type = Invoke-Az ml model show --name $RegModel --version $ModelAfter --registry-name $Registry --query type
            Assert-That ($Type -eq "mlflow_model") "Registry model type is mlflow_model (got '$Type')"
        }
    },
    @{
        Number = 5; Name = "Deploy registry model to PROD endpoint"
        Run    = { Invoke-DemoScript "create-aml-prod-endpoint.ps1" @{ suffix = $Suffix } }
        Check  = {
            [void](Wait-Until "endpoint $ProdEndpoint and deployment blue = Succeeded" -TimeoutMinutes 10 -IntervalSeconds 20 -Probe {
                $Ep  = Invoke-Az ml online-endpoint show --name $ProdEndpoint @ProdArgs --query provisioning_state
                $Dep = Invoke-Az ml online-deployment show --name blue --endpoint-name $ProdEndpoint @ProdArgs --query provisioning_state
                Write-Host "    endpoint: $Ep   deployment blue: $Dep"
                if ($Ep -eq "Failed" -or $Dep -eq "Failed") { throw "PROD endpoint/deployment is in state Failed." }
                ($Ep -eq "Succeeded" -and $Dep -eq "Succeeded")
            })
            Assert-That $true "PROD endpoint $ProdEndpoint and deployment blue are Succeeded"
            $Traffic = Invoke-Az ml online-endpoint show --name $ProdEndpoint @ProdArgs --query traffic.blue
            Assert-That ($Traffic -eq "100") "Deployment blue gets 100% of traffic (got '$Traffic')"
            $Latest = Get-RegistryVersion "model" $RegModel
            $Model  = Invoke-Az ml online-deployment show --name blue --endpoint-name $ProdEndpoint @ProdArgs --query model
            Assert-That ($Model -like "*registries/$Registry/models/$RegModel/versions/$Latest") "Deployment uses the registry model, not a DEV copy ($Model)"

            # The script's smoke test does not fail the script - call the endpoint and check the answer here
            $Response = $null
            for ($Try = 1; $Try -le 3; $Try++) {
                $Response = Invoke-Az ml online-endpoint invoke --name $ProdEndpoint --request-file (Join-Path $DemoDir "sample-loan-request.json") @ProdArgs
                if ($Response) { break }
                Write-Host "    invoke attempt $Try failed, retrying in 20 s..." -ForegroundColor Yellow
                Start-Sleep -Seconds 20
            }
            Write-Host "  Response: $Response"
            Assert-That ($Response -match '\[\s*(true|false)\s*\]') "PROD endpoint returned a prediction ([true] or [false])"
        }
    },
    @{
        Number = 6; Name = "RBAC persona DataScientist"
        Run    = { Invoke-DemoScript "assign-aml-roles.ps1" @{ suffix = $Suffix; Persona = "DataScientist" } }
        Check  = {
            $Group = "${GroupPrefix}datascientist"
            $Id = Invoke-Az ad group show --group $Group --query id
            Assert-That (-not [string]::IsNullOrWhiteSpace($Id)) "Security group $Group exists"
            Assert-Roles $Id $Group @(
                @{ Role = "AzureML Data Scientist";   Scope = "/workspaces/$DevWorkspace" },
                @{ Role = "AzureML Compute Operator"; Scope = "/workspaces/$DevWorkspace" },
                @{ Role = "AzureML Registry User";    Scope = "/registries/$Registry" },
                @{ Role = "Reader";                   Scope = "/workspaces/$ProdWorkspace" }
            )
        }
    },
    @{
        Number = 7; Name = "RBAC persona MLOps"
        Run    = { Invoke-DemoScript "assign-aml-roles.ps1" @{ suffix = $Suffix; Persona = "MLOps" } }
        Check  = {
            $Group = "${GroupPrefix}mlops"
            $Id = Invoke-Az ad group show --group $Group --query id
            Assert-That (-not [string]::IsNullOrWhiteSpace($Id)) "Security group $Group exists"
            Assert-Roles $Id $Group @(
                @{ Role = "Reader";                 Scope = "/workspaces/$DevWorkspace" },
                @{ Role = "AzureML Registry User";  Scope = "/registries/$Registry" },
                @{ Role = "AzureML Data Scientist"; Scope = "/workspaces/$ProdWorkspace" }
            )
        }
    },
    @{
        Number = 8; Name = "Governance: tags, policy, delete lock"
        Run    = { Invoke-DemoScript "apply-aml-governance.ps1" @{ suffix = $Suffix; AddDeleteLock = $true } }
        Check  = {
            $Tags = Invoke-Az group show --name $ResourceGroup --query "[tags.project, tags.costCenter, tags.owner]" -o json | ConvertFrom-Json
            Assert-That ($Tags[0] -eq $Project) "Resource group tag project=$Project (got '$($Tags[0])')"
            Assert-That ($Tags[1] -eq "cc-$Suffix") "Resource group tag costCenter=cc-$Suffix (got '$($Tags[1])')"
            Assert-That (-not [string]::IsNullOrWhiteSpace($Tags[2])) "Resource group tag owner is set ('$($Tags[2])')"

            # REST, like the script: "az policy assignment show" can fail when an az default resource group is set.
            # One GET per assignment: a URL with "&" would be cut by cmd.exe (az is az.cmd on Windows).
            $RgId = Invoke-Az group show --name $ResourceGroup --query id
            $PolicyBase = "https://management.azure.com$RgId/providers/Microsoft.Authorization/policyAssignments"
            $MissingPolicies = @($PolicyNames | Where-Object {
                (Invoke-Az rest --method get --url "$PolicyBase/${_}?api-version=2023-04-01" --query name) -ne $_
            })
            Assert-That ($MissingPolicies.Count -eq 0) "All $($PolicyNames.Count) policy assignments exist (missing: $($MissingPolicies -join ', '))"
            $Effect = Invoke-Az rest --method get --url "$PolicyBase/aml-$Suffix-allowed-registry?api-version=2023-04-01" --query properties.parameters.effect.value
            Assert-That ($Effect -eq "Deny") "Allowed-registry policy effect is Deny (got '$Effect')"

            $Lock = Invoke-Az lock list --resource-group $ResourceGroup --query "[?name=='$LockName'].level"
            Assert-That ($Lock -eq "CanNotDelete") "Delete lock $LockName exists (level '$Lock')"

            # The script tags existing resources but only warns if one is busy - report, do not fail
            $Untagged = Get-Lines (Invoke-Az resource list --resource-group $ResourceGroup --query "[?tags.costCenter == null || tags.project == null].name")
            if ($Untagged.Count -eq 0) { Assert-That $true "Every resource in $ResourceGroup has costCenter and project tags" }
            else { Write-Warn "$($Untagged.Count) resource(s) still missing costCenter/project tags: $($Untagged -join ', ')" }
        }
    },
    @{
        Number = 9; Name = "Budget with e-mail alerts"
        Run    = { Invoke-DemoScript "create-aml-budget.ps1" @{ suffix = $Suffix; ContactEmail = $ContactEmail } }
        Check  = {
            $RgId = Invoke-Az group show --name $ResourceGroup --query id
            $Url  = "https://management.azure.com$RgId/providers/Microsoft.Consumption/budgets/${BudgetName}?api-version=2023-11-01"
            $Budget = Invoke-Az rest --method get --url $Url -o json | ConvertFrom-Json
            Assert-That ($null -ne $Budget) "Budget $BudgetName exists"
            Assert-That ($Budget.properties.amount -eq 50 -and $Budget.properties.timeGrain -eq "Monthly") "Budget is 50 per month (got $($Budget.properties.amount) $($Budget.properties.timeGrain))"
            $Alerts = @($Budget.properties.notifications.PSObject.Properties)
            Assert-That ($Alerts.Count -eq 4) "Budget has 4 alerts (got $($Alerts.Count))"
        }
    },
    @{
        Number = 10; Name = "Governance report (+ wait for policy compliance)"
        Run    = { Invoke-DemoScript "show-aml-governance.ps1" @{ suffix = $Suffix } }
        Check  = {
            # The report never fails on its own: check that what it reports is there
            $Workspaces = Get-Lines (Invoke-Az ml workspace list --resource-group $ResourceGroup --query "[].name")
            Assert-That (($Workspaces -contains $DevWorkspace) -and ($Workspaces -contains $ProdWorkspace)) "Report sees both workspaces ($($Workspaces -join ', '))"

            if ($ComplianceWaitMinutes -le 0) { Write-Warn "Policy compliance not checked (-ComplianceWaitMinutes 0)"; return }

            # README: compliance results take 10-30 minutes after the policies are assigned
            $Evaluated = Wait-Until "policy compliance results for aml-$Suffix-* (README: 10-30 min)" -TimeoutMinutes $ComplianceWaitMinutes -IntervalSeconds 60 -NoThrow -Probe {
                $Names = Get-Lines (Invoke-Az policy state list --resource-group $ResourceGroup --query "[?starts_with(policyAssignmentName, 'aml-$Suffix-')].policyAssignmentName")
                $Distinct = @($Names | Sort-Object -Unique)
                Write-Host "    $($Names.Count) result(s) from $($Distinct.Count) assignment(s): $($Distinct -join ', ')"
                ($Distinct -contains "aml-$Suffix-audit-public")
            }
            if (-not $Evaluated) {
                Write-Warn "No policy compliance results after $ComplianceWaitMinutes min - check later with .\show-aml-governance.ps1 $Suffix"
                return
            }
            # The demo workspaces have public network access, so the audit policy must report them
            $NonCompliant = Get-Lines (Invoke-Az policy state list --resource-group $ResourceGroup --filter "complianceState eq 'NonCompliant'" --query "[?policyAssignmentName=='aml-$Suffix-audit-public'].resourceId")
            Assert-That ($NonCompliant.Count -ge 1) "Audit policy reports the public workspaces as non-compliant ($($NonCompliant.Count) resource(s))"

            Write-Host ""
            Write-Host "Running the report again now that compliance results exist:" -ForegroundColor Cyan
            Invoke-DemoScript "show-aml-governance.ps1" @{ suffix = $Suffix }
        }
    },
    @{
        Number = 11; Name = "Remove everything (resource group + Entra ID groups)"
        Run    = { Invoke-DemoScript "remove-aml-governance.ps1" @{ suffix = $Suffix; DeleteResourceGroup = $true; DeleteGroups = $true } }
        Check  = {
            [void](Wait-Until "resource groups and Entra ID groups $GroupPrefix* to be deleted" -TimeoutMinutes 45 -IntervalSeconds 30 -Probe {
                $Exists  = Invoke-Az group exists --name $ResourceGroup
                $Managed = Get-Lines (Invoke-Az group list --query "[?starts_with(name, 'azureml-rg-${Registry}_')].name")
                $Groups  = Get-Lines (Invoke-Az ad group list --display-name $GroupPrefix --query "[].displayName")
                Write-Host "    $ResourceGroup exists: $Exists   managed resource groups left: $($Managed.Count)   Entra ID groups left: $($Groups.Count)"
                ($Exists -eq "false" -and $Managed.Count -eq 0 -and $Groups.Count -eq 0)
            })
            Assert-That $true "Resource group $ResourceGroup, the registry's managed resource group and the Entra ID groups are deleted"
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
    $Account = Invoke-Az account show --query "[name, id, user.name]" -o json | ConvertFrom-Json
    Assert-That ($null -ne $Account) "Signed in to Azure (subscription: $($Account[0]) $($Account[1]))"

    foreach ($Name in @("create-aml-dev-environment.ps1", "create-aml-registry.ps1", "create-aml-prod-workspace.ps1",
                        "share-aml-assets.ps1", "create-aml-prod-endpoint.ps1", "assign-aml-roles.ps1",
                        "apply-aml-governance.ps1", "create-aml-budget.ps1", "show-aml-governance.ps1",
                        "remove-aml-governance.ps1", "sample-loan-request.json")) {
        if (-not (Test-Path (Join-Path $DemoDir $Name))) { throw "Missing file: $Name" }
    }
    Assert-That $true "All Step 6 demo scripts are present"
    if ($FromStep -le 1) {
        Assert-That (Test-Path (Join-Path $Step5Dir "register-best-automl-model.ps1")) "Step 5 demo scripts are present (used by step 1)"
    }

    if ($FromStep -le 9 -and $ToStep -ge 9) {
        if (-not $ContactEmail) { $ContactEmail = $Account[2] }
        Assert-That ($ContactEmail -like "*@*") "Budget alert e-mail: $ContactEmail (change it with -ContactEmail)"
    }

    # Steps 6-8 create role and policy assignments (README prerequisites)
    if ($FromStep -le 8 -and $ToStep -ge 6) {
        $Me = Invoke-Az ad signed-in-user show --query id
        if (-not $Me) {
            Write-Warn "Could not look up the signed-in user (service principal?) - role check skipped. Steps 6-8 need Owner."
        }
        else {
            $Roles = Get-Lines (Invoke-Az role assignment list --assignee $Me --subscription $Account[1] --include-inherited --include-groups --query "[].roleDefinitionName")
            $CanAssign = ($Roles -contains "Owner") -or (($Roles -contains "User Access Administrator") -and ($Roles -contains "Resource Policy Contributor"))
            Assert-That $CanAssign "You can create role and policy assignments (roles: $(@($Roles | Sort-Object -Unique) -join ', '))"
        }
    }

    if ($FromStep -gt 1) {
        Assert-That ((Invoke-Az group exists --name $ResourceGroup) -eq "true") "Resource group $ResourceGroup exists (continuing an earlier run)"
    }
    else {
        $Exists = Invoke-Az group exists --name $ResourceGroup
        Assert-That ($Exists -eq "false") "Resource group $ResourceGroup does not exist yet (az group exists: '$Exists')"
    }

    $PreflightPassed = $true

    foreach ($Step in $Steps) {
        if ($Step.Number -eq 11 -and $Cleanup -eq "Never") {
            $Results.Add([pscustomobject]@{ Step = 11; Name = $Step.Name; Result = "Skipped"; Minutes = ""; Detail = "-Cleanup Never" })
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

    # Clean up after a failure so a forgotten PROD endpoint does not keep billing
    # (never after a pre-flight failure: the resource group may belong to something else)
    $RgExists = $PreflightPassed -and ((Invoke-Az group exists --name $ResourceGroup) -eq "true")
    $GroupsLeft = $PreflightPassed -and ((Get-Lines (Invoke-Az ad group list --display-name $GroupPrefix --query "[].displayName")).Count -gt 0)
    $CleanupFailed = [bool]($Results | Where-Object { $_.Step -eq 11 -and $_.Result -eq "FAILED" })
    if ($Cleanup -eq "Always" -and ($RgExists -or $GroupsLeft) -and -not $CleanupFailed) {
        Write-Host ""
        Write-Host "Cleaning up after the failure (-Cleanup Always). Use -Cleanup OnSuccess to keep resources for debugging." -ForegroundColor Yellow
        $CleanupStep = $Steps[-1]
        try { Invoke-Step @CleanupStep -Force } catch { Write-Host "Cleanup failed: $($_.Exception.Message)" -ForegroundColor Red }
    }
    elseif ($RgExists -or $GroupsLeft) {
        Write-Host ""
        Write-Host "Resources were KEPT for debugging (-Cleanup $Cleanup). The PROD endpoint is billed while it exists." -ForegroundColor Yellow
        Write-Host "  Continue from the failed step:  .\test\run-quick-run.ps1 -Suffix $Suffix -FromStep <step>" -ForegroundColor Yellow
        Write-Host "  Delete everything:              .\remove-aml-governance.ps1 $Suffix -DeleteResourceGroup -DeleteGroups" -ForegroundColor Yellow
    }
}
finally {
    Pop-Location

    Write-Section ("SUMMARY  (suffix $Suffix, total {0:N1} min)" -f ((Get-Date) - $RunStart).TotalMinutes)
    $Results | Sort-Object Step | Format-Table Step, Name, Result, Minutes, Detail -AutoSize -Wrap | Out-Host
    if (-not $Failed -and $ToStep -lt 11 -and $PreflightPassed) {
        Write-Host "Resources were kept (-ToStep $ToStep). Delete them with: .\remove-aml-governance.ps1 $Suffix -DeleteResourceGroup -DeleteGroups" -ForegroundColor Yellow
    }
    if ($Failed) { Write-Host "QUICK RUN TEST FAILED" -ForegroundColor Red }
    else         { Write-Host "QUICK RUN TEST PASSED" -ForegroundColor Green }
    Write-Host "Log: $LogFile"
    Stop-Transcript | Out-Null
}

if ($Failed) { exit 1 }
exit 0
