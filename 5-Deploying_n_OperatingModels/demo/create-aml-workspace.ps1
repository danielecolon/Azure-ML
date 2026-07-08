param(
    [string]$randomString = (-join ((0..9) | Get-Random -Count 4))
)

## Install / Update Azure ML Extension (Only need to do this once.  No harm in doing this more than once.)
az extension add --name ml --yes
az extension update --name ml

## Register Required Providers (Only need to do this once.  No harm in doing this more than once.)
az provider register --namespace Microsoft.MachineLearningServices
az provider register --namespace Microsoft.ContainerRegistry
az provider register --namespace Microsoft.Storage
az provider register --namespace Microsoft.KeyVault

$Project = "azureml-$randomString"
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