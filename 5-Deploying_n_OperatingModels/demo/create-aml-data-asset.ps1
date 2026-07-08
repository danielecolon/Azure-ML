param(
    [Parameter(Mandatory = $true)]
    [string]$randomString,

    [string]$DataFolderPath = ".\data"
)

$Project = "azureml-$randomString"
$ResourceGroup = "rg-$Project"
$Workspace = "ws-$Project"

$DataAssetName = "data-$randomString"

# Validate data folder exists
if (-not (Test-Path $DataFolderPath)) {
    throw "Data folder not found: $DataFolderPath"
}

# Validate MLTable file exists
$MLTablePath = Join-Path $DataFolderPath "MLTable"
if (-not (Test-Path $MLTablePath)) {
    throw "MLTable file not found. Expected file: $MLTablePath"
}

# Get existing versions of the data asset
Write-Host "Checking existing versions for data asset: $DataAssetName"

$ExistingVersionsJson = az ml data list `
    --name $DataAssetName `
    --resource-group $ResourceGroup `
    --workspace-name $Workspace `
    -o json 2>$null

if ([string]::IsNullOrWhiteSpace($ExistingVersionsJson)) {
    $DataAssetVersion = 1
}
else {
    $ExistingVersions = $ExistingVersionsJson | ConvertFrom-Json

    if ($null -eq $ExistingVersions -or $ExistingVersions.Count -eq 0) {
        $DataAssetVersion = 1
    }
    else {
        $NumericVersions = @()

        foreach ($Version in $ExistingVersions) {
            $ParsedVersion = 0

            if ([int]::TryParse($Version.version, [ref]$ParsedVersion)) {
                $NumericVersions += $ParsedVersion
            }
        }

        if ($NumericVersions.Count -eq 0) {
            $DataAssetVersion = 1
        }
        else {
            $DataAssetVersion = (($NumericVersions | Measure-Object -Maximum).Maximum) + 1
        }
    }
}

$DataFolderFullPath = (Resolve-Path $DataFolderPath).Path

$DataYaml = @"
`$schema: https://azuremlschemas.azureedge.net/latest/data.schema.json
name: $DataAssetName
version: $DataAssetVersion
type: mltable
path: $DataFolderFullPath
description: MLTable data asset created from local folder
"@

$YamlPath = "data-asset.yml"

$DataYaml | Out-File -FilePath $YamlPath -Encoding utf8

Write-Host "Creating Azure ML Data Asset"
Write-Host "Resource Group: $ResourceGroup"
Write-Host "Workspace: $Workspace"
Write-Host "Data Asset Name: $DataAssetName"
Write-Host "Data Asset Version: $DataAssetVersion"
Write-Host "Data Folder Path: $DataFolderFullPath"
Write-Host "YAML File: $YamlPath"

az ml data create `
    --file $YamlPath `
    --resource-group $ResourceGroup `
    --workspace-name $Workspace

Write-Host "Data asset creation submitted."