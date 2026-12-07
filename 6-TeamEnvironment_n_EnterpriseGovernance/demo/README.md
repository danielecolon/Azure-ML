# Step 6 Demo: Team Environment & Enterprise Governance

Steps 1-5 built and deployed the **home loan approval** model in one workspace, as one person.
This demo turns that into a **team setup with guard rails**:

```
                         share (promote)                    deploy
 DEV workspace  ───────────────────────────►  REGISTRY  ─────────────►  PROD workspace
 ws-azureml-1000      model + training data   reg-ml-1000               ws-azureml-1000-prod
 (Steps 1-5)                                  (shared by all teams)     endpoint loan-1000-prod
      ▲                                               ▲                         ▲
 Data Scientists                                Registry User               MLOps
 ─────────────────────────────────────────────────────────────────────────────────────────
 Governance on rg-azureml-1000:  tags · Azure Policy · RBAC personas · delete lock · budget
```

Everything is done with PowerShell + Azure CLI, using the same naming convention as Steps 1-5.

---

## Naming convention (same as Steps 1-5)

Every script takes the same **4-digit number** (`randomString`). The examples use `1000` - replace it with your own.

| Resource | Name |
|---|---|
| Resource group | `rg-azureml-1000` |
| DEV workspace (Steps 1-5) | `ws-azureml-1000` |
| Model in DEV | `loan-approval-1000` |
| Registry | `reg-ml-1000` (registry names may not contain `azureml`, `azure` or `microsoft`) |
| Model / data in registry | `loan-approval` / `loan-training-data` |
| PROD workspace | `ws-azureml-1000-prod` |
| PROD endpoint / deployment | `loan-1000-prod` / `blue` |
| Hub / team projects (optional) | `hub-azureml-1000` / `proj-azureml-1000-teama`, `proj-azureml-1000-teamb` |
| Security groups (Entra ID) | `grp-azureml-1000-datascientist`, `grp-azureml-1000-mlops`, `grp-azureml-1000-viewer` |
| Policy assignments | `aml-1000-*` |
| Budget | `budget-azureml-1000` |

---

## Prerequisites

- Everything from Step 5 (Azure CLI, PowerShell, `az login`, DSv2 vCPU quota in `eastus`)
- **Owner** (or Contributor + User Access Administrator + Resource Policy Contributor) on the subscription -
  needed for role assignments, policy and budgets
- Permission to create security groups in Entra ID (allowed by default for users), or existing groups/users to pass with `-Assignee`
- Check you are on the right subscription - every script uses the CLI default:
  ```powershell
  az account show --query "{subscription:name, user:user.name}" -o table
  ```
- Open a terminal in this folder:
  ```powershell
  cd .\6-TeamEnvironment_n_EnterpriseGovernance\demo
  ```

---

## 1. DEV environment (Steps 1-5)

**Still have the Step 5 workspace with a registered `loan-approval-1000` model?** Skip to step 2.

Otherwise rebuild it - this runs the Step 5 scripts in order (workspace, data, cluster, AutoML, register):
```powershell
.\create-aml-dev-environment.ps1 1000
```
Takes ~30-40 minutes, mostly the AutoML job (`-MaxTrials 6` by default). Run it before the session.

## 2. Shared registry

```powershell
.\create-aml-registry.ps1 1000
```
Creates registry `reg-ml-1000` (~3-5 minutes). A registry is **outside any workspace**: models, data, environments and components shared there can be used by every workspace - DEV, TEST, PROD, other teams - that has access. Azure also creates a managed resource group (`azureml-rg-reg-ml-1000_...`) for its storage.

## 3. PROD workspace

```powershell
.\create-aml-prod-workspace.ps1 1000
```
Creates `ws-azureml-1000-prod` (tag `env=prod`). Nobody trains here; it only runs models that were promoted through the registry.
In a real company PROD would usually be in its own resource group or subscription.

### Optional: hub + team projects
```powershell
.\create-aml-hub.ps1 1000                          # hub + proj-...-teama + proj-...-teamb
.\create-aml-hub.ps1 1000 -Teams teama,teamb,teamc
```
A **hub** holds shared, centrally managed resources and settings (storage, key vault, networking, connections); each **project** is a light workspace for one team that inherits them. Open them in [ai.azure.com](https://ai.azure.com) or Azure ML Studio.

## 4. Promote the model: DEV ➜ registry

```powershell
.\share-aml-assets.ps1 1000
```
Shares the latest `loan-approval-1000` from DEV as **`loan-approval`** in the registry, and the training data `data-1000` as **`loan-training-data`** (lineage). Each run creates the next version; registry versions are immutable.

| Parameter | Default | Notes |
|---|---|---|
| `-ModelVersion` | latest | Promote a specific DEV version |
| `-RegistryModelName` | loan-approval | One name for all teams and environments |
| `-SkipData` | off | Share only the model |

Show it in Studio: **Registries** (left menu) ▸ `reg-ml-1000` ▸ Models.

## 5. Deploy to PROD from the registry

```powershell
.\create-aml-prod-endpoint.ps1 1000
```
Creates endpoint `loan-1000-prod` in the **PROD** workspace with deployment `blue`, using the model by its registry ID
(`azureml://registries/reg-ml-1000/models/loan-approval/versions/1`), sends 100% of traffic to it and runs a smoke test with `sample-loan-request.json` (expect `[true]`). ~10-15 minutes.

> ⚠️ An online deployment is billed every hour it exists. Run step 9 when you are done.

## 6. Team access (RBAC personas)

```powershell
.\assign-aml-roles.ps1 1000 -Persona DataScientist
.\assign-aml-roles.ps1 1000 -Persona MLOps
.\assign-aml-roles.ps1 1000 -Persona Viewer
```
Without `-Assignee`, each command creates security group `grp-azureml-1000-<persona>` and gives **the group** the roles - then you manage access by group membership:
```powershell
az ad group member add --group grp-azureml-1000-datascientist --member-id <user object id>
```

| Persona | DEV workspace | Registry | PROD workspace |
|---|---|---|---|
| DataScientist | AzureML Data Scientist + AzureML Compute Operator | AzureML Registry User | Reader |
| MLOps | Reader | AzureML Registry User | AzureML Data Scientist |
| Viewer | Reader on the whole resource group | | |

Data Scientists train in DEV and promote **into** the registry; MLOps deploys **from** the registry to PROD. Neither can delete workspaces or change networking (no Owner/Contributor).

Give a specific user or existing group instead, or remove the roles:
```powershell
.\assign-aml-roles.ps1 1000 -Persona DataScientist -Assignee jane@contoso.com
.\assign-aml-roles.ps1 1000 -Persona MLOps -Assignee "ML Platform Team"
.\assign-aml-roles.ps1 1000 -Persona DataScientist -Remove
```

## 7. Governance: tags, policy, locks

```powershell
.\apply-aml-governance.ps1 1000 -CostCenter cc-1000
.\apply-aml-governance.ps1 1000 -CostCenter cc-1000 -AddDeleteLock    # also lock the PROD workspace
```
1. **Tags** the resource group: `project`, `costCenter`, `owner` (default: you)
2. **Azure Policy** on the resource group (built-in definitions):

   | Assignment | Effect | What it shows |
   |---|---|---|
   | Inherit `costCenter` tag from resource group | Modify | Every resource gets the cost center for cost reports - fixed automatically (plus a remediation task for existing resources) |
   | Inherit `project` tag from resource group | Modify | Same for `project` |
   | Azure ML workspaces should disable public network access | Audit | Reports the demo workspaces as non-compliant (they are public) |
   | Azure ML computes should disable local authentication | Audit | Reports compute that allows SSH/local auth |
   | Azure ML compute instances should have idle shutdown | Audit | Reports instances that would run (and bill) all night |
   | Deploy registry models only from `reg-ml-1000` | **Deny** (preview) | Blocks deployments that use models from **any other** registry |

3. Optional **CanNotDelete lock** on `ws-azureml-1000-prod` - try `az ml workspace delete` on it to show the lock blocking it.

None of these block the Step 1-6 scripts (audit policies only report). Compliance results take **15-30 minutes** to appear.

## 8. FinOps: budget and visibility

```powershell
.\create-aml-budget.ps1 1000 -ContactEmail you@contoso.com -Amount 50
```
Monthly budget on the resource group with e-mail alerts at 50%, 80%, 100% of actual cost and when the forecast passes 100%. A budget alerts - it never stops anything.

Then show the whole picture in one report:
```powershell
.\show-aml-governance.ps1 1000
```
Workspaces (with `env`/`costCenter` tags), registry assets, tags on every resource, policy compliance, non-compliant resources, locks, role assignments, budget and month-to-date cost by resource type (cost data lags 8-24 hours).

## 9. CI/CD (sample)

`cicd\promote-model.yml` is a **GitHub Actions** workflow that runs steps 4 and 5 with these same scripts:
`share` job (DEV ➜ registry) ➜ **manual approval** (GitHub `production` environment) ➜ `deploy` job (registry ➜ PROD).
It logs in with OIDC (no stored passwords) as an identity that has the DataScientist and MLOps personas.
Setup steps are in the comments at the top of the file. It is not active until copied to `.github/workflows/`.

## 10. Clean up

```powershell
.\remove-aml-governance.ps1 1000                                   # PROD endpoint, locks, policy assignments, budget
.\remove-aml-governance.ps1 1000 -DeleteResourceGroup -DeleteGroups   # EVERYTHING incl. Steps 1-5 and the Entra ID groups
```
Locks are always removed first, because they block deletes. The registry's managed resource group is removed with the registry.

---

## Quick run (copy/paste)

```powershell
.\create-aml-dev-environment.ps1 1000          # skip if Step 5 workspace + model still exist
.\create-aml-registry.ps1 1000
.\create-aml-prod-workspace.ps1 1000
.\share-aml-assets.ps1 1000
.\create-aml-prod-endpoint.ps1 1000
.\assign-aml-roles.ps1 1000 -Persona DataScientist
.\assign-aml-roles.ps1 1000 -Persona MLOps
.\apply-aml-governance.ps1 1000 -AddDeleteLock
.\create-aml-budget.ps1 1000 -ContactEmail you@contoso.com
.\show-aml-governance.ps1 1000                 # re-run after 15-30 min for policy compliance
.\remove-aml-governance.ps1 1000 -DeleteResourceGroup -DeleteGroups
```

---

## Files

| File / folder | Purpose |
|---|---|
| `create-aml-workspace.ps1` | Resource group + workspace (same as Steps 1-5) |
| `create-aml-dev-environment.ps1` | Rebuilds the DEV workspace + model by running the Step 5 scripts |
| `create-aml-registry.ps1` | Shared Azure ML registry |
| `create-aml-prod-workspace.ps1` | PROD workspace |
| `create-aml-hub.ps1` | Optional hub + one project per team |
| `share-aml-assets.ps1` | Promotes model (+ data) from DEV to the registry |
| `create-aml-prod-endpoint.ps1` | Deploys the registry model to a PROD online endpoint + smoke test |
| `assign-aml-roles.ps1` | RBAC personas (DataScientist / MLOps / Viewer) on groups or users |
| `apply-aml-governance.ps1` | Tags, Azure Policy assignments + remediation, optional delete lock |
| `create-aml-budget.ps1` | Monthly budget with e-mail alerts |
| `show-aml-governance.ps1` | One-page governance and cost report |
| `remove-aml-governance.ps1` | Cleanup |
| `sample-loan-request.json` | Request body for the PROD endpoint (same as Step 5) |
| `cicd\promote-model.yml` | Sample GitHub Actions promotion pipeline |
| `*.yml` (generated) | Written by the scripts each run - shows the YAML behind each CLI call |

## Troubleshooting

| Problem | Fix |
|---|---|
| `Model 'loan-approval-1000' not found` | Run `.\create-aml-dev-environment.ps1 1000` (or Step 5 steps 1-5) |
| Registry name already taken | Registry names must be unique - use another number |
| `Registry Name ... is invalid` | Names must be 3-33 characters (letters, digits, `-`, `_`) and must not contain `azureml`, `azure` or `microsoft` |
| `'PublicNetworkAccessType.ENABLED' is not part of the allowed value(s)` when creating a project | Bug in the `ml` CLI extension (2.45.x) for `--kind project`. `create-aml-hub.ps1` creates projects through the ARM REST API (`az rest`) instead - re-run it |
| `usage error: --scope SCOPE \| --resource-group NAME` from `az policy ...` | A default resource group is configured (`az config get defaults`), so the CLI sees both. The scripts use the ARM REST API for policy assignments. To clear the default: `az config unset defaults.group` |
| `AuthorizationFailed` on role/policy/budget commands | You need Owner (or User Access Administrator + Resource Policy Contributor) on the subscription |
| `Could not create group` | Your tenant blocks group creation - pass `-Assignee` with an existing user or group |
| Remediation not started | The policy's managed identity needs a few minutes to get its role - re-run `apply-aml-governance.ps1` |
| Policy compliance shows nothing | Evaluation takes 15-30 minutes after assignment; `az policy state trigger-scan -g rg-azureml-1000` forces a new scan |
| PROD deployment denied by policy | The model is from a registry other than `reg-ml-1000` - share it to your registry first |
| Can't delete PROD workspace / resource group | A delete lock exists - `remove-aml-governance.ps1` removes locks first |
| Batch/online image build fails on `bokeh` | Step 5 issue - the DEV model must be the fixed version from `register-best-automl-model.ps1` (tag `env_fix`) |
