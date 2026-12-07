param(
    [Parameter(Mandatory = $true)]
    [string]$randomString,

    # Also delete the whole resource group (workspace, storage, data, models, compute - everything)
    [switch]$DeleteResourceGroup,

    [string]$OnlineEndpoint,
    [string]$BatchEndpoint
)

## Cleans up the Step 5 demo.
## Online endpoints are billed while they exist, so ALWAYS delete them after the demo.
## Batch endpoints cost nothing while idle but are removed too to keep the workspace tidy.

$Project = "azureml-$randomString"
$ResourceGroup = "rg-$Project"
$Workspace = "ws-$Project"
if (-not $OnlineEndpoint) { $OnlineEndpoint = "loan-$randomString-rt" }
if (-not $BatchEndpoint)  { $BatchEndpoint  = "loan-$randomString-batch" }

if ($DeleteResourceGroup) {
    Write-Host "Deleting resource group $ResourceGroup (runs in the background)..." -ForegroundColor Yellow
    az group delete --name $ResourceGroup --yes --no-wait
    Write-Host "Delete submitted. Check with: az group exists --name $ResourceGroup"
    return
}

Write-Host "Deleting online endpoint: $OnlineEndpoint"
az ml online-endpoint delete `
    --name $OnlineEndpoint `
    --resource-group $ResourceGroup `
    --workspace-name $Workspace `
    --yes

Write-Host "Deleting batch endpoint: $BatchEndpoint"
az ml batch-endpoint delete `
    --name $BatchEndpoint `
    --resource-group $ResourceGroup `
    --workspace-name $Workspace `
    --yes

Write-Host "Endpoints deleted. The workspace, data, models and compute cluster were kept." -ForegroundColor Green
Write-Host "To delete everything: .\remove-aml-endpoints.ps1 $randomString -DeleteResourceGroup"
