param(
    [Parameter(Mandatory = $true)]
    [string]$randomString,

    [string]$Size = "Standard_DS11_v2"
)

## OPTIONAL: A compute instance is a personal dev box (Jupyter / VS Code) inside the workspace.
## It is only needed if you want to run the notebooks in .\endpoints from inside Azure ML Studio.
## A compute instance is billed while it is running - stop it when you are not using it.

$Project = "azureml-$randomString"
$ResourceGroup = "rg-$Project"
$Workspace = "ws-$Project"
$ComputeInstance = "compute-$randomString-instance"
$dateCreated = (Get-Date).ToString("yyyyMMdd")
$Tags = @(
    "env=demo"
    "dateCreated=$dateCreated"
)

Write-Host "Creating Azure ML Compute Instance: $ComputeInstance"
Write-Host "Resource Group: $ResourceGroup"
Write-Host "Workspace: $Workspace"
Write-Host "VM Size: $Size"

az ml compute create `
    --name $ComputeInstance `
    --type ComputeInstance `
    --size $Size `
    --resource-group $ResourceGroup `
    --workspace-name $Workspace `
    --tags $Tags `
    --query "{name:name, state:state, size:size}" -o table

if ($LASTEXITCODE -ne 0) { throw "Compute instance creation failed." }

Write-Host "Compute Instance created. Stop it when finished:" -ForegroundColor Green
Write-Host "  az ml compute stop --name $ComputeInstance --resource-group $ResourceGroup --workspace-name $Workspace"
