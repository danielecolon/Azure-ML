param(
    [Parameter(Mandatory = $true)]
    [string]$randomString
)

$Project = "azureml-$randomString"
$ResourceGroup = "rg-$Project"
$Workspace = "ws-$Project"
$ComputeCluster = "compute-$randomString-cluster"

$ComputeYaml = @"
`$schema: https://azuremlschemas.azureedge.net/latest/amlCompute.schema.json
name: $ComputeCluster
type: amlcompute
size: Standard_DS11_v2
min_instances: 0
max_instances: 3
idle_time_before_scale_down: 120
"@

$YamlPath = "compute-cluster.yml"

$ComputeYaml | Out-File -FilePath $YamlPath -Encoding utf8

Write-Host "Creating Azure ML Compute Cluster: $ComputeCluster"
Write-Host "Resource Group: $ResourceGroup"
Write-Host "Workspace: $Workspace"
Write-Host "VM Size: Standard_DS11_v2"
Write-Host "Minimum nodes: 0"
Write-Host "Maximum nodes: 3"
Write-Host "Idle scale down: 120 seconds"
Write-Host "YAML File: $YamlPath"

az ml compute create `
    --file $YamlPath `
    --resource-group $ResourceGroup `
    --workspace-name $Workspace

Write-Host "Compute Cluster creation submitted."