# Quick run test

`run-quick-run.ps1` runs every command in the **Quick run** section of `..\README.md` in order. After each command it checks in Azure that the step worked, and it waits for steps that finish in the background.

```powershell
cd .\5-Deploying_n_OperatingModels\demo
.\test\run-quick-run.ps1                      # full run with a new suffix, deletes everything at the end (~1-1.5 h)
```

| # | Command | Wait / check |
|---|---|---|
| 1 | `create-aml-workspace.ps1` | Resource group exists, workspace `provisioning_state` = Succeeded (polls) |
| 2 | `create-aml-data-asset.ps1 -DataFolderPath .\data_train` | `data-XXXX` exists, type `mltable` |
| 3 | `create-aml-compute-cluster.ps1` | Cluster = Succeeded (polls), max 3 nodes |
| 4 | `create-aml-automl-job.ps1 -TargetColumnName LoanApproved -JobName automl-classification-XXXX` | Polls every 60 s until **Completed** (stops on Failed/Canceled), best trial recorded |
| 5 | `register-best-automl-model.ps1 -ParentJobName automl-classification-XXXX` | Model exists, type `mlflow_model`, comes from this job; reports whether the env fix was applied |
| 6 | `create-aml-realtime-endpoint.ps1` | Endpoint + `blue` = Succeeded, blue gets 100% of traffic |
| 7 | `test-aml-realtime-endpoint.ps1` | Script passes, and a separate call returns `[true]`/`[false]` (3 tries) |
| 8 | `create-aml-batch-endpoint.ps1` | Endpoint + `blue` = Succeeded, default deployment = blue |
| 9 | `test-aml-batch-endpoint.ps1` (downloads to `test\output\batch-output-XXXX`) | `predictions.csv` has one row per input row, all True/False |
| 10 | `remove-aml-endpoints.ps1 -DeleteResourceGroup` | Polls until the resource group no longer exists |

## Options

| Parameter | Default | Notes |
|---|---|---|
| `-Suffix` | new random number | Required with `-FromStep` > 1 |
| `-FromStep` / `-ToStep` | 1 / 10 | Run part of the list, e.g. continue after a failure |
| `-Cleanup` | `Always` | `Always`: delete the resource group even when a step fails (so no endpoint is left running and billing). `OnSuccess`: keep resources after a failure for debugging. `Never`: skip step 10 |
| `-AutoMLTimeoutMinutes` | 90 | Maximum wait for the AutoML job |

```powershell
.\test\run-quick-run.ps1 -Cleanup OnSuccess                  # keep resources if something fails
.\test\run-quick-run.ps1 -Suffix 4821 -FromStep 6            # continue an earlier run from step 6
.\test\run-quick-run.ps1 -ToStep 5 -Cleanup Never            # stop after the model is registered
```

The script prints a summary table with each step's result and duration, and exits with code 0 if everything passed or 1 if not. A full transcript is saved to `test\logs\quick-run-<suffix>-<timestamp>.log`. `logs\` and `output\` are git-ignored.
