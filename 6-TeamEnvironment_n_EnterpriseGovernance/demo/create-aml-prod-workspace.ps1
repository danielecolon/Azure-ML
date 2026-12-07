param(
    [Parameter(Mandatory = $true)]
    [string]$randomString,

    [string]$Environment = "prod",
    [string]$Location = "eastus"
)

## Creates a second workspace for another environment (default: prod).
## Teams train in DEV (ws-azureml-<n>) and only promote approved models, through the registry, to PROD.
## In a real company PROD usually lives in its own resource group or subscription; one group keeps the demo easy to clean up.

$Project = "azureml-$randomString"
$ResourceGroup = "rg-$Project"
$Workspace = "ws-$Project-$Environment"
$dateCreated = (Get-Date).ToString("yyyyMMdd")
$Tags = @(
    "env=$Environment"
    "dateCreated=$dateCreated"
)

az ml workspace show --name $Workspace --resource-group $ResourceGroup -o none 2>$null
if ($LASTEXITCODE -eq 0) {
    Write-Host "Workspace already exists: $Workspace" -ForegroundColor Green
    return
}

Write-Host "Creating Azure ML Workspace: $Workspace"
Write-Host "Resource Group: $ResourceGroup"
Write-Host "Environment: $Environment"

az ml workspace create `
    --name $Workspace `
    --resource-group $ResourceGroup `
    --location $Location `
    --display-name "Loan approval - $Environment" `
    --description "$Environment workspace - deploy only models promoted through the registry" `
    --tags $Tags `
    --query name -o tsv

if ($LASTEXITCODE -ne 0) { throw "Workspace creation failed." }

Write-Host "Workspace created: $Workspace" -ForegroundColor Green
