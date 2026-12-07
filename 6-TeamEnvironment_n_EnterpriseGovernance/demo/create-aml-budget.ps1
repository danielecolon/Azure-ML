param(
    [Parameter(Mandatory = $true)]
    [string]$randomString,

    [Parameter(Mandatory = $true)]
    [string[]]$ContactEmail,

    [int]$Amount = 50
)

## FinOps: a monthly cost BUDGET on the project resource group with e-mail alerts at
## 50%, 80% and 100% of actual spend, and when the FORECAST goes over 100%.
## A budget only alerts - it never stops resources.

$Project = "azureml-$randomString"
$ResourceGroup = "rg-$Project"
$BudgetName = "budget-$Project"

$ResourceGroupId = az group show --name $ResourceGroup --query id -o tsv
if ([string]::IsNullOrWhiteSpace($ResourceGroupId)) { throw "Resource group $ResourceGroup not found." }

$Now = Get-Date
$StartDate = (Get-Date -Year $Now.Year -Month $Now.Month -Day 1).ToString("yyyy-MM-01T00:00:00Z")
$EndDate = (Get-Date -Year $Now.Year -Month $Now.Month -Day 1).AddYears(1).ToString("yyyy-MM-01T00:00:00Z")

function New-Notification([int]$Threshold, [string]$Type) {
    @{
        enabled       = $true
        operator      = "GreaterThan"
        threshold     = $Threshold
        thresholdType = $Type
        contactEmails = @($ContactEmail)
    }
}

$Budget = @{
    properties = @{
        category      = "Cost"
        amount        = $Amount
        timeGrain     = "Monthly"
        timePeriod    = @{ startDate = $StartDate; endDate = $EndDate }
        notifications = @{
            "Actual_GreaterThan_50_Percent"      = New-Notification 50 "Actual"
            "Actual_GreaterThan_80_Percent"      = New-Notification 80 "Actual"
            "Actual_GreaterThan_100_Percent"     = New-Notification 100 "Actual"
            "Forecasted_GreaterThan_100_Percent" = New-Notification 100 "Forecasted"
        }
    }
}

# Send the body from a file - JSON on the command line gets mangled by az.cmd on Windows
$BodyFile = Join-Path ([System.IO.Path]::GetTempPath()) "$BudgetName.json"
$Budget | ConvertTo-Json -Depth 6 | Out-File -FilePath $BodyFile -Encoding ascii

Write-Host "Creating budget: $BudgetName"
Write-Host "Scope: $ResourceGroup"
Write-Host "Amount: $Amount per month (billing currency)"
Write-Host "Alerts to: $($ContactEmail -join ', ')"

az rest `
    --method put `
    --url "https://management.azure.com$ResourceGroupId/providers/Microsoft.Consumption/budgets/${BudgetName}?api-version=2023-11-01" `
    --body "@$BodyFile" `
    --query "{name:name, amount:properties.amount, timeGrain:properties.timeGrain, start:properties.timePeriod.startDate}" -o json

$ExitCode = $LASTEXITCODE
Remove-Item $BodyFile -ErrorAction SilentlyContinue
if ($ExitCode -ne 0) { throw "Budget creation failed." }

Write-Host "Budget created. See it in the portal: Cost Management > Budgets (scope: $ResourceGroup)" -ForegroundColor Green
