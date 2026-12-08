# Step 5 Demo: Deploying & Operating Models

This demo takes the **home loan approval** scenario from Step 4 (Modeling & Experimentation) all the way to production:

```
Workspace ─► Data asset ─► Compute cluster ─► AutoML job ─► Register best model ─┬─► Real-time (online) endpoint ─► test with JSON / REST
 (Step 1)       (Step 2)         (Step 3)       (Step 4)          (Step 5)        └─► Batch endpoint ─► score a folder of CSV files
```

Everything is done with PowerShell + Azure CLI (`az ml`), using the same naming convention as Steps 1-4.

---

## Naming convention (same as Steps 1-4)

Every script takes the same **4-digit number** (`suffix`). All resource names are built from it.
`create-aml-workspace.ps1` creates it and saves it in `$suffix`, so the commands below use `$suffix`. Names below show it as `XXXX`.

| Resource | Name |
|---|---|
| Resource group | `rg-azureml-XXXX` |
| Workspace | `ws-azureml-XXXX` |
| Training data asset (MLTable) | `data-XXXX` |
| Compute cluster | `compute-XXXX-cluster` |
| Compute instance (optional) | `compute-XXXX-instance` |
| AutoML job | `automl-classification-XXXX` |
| Registered model (MLflow) | `loan-approval-XXXX` |
| Real-time endpoint / deployment | `loan-XXXX-rt` / `blue` (and optionally `green`) |
| Batch endpoint / deployment | `loan-XXXX-batch` / `blue` |
| Batch input data asset | `loan-batch-input-XXXX` |

> **Already have a workspace from Steps 1-4, or opened a new terminal?** Skip step 1 and set `$suffix` to its number first
> (e.g. for `rg-azureml-4821`):
> ```powershell
> $suffix = "4821"
> ```

---

## Prerequisites

- An Azure subscription with permission to create resource groups
- [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli) and PowerShell (Windows PowerShell 5.1 or PowerShell 7)
- Signed in and on the right subscription:
  ```powershell
  az login
  az account set --subscription "<subscription name or id>"
  ```
- vCPU quota in the region (`eastus`) for **DSv2** VMs: ~6 cores for the cluster + 4 cores for the online deployment
- Open a terminal in this folder:
  ```powershell
  cd .\5-Deploying_n_OperatingModels\demo
  ```
  If scripts are blocked, run `Set-ExecutionPolicy -Scope Process Bypass` in that terminal.

---

## 1. Create the workspace (Step 1)

```powershell
.\create-aml-workspace.ps1           # picks a 4-digit number, prints it and saves it in $suffix
# or
.\create-aml-workspace.ps1 1234      # use a number you choose
```
Installs/updates the `ml` CLI extension, registers resource providers, creates `rg-azureml-XXXX` and `ws-azureml-XXXX`. Takes ~2-3 minutes.
The number is printed at the start and the end and saved in `$suffix` for the next scripts. Write it down: in a new terminal, set it again with `$suffix = "<number>"`.

## 2. Create the training data asset (Step 2)

```powershell
.\create-aml-data-asset.ps1 $suffix -DataFolderPath .\data_train
```
Uploads `.\data_train` (the clean loan data from Step 4: `loan_approval_60.csv` + `MLTable`) as MLTable data asset `data-XXXX`. Running it again creates a new version.

> `.\data` contains the car-price data set from Step 2 and is **not** used by this loan demo.

## 3. Create compute (Step 3)

```powershell
.\create-aml-compute-cluster.ps1 $suffix
```
Creates `compute-XXXX-cluster` (Standard_DS11_v2, 0-3 nodes, scales to 0 after 120 seconds idle). Used by the AutoML job **and** the batch endpoint.

Optional - only if you want to run the notebooks in `.\endpoints` inside Azure ML Studio:
```powershell
.\create-aml-compute-instance.ps1 $suffix
```

## 4. Train with AutoML (Step 4)

Job names must be **unique in the workspace**, so pick a name for each run and pass it with `-JobName`.
Use the **same name** in step 5 (`-ParentJobName`).

```powershell
.\create-aml-automl-job.ps1 $suffix -TargetColumnName LoanApproved -JobName automl-classification-$suffix
```
Submits AutoML classification job `automl-classification-XXXX` on the cluster using the latest version of `data-XXXX`.
The script prints a **Studio link** - open it to show the trials, metrics and the best model.

Running it again? Use a new name (e.g. add `-v2`), and tune the run if needed:
```powershell
.\create-aml-automl-job.ps1 $suffix -TargetColumnName "LoanApproved" -DataAssetName "data-$suffix" -MaxTrials 24 -MaxConcurrentTrials 3 -JobName automl-classification-$suffix-v2
```
| Parameter | Default | Notes |
|---|---|---|
| `-JobName` | automl-classification-XXXX | Must be unique - the script stops if the name is already used |
| `-MaxTrials` | 10 | Number of models AutoML tries |
| `-MaxConcurrentTrials` | 3 | Keep ≤ cluster max nodes (3) |
| `-TimeoutMinutes` | 60 | Overall job timeout |
| `-PrimaryMetric` | accuracy | e.g. `AUC_weighted` |
| `-Stream` | off | Stream the job log in the terminal |

Wait until the job status is **Completed** (~15-30 minutes):
```powershell
az ml job show --name automl-classification-$suffix --resource-group rg-azureml-$suffix --workspace-name ws-azureml-$suffix --query status -o tsv
```

## 5. Register the best model

Pass the job name you used in step 4:
```powershell
.\register-best-automl-model.ps1 $suffix -ParentJobName automl-classification-$suffix
# or, for a re-run:
.\register-best-automl-model.ps1 $suffix -ParentJobName automl-classification-$suffix-v2
```
Finds the best trial of that job and registers its MLflow model as `loan-approval-XXXX`. The endpoints in steps 6 and 7 deploy the latest version.

> **Why two versions appear:** the `conda.yaml` that AutoML saves with the model pins `bokeh==3.x` but also needs `bokeh<3.0.0`
> (required by `azureml-train-automl-runtime`). That breaks the **batch** deployment's image build. The script registers the
> model as AutoML saved it, then downloads it, changes the pin to `bokeh<3.0.0`, and registers the fixed copy as the next version
> (tag `env_fix`). Running the script again for the same job does nothing once the fixed version exists.
If auto-detection fails, copy the best trial's job name from Studio (job ▸ **Models** tab) and pass `-BestChildJobName <name>`.

## 6. Real-time (online) endpoint

```powershell
.\create-aml-realtime-endpoint.ps1 $suffix
# or let it register the model for you if step 5 was skipped:
.\create-aml-realtime-endpoint.ps1 $suffix -ParentJobName automl-classification-$suffix
```
Creates managed online endpoint `loan-XXXX-rt` (key auth) and deployment `blue` (Standard_DS3_v2 x 1) with 100% of traffic. MLflow models are **no-code deployments** - no scoring script or environment needed. Takes ~10-15 minutes.

> ⚠️ An online deployment is billed every hour it exists. Do step 8 when you are done.

### Test the real-time endpoint
```powershell
.\test-aml-realtime-endpoint.ps1 $suffix
```
Sends `sample-loan-request.json` twice: with `az ml online-endpoint invoke`, then with a plain REST call (`Invoke-RestMethod` + scoring URI + key) - the way an application would call the model. Expected response: `[true]` (approved) or `[false]` (declined).

> AutoML's MLTable loader turned the `Yes`/`No` values in `ExistingCustomer` and `LoanApproved` into booleans during training, so the model expects `ExistingCustomer` as `true`/`false` and returns `true`/`false`.

Or with the CLI only:
```powershell
az ml online-endpoint invoke --name loan-$suffix-rt --request-file sample-loan-request.json --resource-group rg-azureml-$suffix --workspace-name ws-azureml-$suffix
```
Edit the values in `sample-loan-request.json` (e.g. lower `CreditScore`, raise `DebtToIncomeRatio`) to see the prediction change.

### Optional: blue/green rollout
Roll out a new model version safely: deploy it next to `blue` as `green`, send it a small share of traffic, then promote it.
`green` always deploys the **latest** registered version of `loan-approval-XXXX` (e.g. the fixed version from step 5, or a model from a re-run AutoML job).

```powershell
# 1. Deploy green (latest model version) and send it 10% of traffic -> blue=90 green=10  (~10-15 minutes)
.\create-aml-realtime-endpoint.ps1 $suffix -DeploymentName green -TrafficPercent 10

# 2. Test green directly (bypasses the traffic split)
.\test-aml-realtime-endpoint.ps1 $suffix -DeploymentName green

# 3. Promote green -> blue=0 green=100  (traffic change only, takes seconds)
.\create-aml-realtime-endpoint.ps1 $suffix -DeploymentName green -TrafficPercent 100 -TrafficOnly

# Roll back instead? -> blue=100 green=0
.\create-aml-realtime-endpoint.ps1 $suffix -DeploymentName green -TrafficPercent 0 -TrafficOnly

# 4. Once green is serving 100%, remove blue to stop paying for it
az ml online-deployment delete --name blue --endpoint-name loan-$suffix-rt --resource-group rg-azureml-$suffix --workspace-name ws-azureml-$suffix --yes
```
Check which model each deployment runs and the current split:
```powershell
az ml online-deployment list --endpoint-name loan-$suffix-rt --resource-group rg-azureml-$suffix --workspace-name ws-azureml-$suffix --query "[].{name:name, model:model}" -o table
az ml online-endpoint show --name loan-$suffix-rt --resource-group rg-azureml-$suffix --workspace-name ws-azureml-$suffix --query traffic
```
While both deployments exist you pay for two VMs and need 4 more DSv2 vCPUs of quota.

## 7. Batch endpoint

```powershell
.\create-aml-batch-endpoint.ps1 $suffix
```
Creates batch endpoint `loan-XXXX-batch` with deployment `blue` (the default), running on `compute-XXXX-cluster`. No cost while idle.

### Test the batch endpoint
```powershell
.\test-aml-batch-endpoint.ps1 $suffix
```
1. Uploads `.\data_batch` (8 loan applications **without** the `LoanApproved` column, `ExistingCustomer` as `True`/`False`) as data asset `loan-batch-input-XXXX` (version 1 the first time; later runs reuse the latest version)
2. Invokes the endpoint (starts a scoring job - the cluster scales up from 0, so allow ~5-10 minutes; the **first** run also builds the model's image, ~15-20 minutes more)
3. Waits, then downloads `predictions.csv` to `.\batch-output` and prints it

Edited the CSV files? Add `-RefreshInput` to upload `.\data_batch` as a new version. Use `-NoWait` to return right after the job starts. To invoke again manually (use the latest version number):
```powershell
az ml batch-endpoint invoke --name loan-$suffix-batch --input azureml:loan-batch-input-${suffix}:1 --resource-group rg-azureml-$suffix --workspace-name ws-azureml-$suffix
```

## 8. Clean up

```powershell
.\remove-aml-endpoints.ps1 $suffix                        # delete both endpoints, keep workspace/data/models
.\remove-aml-endpoints.ps1 $suffix -DeleteResourceGroup   # delete EVERYTHING (rg-azureml-$suffix)
```
To remove only a batch deployment:
```powershell
az ml batch-deployment delete --name blue --endpoint-name loan-$suffix-batch --resource-group rg-azureml-$suffix --workspace-name ws-azureml-$suffix --yes
```

---

## Quick run (copy/paste)

```powershell
.\create-aml-workspace.ps1                 # creates + prints $suffix
.\create-aml-data-asset.ps1 $suffix -DataFolderPath .\data_train
.\create-aml-compute-cluster.ps1 $suffix
.\create-aml-automl-job.ps1 $suffix -TargetColumnName LoanApproved -JobName automl-classification-$suffix
#   ... wait for the AutoML job to be Completed ...
.\register-best-automl-model.ps1 $suffix -ParentJobName automl-classification-$suffix
.\create-aml-realtime-endpoint.ps1 $suffix
.\test-aml-realtime-endpoint.ps1 $suffix
.\create-aml-batch-endpoint.ps1 $suffix
.\test-aml-batch-endpoint.ps1 $suffix
.\remove-aml-endpoints.ps1 $suffix -DeleteResourceGroup
```

---

## Files

| File / folder | Purpose |
|---|---|
| `create-aml-workspace.ps1` | Resource group + workspace |
| `create-aml-data-asset.ps1` | Registers a local MLTable folder as a data asset |
| `create-aml-compute-cluster.ps1` | Compute cluster for training and batch scoring |
| `create-aml-compute-instance.ps1` | Optional dev box for the notebooks |
| `create-aml-automl-job.ps1` | AutoML classification job |
| `register-best-automl-model.ps1` | Registers the best AutoML trial as an MLflow model |
| `create-aml-realtime-endpoint.ps1` | Online endpoint + deployment + traffic (blue/green) |
| `test-aml-realtime-endpoint.ps1` | Calls the online endpoint via CLI and REST |
| `create-aml-batch-endpoint.ps1` | Batch endpoint + deployment |
| `test-aml-batch-endpoint.ps1` | Uploads batch input, runs scoring, downloads predictions |
| `remove-aml-endpoints.ps1` | Cleanup |
| `sample-loan-request.json` | Request body for the online endpoint |
| `data_train\` | Training data (MLTable) - from Step 4 `data_clean` |
| `data_batch\` | Unlabeled CSV for batch scoring - from Step 4 `data_test` |
| `data\` | Car-price data from Step 2 (not used here) |
| `*.yml`, `batch-output\` | Generated by the scripts each run - the YAML behind each CLI call, and the batch predictions. Not kept in git (`.gitignore`) |
| `endpoints\` | Extra SDK (Python notebook) examples using a heart-disease MLflow model, plus `online\sample-app\heart_endpoint_client.html`, a browser client for an online endpoint (subset of [azureml-examples](https://github.com/Azure/azureml-examples)) |

## Troubleshooting

| Problem | Fix |
|---|---|
| `A job named ... already exists` | Re-run with `-JobName automl-classification-$suffix-v2`, then `register-best-automl-model.ps1 $suffix -ParentJobName automl-classification-$suffix-v2` |
| `register-best-automl-model.ps1` says status is Running | AutoML is still training - wait and re-run |
| Batch job fails: `Image build failed` / `ResolutionImpossible` ... `bokeh` | The model's environment has the AutoML bokeh conflict. Re-run `.\register-best-automl-model.ps1 $suffix -ParentJobName <job>` (adds a fixed version), then `.\create-aml-batch-endpoint.ps1 $suffix` and `.\test-aml-batch-endpoint.ps1 $suffix` |
| Batch job fails: `cannot safely convert passed user dtype of bool for object dtyped data` | A CSV column the model expects as boolean (`ExistingCustomer`) contains `Yes`/`No`. Use `True`/`False`, then `.\test-aml-batch-endpoint.ps1 $suffix -RefreshInput` |
| Online deployment fails / times out | `az ml online-deployment get-logs --name blue --endpoint-name loan-$suffix-rt -g rg-azureml-$suffix -w ws-azureml-$suffix` |
| Quota / `OperationNotAllowed` errors | Request DSv2 vCPU quota in the region, or use `-InstanceType Standard_DS2_v2` |
| Endpoint name already taken | Endpoint names are unique per region - pass `-EndpointName <new name>` to the create and test scripts |
| Batch job stays Queued | The cluster is scaling up from 0 nodes - give it a few minutes |
