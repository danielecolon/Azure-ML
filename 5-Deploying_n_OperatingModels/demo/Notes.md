# Create Azure ML Workspace
.\create-aml-workspace.ps1
.\create-aml-workspace.ps1 1000

# Create Azure ML Compute Instance
.\create-aml-compute-instance.ps1 1000

# Create Azure ML Compute Cluster
.\create-aml-compute-cluster.ps1 1000

# Create Azure ML Data Asset
.\create-aml-data-asset.ps1 1000
.\create-aml-data-asset.ps1 1000 -DataFolderPath .\data

# Create Azure ML Job
.\create-aml-automl-job.ps1 1000 -TargetColumnName LoanApproved
.\create-aml-automl-job.ps1 1000 -TargetColumnName "LoanApproved" -DataAssetName "data-1000" -MaxTrials 24 -MaxConcurrentTrials 3

# Register BEST model
.\register-best-automl-model.ps1 1000

# Create Real-Time Endpoint
.\create-aml-realtime-endpoint.ps1 1000 -ParentJobName "automl-classification-1000"
# Test Real-Time Endpoint
az ml online-endpoint invoke --name loan-1000-rt --request-file sample-loan-request.json --resource-group rg-azureml-1000 --workspace-name ws-azureml-1000

# Create Batch Endpoint
.\create-aml-batch-endpoint.ps1 1000
# Test Batch Endpoint
.\test-aml-batch-endpoint.ps1 1000
# Later deleting 
az ml batch-deployment delete `
    --name blue `
    --endpoint-name loan-1000-batch `
    --resource-group rg-azureml-1000 `
    --workspace-name ws-azureml-1000 `
    --yes
# Test Real-Time Endpoint
az ml batch-endpoint invoke --name loan-1000-batch --input azureml:loan-batch-input-1000:1 --resource-group rg-azureml-1000 --workspace-name ws-azureml-1000