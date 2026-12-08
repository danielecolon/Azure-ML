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
$Workspace = "ws-$Project"
$Size = "Standard_F4s_v2"

az ml compute create `
  --name cluster-demo$suffix `
  --type amlcompute `
  --resource-group $ResourceGroup `
  --workspace-name $Workspace `
  --size $Size `
  --min-instances 0 `
  --max-instances 2 `
  --tags $TAGS