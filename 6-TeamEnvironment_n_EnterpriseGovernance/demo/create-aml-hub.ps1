param(
    [Parameter(Mandatory = $true)]
    [string]$randomString,

    [string[]]$Teams = @("teama", "teamb"),
    [string]$Location = "eastus"
)

## OPTIONAL: Creates a HUB workspace and one PROJECT workspace per team.
## A hub holds the shared, centrally managed resources (storage, key vault, networking, connections, compute quota);
## each project is a lightweight, isolated workspace for one team that inherits those settings.

$Project = "azureml-$randomString"
$ResourceGroup = "rg-$Project"
$Hub = "hub-$Project"
$dateCreated = (Get-Date).ToString("yyyyMMdd")

# 1. Hub
az ml workspace show --name $Hub --resource-group $ResourceGroup -o none 2>$null
if ($LASTEXITCODE -ne 0) {
    Write-Host "Creating hub: $Hub (Resource Group: $ResourceGroup)"
    az ml workspace create `
        --kind hub `
        --name $Hub `
        --resource-group $ResourceGroup `
        --location $Location `
        --display-name "Loan approval hub" `
        --tags "env=shared" "dateCreated=$dateCreated" `
        -o none

    if ($LASTEXITCODE -ne 0) { throw "Hub creation failed." }
}
else {
    Write-Host "Hub already exists: $Hub"
}

$HubId = az ml workspace show --name $Hub --resource-group $ResourceGroup --query id -o tsv
$HubLocation = az ml workspace show --name $Hub --resource-group $ResourceGroup --query location -o tsv
$ResourceGroupId = az group show --name $ResourceGroup --query id -o tsv

# 2. One project per team
#    Created through the ARM REST API: 'az ml workspace create --kind project' in ml extension 2.45.x fails with
#    "The value 'PublicNetworkAccessType.ENABLED' is not part of the allowed value(s)". A project is simply a
#    workspace of kind "Project" that points to its hub.
foreach ($Team in $Teams) {
    $ProjectWorkspace = "proj-$Project-$Team"
    $ProjectUrl = "https://management.azure.com$ResourceGroupId/providers/Microsoft.MachineLearningServices/workspaces/${ProjectWorkspace}?api-version=2024-10-01"

    az ml workspace show --name $ProjectWorkspace --resource-group $ResourceGroup -o none 2>$null
    if ($LASTEXITCODE -eq 0) {
        Write-Host "Project already exists: $ProjectWorkspace"
        continue
    }

    $Body = @{
        location   = $HubLocation
        kind       = "Project"
        identity   = @{ type = "SystemAssigned" }
        tags       = @{ env = "dev"; team = $Team; dateCreated = $dateCreated }
        properties = @{
            friendlyName  = "Loan approval - $Team"
            hubResourceId = $HubId
        }
    }

    # Send the body from a file - JSON on the command line gets mangled by az.cmd on Windows
    $BodyFile = Join-Path ([System.IO.Path]::GetTempPath()) "$ProjectWorkspace.json"
    $Body | ConvertTo-Json -Depth 5 | Out-File -FilePath $BodyFile -Encoding ascii

    Write-Host "Creating project: $ProjectWorkspace (hub: $Hub)"
    az rest --method put --url $ProjectUrl --body "@$BodyFile" -o none
    $ExitCode = $LASTEXITCODE
    Remove-Item $BodyFile -ErrorAction SilentlyContinue
    if ($ExitCode -ne 0) { throw "Project creation failed: $ProjectWorkspace" }

    # Wait for provisioning (usually under a minute)
    $State = ""
    for ($i = 0; $i -lt 30; $i++) {
        $State = az rest --method get --url $ProjectUrl --query properties.provisioningState -o tsv 2>$null
        if ($State -in @("Succeeded", "Failed", "Canceled")) { break }
        Start-Sleep -Seconds 10
    }
    if ($State -ne "Succeeded") { throw "Project $ProjectWorkspace provisioning state: $State" }
    Write-Host "  Project ready: $ProjectWorkspace" -ForegroundColor Green
}

az ml workspace list `
    --resource-group $ResourceGroup `
    --query "[].{name:name, hub:hub_id, location:location}" -o table

Write-Host "Hub and projects ready." -ForegroundColor Green
