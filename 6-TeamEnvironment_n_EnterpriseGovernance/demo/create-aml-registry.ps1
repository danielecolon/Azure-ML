param(
    [Parameter(Mandatory = $true)]
    [string]$randomString,

    [string]$Location = "eastus"
)

## Creates an Azure ML REGISTRY - a place to share models, data, environments and components
## across workspaces, teams and environments (dev -> test -> prod).
## Azure also creates a managed resource group for the registry's storage and container registry.

$Project = "azureml-$randomString"
$ResourceGroup = "rg-$Project"
$Registry = "reg-ml-$randomString"   # registry names may not contain "azureml", "azure" or "microsoft"
$dateCreated = (Get-Date).ToString("yyyyMMdd")

az ml registry show --name $Registry --resource-group $ResourceGroup -o none 2>$null
if ($LASTEXITCODE -eq 0) {
    Write-Host "Registry already exists: $Registry" -ForegroundColor Green
    return
}

$RegistryYaml = @"
`$schema: https://azuremlschemas.azureedge.net/latest/registry.schema.json
name: $Registry
location: $Location
description: Shared assets for all Azure ML workspaces of project $Project
tags:
  env: shared
  dateCreated: "$dateCreated"
replication_locations:
  - location: $Location
"@

$YamlPath = "registry.yml"
$RegistryYaml | Out-File -FilePath $YamlPath -Encoding utf8

Write-Host "Creating Azure ML Registry: $Registry"
Write-Host "Resource Group: $ResourceGroup"
Write-Host "Location: $Location"
Write-Host "YAML File: $YamlPath"
Write-Host "This usually takes 3-5 minutes..."

az ml registry create `
    --file $YamlPath `
    --resource-group $ResourceGroup `
    --query "{name:name, location:location, discovery_url:discovery_url}" -o json

if ($LASTEXITCODE -ne 0) { throw "Registry creation failed." }

Write-Host "Registry created: $Registry" -ForegroundColor Green
