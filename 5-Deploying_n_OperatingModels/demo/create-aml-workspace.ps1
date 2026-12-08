param(
    # Optional: a new 4-digit number is generated when you leave it out
    [string]$suffix = (-join ((0..9) | Get-Random -Count 4))
)

## The number is also saved in $suffix in your PowerShell session, so the next scripts can use it:
##   .\create-aml-data-asset.ps1 $suffix -DataFolderPath .\data_train

# Make the number available to the other scripts after this one finishes (only lasts for this terminal session)
$global:suffix = $suffix
Write-Host "suffix: $suffix  (saved in `$suffix for the other scripts)" -ForegroundColor Yellow

## Install / Update Azure ML Extension (Only need to do this once.  No harm in doing this more than once.)
az extension add --name ml --yes
az extension update --name ml

## Register Required Providers (Only need to do this once.  No harm in doing this more than once.)
az provider register --namespace Microsoft.MachineLearningServices
az provider register --namespace Microsoft.ContainerRegistry
az provider register --namespace Microsoft.Storage
az provider register --namespace Microsoft.KeyVault

$Project = "azureml-$suffix"
$Location = "eastus"
$dateCreated = (Get-Date).ToString("yyyyMMdd")
$Tags = @(
    "env=demo"
    "dateCreated=$dateCreated"
)
$ResourceGroup = "rg-$Project"
$Workspace = "ws-$Project"

az group create --name $ResourceGroup --location $Location --tags $Tags --query name -o tsv
az ml workspace create --name $Workspace --resource-group $ResourceGroup --location $Location --query name -o tsv

Write-Host "suffix: $suffix" -ForegroundColor Yellow
Write-Host "Use it in the next scripts, e.g.  .\create-aml-data-asset.ps1 `$suffix -DataFolderPath .\data_train"
Write-Host "In a new terminal, set it again first:  `$suffix = `"$suffix`""
