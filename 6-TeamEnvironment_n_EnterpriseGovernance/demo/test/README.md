# Quick run test

`run-quick-run.ps1` runs every command in the **Quick run** section of `..\README.md` in order. After each command it checks in Azure that the step worked, and it waits for steps that finish in the background.

```powershell
cd .\6-TeamEnvironment_n_EnterpriseGovernance\demo
.\test\run-quick-run.ps1                      # full run with a new suffix, deletes everything at the end (~2-2.5 h)
```

| # | Command | Wait / check |
|---|---|---|
| 1 | `create-aml-dev-environment.ps1` | Workspace, data asset, cluster, AutoML job **Completed**, model registered (warns if it has no `env_fix` tag). If the AutoML stream drops early, it waits for the job and registers the model again |
| 2 | `create-aml-registry.ps1` | Registry `reg-ml-XXXX` is ready (polls) and its managed resource group exists |
| 3 | `create-aml-prod-workspace.ps1` | PROD workspace is Succeeded (polls), tag `env=prod` |
| 4 | `share-aml-assets.ps1` | Registry model `loan-approval` and data `loan-training-data` each have **one new version** |
| 5 | `create-aml-prod-endpoint.ps1` | Endpoint + `blue` Succeeded, 100% traffic, deployment uses the **registry** model (latest version), a separate call returns `[true]`/`[false]` |
| 6 | `assign-aml-roles.ps1 -Persona DataScientist` | Group `grp-azureml-XXXX-datascientist` exists with its 4 roles on the right scopes (waits up to 5 min) |
| 7 | `assign-aml-roles.ps1 -Persona MLOps` | Group `grp-azureml-XXXX-mlops` exists with its 3 roles |
| 8 | `apply-aml-governance.ps1 -AddDeleteLock` | Resource group tags, all 6 `aml-XXXX-*` policy assignments, allowed-registry effect = Deny, CanNotDelete lock on PROD. Untagged resources are only a warning |
| 9 | `create-aml-budget.ps1 -ContactEmail <you>` | Budget exists: 50 per month, 4 alerts |
| 10 | `show-aml-governance.ps1` | Report runs and sees both workspaces. Then waits for policy compliance (up to 30 min), checks that the audit policy reports the public workspaces, and runs the report again. If no results arrive in time, that is only a warning |
| 11 | `remove-aml-governance.ps1 -DeleteResourceGroup -DeleteGroups` | Polls until the resource group, the registry's managed resource group and the Entra ID groups are gone |

Pre-flight also checks that you are Owner (or User Access Administrator + Resource Policy Contributor) and that the Step 5 scripts are there.

## Options

| Parameter | Default | Notes |
|---|---|---|
| `-Suffix` | new random number | Required with `-FromStep` > 1 |
| `-FromStep` / `-ToStep` | 1 / 11 | Run part of the list. Still have the Step 5 workspace? `-Suffix <n> -FromStep 2` |
| `-Cleanup` | `Always` | `Always`: delete everything even when a step fails (so the PROD endpoint is not left billing). `OnSuccess`: keep resources after a failure. `Never`: skip step 11 |
| `-ContactEmail` | your `az` account | E-mail for the budget alerts |
| `-ComplianceWaitMinutes` | 30 | `0` skips the policy compliance wait in step 10 |
| `-AutoMLTimeoutMinutes` | 90 | Only used if step 1 has to wait for the AutoML job |

```powershell
.\test\run-quick-run.ps1 -Suffix 2936 -FromStep 2                # reuse an existing Step 5 workspace
.\test\run-quick-run.ps1 -Cleanup OnSuccess -ComplianceWaitMinutes 0
```

The script prints a summary table with each step's result and duration, and exits with code 0 if everything passed or 1 if not. A step that passes with a warning shows as `Passed (warnings)`. A full transcript is saved to `test\logs\quick-run-<suffix>-<timestamp>.log`, and `logs\` is git-ignored.
