param (
    [string]$suffix
)

if (-not $suffix) {
    Write-Host "Enter the random number of Azure Resource Group name (e.g., rg-azureml-xxxx enter xxxx)" -ForegroundColor Yellow
    $suffix = Read-Host "suffix"
}

$Project = "azureml-$suffix"
$dateCreated = (Get-Date).ToString("yyyyMMdd")
$Tags = @(
    "env=demo"
    "dateCreated=$dateCreated"
)
$ResourceGroup = "rg-$Project"
$LOCATION = "eastus"

az databricks workspace create `
  --name adb-demo$suffix `
  --resource-group $ResourceGroup `
  --location $LOCATION `
  --sku trial `
  --tags $TAGS