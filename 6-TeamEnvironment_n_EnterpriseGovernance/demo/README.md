# Step 6 Demo: Team Environment & Enterprise Governance

Steps 1-5 built and deployed the **home loan approval** model in one workspace, as one person.
This demo turns that into a **team setup with guard rails**:

```
                         share (promote)                    deploy
 DEV workspace  ───────────────────────────►  REGISTRY  ─────────────►  PROD workspace
 ws-azureml-XXXX      model + training data   reg-ml-XXXX               ws-azureml-XXXX-prod
 (Steps 1-5)                                  (shared by all teams)     endpoint loan-XXXX-prod
      ▲                                               ▲                         ▲
 Data Scientists                                Registry User               MLOps
 ─────────────────────────────────────────────────────────────────────────────────────────
 Governance on rg-azureml-XXXX:  tags · Azure Policy · RBAC personas · delete lock · budget
```

Everything is done with PowerShell + Azure CLI, using the same naming convention as Steps 1-5.

---

## What lives where

Each box is **inside** the box around it. Solid arrows show how the model moves from DEV to PROD. Dotted arrows show who can use what.
Colors show the Azure resource type; the same type always has the same color, in every diagram.
A workspace's storage account, key vault and monitoring are separate resources in the resource group; they are drawn inside the workspace that uses them.

**Color legend**

```mermaid
%%{init: {"flowchart": {"wrappingWidth": 320}}}%%
flowchart LR
  L1["Entra ID"]:::entra ~~~ L2["Subscription"]:::sub ~~~ L3["Resource group"]:::rg ~~~ L4["Azure ML workspace<br/>DEV · PROD · hub · project"]:::ws ~~~ L5["Azure ML registry"]:::reg ~~~ L6["Online endpoint"]:::ep
  L7["Storage account"]:::st ~~~ L8["Key vault"]:::kv ~~~ L9["App Insights +<br/>Log Analytics"]:::mon ~~~ L10["Container registry"]:::acr ~~~ L11["Assets / settings<br/>not Azure resources"]:::asset
  classDef entra fill:#ede4fb,stroke:#6b3fa0,color:#000
  classDef sub fill:#f5f5f5,stroke:#525252,color:#000
  classDef rg fill:#e8eef5,stroke:#44546a,color:#000
  classDef ws fill:#d6e6fb,stroke:#1d4ed8,color:#000
  classDef reg fill:#ffe3c7,stroke:#c2410c,color:#000
  classDef ep fill:#c7d2fe,stroke:#3730a3,color:#000
  classDef st fill:#d5f5df,stroke:#15803d,color:#000
  classDef kv fill:#fdf0b8,stroke:#a16207,color:#000
  classDef mon fill:#fbd5e6,stroke:#be185d,color:#000
  classDef acr fill:#cdf3ee,stroke:#0f766e,color:#000
  classDef asset fill:#ffffff,stroke:#9ca3af,stroke-dasharray:4 3,color:#000
```

**The whole demo**

```mermaid
%%{init: {"flowchart": {"wrappingWidth": 320}}}%%
flowchart TB
  subgraph TENANT["Entra ID tenant"]
    direction TB
    GROUPS["Security groups (personas)<br/>grp-azureml-XXXX-datascientist<br/>grp-azureml-XXXX-mlops<br/>grp-azureml-XXXX-viewer"]
    subgraph SUB["Subscription"]
      direction LR
      subgraph RG["Resource group rg-azureml-XXXX · tags · Azure Policy · budget"]
        direction LR
        subgraph DEV["DEV workspace ws-azureml-XXXX"]
          direction TB
          DEVA["Data asset data-XXXX<br/>Compute compute-XXXX-cluster<br/>AutoML job + runs<br/>Model loan-approval-XXXX"]
          DEVS["Storage account"]
          DEVK["Key vault"]
          DEVM["App Insights + Log Analytics"]
        end
        subgraph REG["Registry reg-ml-XXXX · SHARED"]
          direction TB
          REGA["Model loan-approval v1, v2, ...<br/>Data loan-training-data v1, v2, ...<br/>can also hold environments + components"]
        end
        subgraph PROD["PROD workspace ws-azureml-XXXX-prod · optional delete lock"]
          direction TB
          EP["Online endpoint loan-XXXX-prod<br/>deployment blue"]
          PRODS["Storage account"]
          PRODK["Key vault"]
          PRODM["App Insights + Log Analytics"]
        end
        subgraph HUB["Hub hub-azureml-XXXX · optional · see hub diagram"]
          direction TB
          P1["Project proj-azureml-XXXX-teama"]
          P2["Project proj-azureml-XXXX-teamb"]
        end
      end
      subgraph MRG["Managed resource group azureml-rg-reg-ml-XXXX_...<br/>created and deleted with the registry"]
        direction LR
        MRGS["Storage account"]
        MRGA["Container registry"]
      end
    end
  end

  DEVA -- "1 share = promote<br/>share-aml-assets.ps1" --> REG
  REG -- "2 deploy by registry ID<br/>create-aml-prod-endpoint.ps1" --> EP
  REG -. "read by any workspace whose users<br/>have AzureML Registry User" .-> HUB
  GROUPS -. "RBAC roles on workspaces,<br/>registry and resource group" .-> RG

  classDef entra fill:#ede4fb,stroke:#6b3fa0,color:#000
  classDef sub fill:#f5f5f5,stroke:#525252,color:#000
  classDef rg fill:#e8eef5,stroke:#44546a,color:#000
  classDef ws fill:#d6e6fb,stroke:#1d4ed8,color:#000
  classDef reg fill:#ffe3c7,stroke:#c2410c,color:#000
  classDef ep fill:#c7d2fe,stroke:#3730a3,color:#000
  classDef st fill:#d5f5df,stroke:#15803d,color:#000
  classDef kv fill:#fdf0b8,stroke:#a16207,color:#000
  classDef mon fill:#fbd5e6,stroke:#be185d,color:#000
  classDef acr fill:#cdf3ee,stroke:#0f766e,color:#000
  classDef asset fill:#ffffff,stroke:#9ca3af,stroke-dasharray:4 3,color:#000

  class TENANT,GROUPS entra
  class SUB sub
  class RG,MRG rg
  class DEV,PROD,HUB,P1,P2 ws
  class REG reg
  class EP ep
  class DEVS,PRODS,MRGS st
  class DEVK,PRODK kv
  class DEVM,PRODM mon
  class MRGA acr
  class DEVA,REGA asset
```

### What the registry shares and what it doesn't

The registry is the **only** thing in this demo that every environment and team uses. Each workspace keeps everything else to itself.

| Item | Lives in | Who can use it |
|---|---|---|
| Model `loan-approval`, data `loan-training-data` (versioned, immutable) | Registry `reg-ml-XXXX` | Any workspace in any resource group or subscription of the tenant, in one of the registry's regions, for users with **AzureML Registry User** |
| Environments, components | Registry (not used in this demo) | Same as models |
| Model `loan-approval-XXXX`, data `data-XXXX`, jobs, runs | DEV workspace | DEV only. Other workspaces see them only after they are shared to the registry |
| Compute cluster `compute-XXXX-cluster` | DEV workspace | DEV only. Compute is never shared through a registry |
| Endpoint `loan-XXXX-prod` + deployment `blue` | PROD workspace | Apps that call it with the endpoint key. It points to the registry model; it does **not** copy the DEV model |
| Storage, key vault, App Insights | Each workspace | That workspace only |
| Storage, key vault, connections, networking | Hub `hub-azureml-XXXX` | All projects in that hub (teama, teamb, ...) |
| Tags, Azure Policy, budget | Resource group | Every resource in the group (policy-inherited tags flow down) |
| Security groups | Entra ID (outside the subscription) | Given roles on workspaces, the registry and the resource group |

> A registry is **not** a workspace: you can't train or deploy *in* it. It only stores versioned assets that workspaces read from.
> Hub projects share the hub's **resources**. The registry shares **assets**. A team can use both.

### Inside the hub (optional)

`create-aml-hub.ps1` creates one hub and one project per team. The platform team sets up the hub once. Each team gets a light project that uses the hub's resources instead of creating its own.

```mermaid
%%{init: {"flowchart": {"wrappingWidth": 320}}}%%
flowchart LR
  subgraph RG2["Resource group rg-azureml-XXXX"]
    direction LR
    subgraph REG2["Registry reg-ml-XXXX"]
      REGA2["Model loan-approval<br/>Data loan-training-data"]
    end
    subgraph HUB2["Hub hub-azureml-XXXX · workspace of kind hub"]
      direction LR
      subgraph PB["Project proj-azureml-XXXX-teamb"]
        PBA["Team B's own<br/>data · models · jobs · endpoints"]
      end
      subgraph PA["Project proj-azureml-XXXX-teama"]
        PAA["Team A's own<br/>data · models · jobs · endpoints"]
      end
      subgraph SHARED["Set up once, shared by every project"]
        direction TB
        HS["Storage account<br/>hubazurestorage..."]
        HK["Key vault<br/>hubazurekeyvault..."]
        HC["Connections<br/>none in this demo"]
        HN["Network settings<br/>public in this demo"]
      end
    end
  end

  REG2 -. "with AzureML<br/>Registry User" .-> PB
  REG2 -. "with AzureML<br/>Registry User" .-> PA
  PB -. "uses" .-> SHARED
  PA -. "uses" .-> SHARED

  classDef entra fill:#ede4fb,stroke:#6b3fa0,color:#000
  classDef sub fill:#f5f5f5,stroke:#525252,color:#000
  classDef rg fill:#e8eef5,stroke:#44546a,color:#000
  classDef ws fill:#d6e6fb,stroke:#1d4ed8,color:#000
  classDef reg fill:#ffe3c7,stroke:#c2410c,color:#000
  classDef ep fill:#c7d2fe,stroke:#3730a3,color:#000
  classDef st fill:#d5f5df,stroke:#15803d,color:#000
  classDef kv fill:#fdf0b8,stroke:#a16207,color:#000
  classDef mon fill:#fbd5e6,stroke:#be185d,color:#000
  classDef acr fill:#cdf3ee,stroke:#0f766e,color:#000
  classDef asset fill:#ffffff,stroke:#9ca3af,stroke-dasharray:4 3,color:#000

  class RG2 rg
  class HUB2,PA,PB ws
  class REG2 reg
  class HS st
  class HK kv
  class SHARED,HC,HN,PAA,PBA,REGA2 asset
```

| | Hub | Project | Registry |
|---|---|---|---|
| What it is | Workspace of kind `hub` | Workspace of kind `project`, linked to one hub | Separate Azure ML resource, not a workspace |
| Holds | Storage, key vault, connections, network settings | One team's data, models, jobs and endpoints | Versioned models, data, environments and components |
| Shared with | All its projects | Only that team: by default Team A can't see Team B's assets | Any workspace or project whose users have **AzureML Registry User** |
| Own storage / key vault | Yes | No: uses the hub's | Yes, in its managed resource group |

Projects in the same hub share **resources**, not **assets**. If Team A wants Team B to use a model, Team A shares it to the registry, the same way DEV promotes to PROD.

---

## Naming convention (same as Steps 1-5)

Every script takes the same **4-digit number** (`suffix`). `create-aml-dev-environment.ps1` creates it and saves it in `$suffix`, so the commands below use `$suffix`. Names below show it as `XXXX`.

Skipping step 1 or opening a new terminal? Set it first to the number you already use (for example the one from Step 5):
```powershell
$suffix = "1234"    # your number
```

| Resource | Name |
|---|---|
| Resource group | `rg-azureml-XXXX` |
| DEV workspace (Steps 1-5) | `ws-azureml-XXXX` |
| Model in DEV | `loan-approval-XXXX` |
| Registry | `reg-ml-XXXX` (registry names may not contain `azureml`, `azure` or `microsoft`) |
| Model / data in registry | `loan-approval` / `loan-training-data` |
| PROD workspace | `ws-azureml-XXXX-prod` |
| PROD endpoint / deployment | `loan-XXXX-prod` / `blue` |
| Hub / team projects (optional) | `hub-azureml-XXXX` / `proj-azureml-XXXX-teama`, `proj-azureml-XXXX-teamb` |
| Security groups (Entra ID) | `grp-azureml-XXXX-datascientist`, `grp-azureml-XXXX-mlops`, `grp-azureml-XXXX-viewer` |
| Policy assignments | `aml-XXXX-*` |
| Budget | `budget-azureml-XXXX` |

---

## Prerequisites

- Everything from Step 5 (Azure CLI, PowerShell, `az login`, DSv2 vCPU quota in `eastus`)
- **Owner** on the subscription (most people running their own subscription already have it).
  Alternatively Contributor + User Access Administrator + Resource Policy Contributor: Contributor can't create
  role assignments or policy assignments, which Step 6 does on the demo resource groups. Check with:
  ```powershell
  az role assignment list --assignee (az ad signed-in-user show --query id -o tsv) --subscription (az account show --query id -o tsv) --include-inherited --include-groups --query "[].roleDefinitionName" -o tsv
  ```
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

**Still have the Step 5 workspace with a registered `loan-approval-XXXX` model?** Set `$suffix = "<your number>"` and skip to step 2.

Otherwise rebuild it - this runs the Step 5 scripts in order (workspace, data, cluster, AutoML, register):
```powershell
.\create-aml-dev-environment.ps1
```
It creates a new 4-digit number, prints it at the start and the end, and saves it in `$suffix` for the next scripts. Write it down: in a new terminal, set it again with `$suffix = "<number>"`.
To rebuild with a number you choose: `.\create-aml-dev-environment.ps1 1234`.
Takes ~20-40 minutes, mostly the AutoML job (`-MaxTrials 6` by default). Run it before the session.

## 2. Shared registry

```powershell
.\create-aml-registry.ps1 $suffix
```
Creates registry `reg-ml-XXXX` (~2-5 minutes). A registry is **outside any workspace**: models, data, environments and components shared there can be used by every workspace - DEV, TEST, PROD, other teams - that has access. Azure also creates a managed resource group (`azureml-rg-reg-ml-XXXX_...`) for its storage.

## 3. PROD workspace

```powershell
.\create-aml-prod-workspace.ps1 $suffix
```
Creates `ws-azureml-XXXX-prod` (tag `env=prod`). Nobody trains here; it only runs models that were promoted through the registry.
In a real company PROD would usually be in its own resource group or subscription.

### Optional: hub + team projects
```powershell
.\create-aml-hub.ps1 $suffix                         # hub + proj-...-teama + proj-...-teamb
.\create-aml-hub.ps1 $suffix -Teams teama,teamb,teamc
```
A **hub** holds shared, centrally managed resources and settings (storage, key vault, networking, connections); each **project** is a light workspace for one team that inherits them. Open them in [ai.azure.com](https://ai.azure.com) or Azure ML Studio.

## 4. Promote the model: DEV ➜ registry

```powershell
.\share-aml-assets.ps1 $suffix
```
Shares the latest `loan-approval-XXXX` from DEV as **`loan-approval`** in the registry, and the training data `data-XXXX` as **`loan-training-data`** (lineage). Each run creates the next version; registry versions are immutable.

| Parameter | Default | Notes |
|---|---|---|
| `-ModelVersion` | latest | Promote a specific DEV version |
| `-RegistryModelName` | loan-approval | One name for all teams and environments |
| `-SkipData` | off | Share only the model |

Show it in Studio: **Registries** (left menu) ▸ `reg-ml-XXXX` ▸ Models.

## 5. Deploy to PROD from the registry

```powershell
.\create-aml-prod-endpoint.ps1 $suffix
```
Creates endpoint `loan-XXXX-prod` in the **PROD** workspace with deployment `blue`, using the model by its registry ID
(`azureml://registries/reg-ml-XXXX/models/loan-approval/versions/1`), sends 100% of traffic to it and runs a smoke test with `sample-loan-request.json` (expect `[true]`). ~10-15 minutes.

> ⚠️ An online deployment is billed every hour it exists. Run step 9 when you are done.

## 6. Team access (RBAC personas)

```powershell
.\assign-aml-roles.ps1 $suffix -Persona DataScientist
.\assign-aml-roles.ps1 $suffix -Persona MLOps
.\assign-aml-roles.ps1 $suffix -Persona Viewer
```
Without `-Assignee`, each command creates security group `grp-azureml-XXXX-<persona>` and gives **the group** the roles - then you manage access by group membership:
```powershell
az ad group member add --group grp-azureml-$suffix-datascientist --member-id <user object id>
```

| Persona | DEV workspace | Registry | PROD workspace |
|---|---|---|---|
| DataScientist | AzureML Data Scientist + AzureML Compute Operator | AzureML Registry User | Reader |
| MLOps | Reader | AzureML Registry User | AzureML Data Scientist |
| Viewer | Reader on the whole resource group | | |

Data Scientists train in DEV and promote **into** the registry; MLOps deploys **from** the registry to PROD. Neither can delete workspaces or change networking (no Owner/Contributor).

Give a specific user or existing group instead, or remove the roles:
```powershell
.\assign-aml-roles.ps1 $suffix -Persona DataScientist -Assignee jane@contoso.com
.\assign-aml-roles.ps1 $suffix -Persona MLOps -Assignee "ML Platform Team"
.\assign-aml-roles.ps1 $suffix -Persona DataScientist -Remove
```

## 7. Governance: tags, policy, locks

```powershell
.\apply-aml-governance.ps1 $suffix
.\apply-aml-governance.ps1 $suffix -AddDeleteLock                     # also lock the PROD workspace
.\apply-aml-governance.ps1 $suffix -CostCenter cc-4410 -Owner jane@contoso.com
```
Takes about 2-10 minutes: tagging the PROD endpoint and its deployment often needs a few retries while Azure finishes updating them.

1. **Tags** the resource group: `project`, `costCenter` (default: `cc-XXXX`), `owner` (default: you)
2. **Azure Policy** on the resource group (built-in definitions):

   | Assignment | Effect | What it shows |
   |---|---|---|
   | Inherit `costCenter` tag from resource group | Modify | Every **new** resource gets the cost center for cost reports, automatically |
   | Inherit `project` tag from resource group | Modify | Same for `project` |
   | Azure ML workspaces should disable public network access | Audit | Reports the demo workspaces as non-compliant (they are public) |
   | Azure ML computes should disable local authentication | Audit | Reports compute that allows SSH/local auth |
   | Azure ML compute instances should have idle shutdown | Audit | Reports instances that would run (and bill) all night |
   | Deploy registry models only from `reg-ml-XXXX` | **Deny** (preview) | Blocks deployments that use models from **any other** registry |

3. **Tags the resources that already exist** (workspaces, registry, endpoint, ...) with any missing `costCenter` / `project`.
   The Modify policies only act when a resource is created or updated, so the script adds the tags to existing resources itself (seconds).
4. Optional **CanNotDelete lock** on `ws-azureml-XXXX-prod` - try `az ml workspace delete` on it to show the lock blocking it.

> **Optional - show policy remediation instead.** Azure Policy can tag existing resources itself with a *remediation task*.
> It re-checks compliance first, so each one takes ~15-20 minutes. Run them **one at a time**: two at once update the
> same resources together and overwrite each other's tag (or fail with `Conflict` on online endpoints).
> ```powershell
> az policy remediation create --name fix-costcenter --policy-assignment aml-$suffix-inherit-costcenter -g rg-azureml-$suffix --resource-discovery-mode ReEvaluateCompliance
> az policy remediation show --name fix-costcenter -g rg-azureml-$suffix --query provisioningState -o tsv   # wait for Succeeded
> az policy remediation create --name fix-project --policy-assignment aml-$suffix-inherit-project -g rg-azureml-$suffix --resource-discovery-mode ReEvaluateCompliance
> ```

None of these block the Step 1-6 scripts (audit policies only report). Compliance results take **10-30 minutes** to appear.

## 8. FinOps: budget and visibility

```powershell
.\create-aml-budget.ps1 $suffix -ContactEmail you@contoso.com -Amount 50
```
Monthly budget on the resource group with e-mail alerts at 50%, 80%, 100% of actual cost and when the forecast passes 100%. A budget alerts - it never stops anything.

Then show the whole picture in one report:
```powershell
.\show-aml-governance.ps1 $suffix
```
Workspaces (with `env`/`costCenter` tags), registry assets, tags on every resource, policy compliance, non-compliant resources, locks, role assignments, budget and month-to-date cost by resource type (cost data lags 8-24 hours).

## 9. CI/CD (sample)

`cicd\promote-model.yml` is a **GitHub Actions** workflow that runs steps 4 and 5 with these same scripts:
`share` job (DEV ➜ registry) ➜ **manual approval** (GitHub `production` environment) ➜ `deploy` job (registry ➜ PROD).
It logs in with OIDC (no stored passwords) as an identity that has the DataScientist and MLOps personas.
Setup steps are in the comments at the top of the file. It is not active until copied to `.github/workflows/`.

## 10. Clean up

```powershell
.\remove-aml-governance.ps1 $suffix                                         # PROD endpoint, locks, policy assignments, budget
.\remove-aml-governance.ps1 $suffix -DeleteResourceGroup -DeleteGroups    # EVERYTHING incl. Steps 1-5 and the Entra ID groups
```
Locks are always removed first, because they block deletes. With `-DeleteResourceGroup` the delete runs in the background and takes ~10-15 minutes. The registry's managed resource group is removed with the registry.

---

## Quick run (copy/paste)

```powershell
.\create-aml-dev-environment.ps1                    # creates + prints $suffix; skip if Step 5 still exists (then set $suffix)
.\create-aml-registry.ps1 $suffix
.\create-aml-prod-workspace.ps1 $suffix
.\share-aml-assets.ps1 $suffix
.\create-aml-prod-endpoint.ps1 $suffix
.\assign-aml-roles.ps1 $suffix -Persona DataScientist
.\assign-aml-roles.ps1 $suffix -Persona MLOps
.\apply-aml-governance.ps1 $suffix -AddDeleteLock
.\create-aml-budget.ps1 $suffix -ContactEmail you@contoso.com
.\show-aml-governance.ps1 $suffix            # re-run after 10-30 min for policy compliance
.\remove-aml-governance.ps1 $suffix -DeleteResourceGroup -DeleteGroups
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
| `apply-aml-governance.ps1` | Tags, Azure Policy assignments, tags existing resources, optional delete lock |
| `create-aml-budget.ps1` | Monthly budget with e-mail alerts |
| `show-aml-governance.ps1` | One-page governance and cost report |
| `remove-aml-governance.ps1` | Cleanup |
| `sample-loan-request.json` | Request body for the PROD endpoint (same as Step 5) |
| `cicd\promote-model.yml` | Sample GitHub Actions promotion pipeline |
| `*.yml` (generated) | Written by the scripts each run - shows the YAML behind each CLI call. Not kept in git (`.gitignore`) |

## Troubleshooting

| Problem | Fix |
|---|---|
| `Model 'loan-approval-XXXX' not found` | Run `.\create-aml-dev-environment.ps1 $suffix` (or Step 5 steps 1-5) |
| Registry name already taken | Registry names must be unique - use another number |
| `Registry Name ... is invalid` | Names must be 3-33 characters (letters, digits, `-`, `_`) and must not contain `azureml`, `azure` or `microsoft` |
| `'PublicNetworkAccessType.ENABLED' is not part of the allowed value(s)` when creating a project | Bug in the `ml` CLI extension (2.45.x) for `--kind project`. `create-aml-hub.ps1` creates projects through the ARM REST API (`az rest`) instead - re-run it |
| `usage error: --scope SCOPE \| --resource-group NAME` from `az policy ...` | A default resource group is configured (`az config get defaults`), so the CLI sees both. The scripts use the ARM REST API for policy assignments. To clear the default: `az config unset defaults.group` |
| `AuthorizationFailed` on role/policy/budget commands | You need Owner (or User Access Administrator + Resource Policy Contributor) on the subscription |
| `Could not create group` | Your tenant blocks group creation - pass `-Assignee` with an existing user or group |
| `could not add costCenter=..., project=...` from `apply-aml-governance.ps1` | The resource was busy (e.g. an online endpoint still updating) - re-run the script; it only adds tags that are still missing |
| Remediation task fails / not started (optional remediation) | The policy's managed identity needs a few minutes to get its role - wait and create it again with a new `--name` |
| Policy compliance shows nothing | Evaluation takes 10-30 minutes after assignment; `az policy state trigger-scan -g rg-azureml-$suffix` forces a new scan |
| PROD deployment denied by policy | The model is from a registry other than `reg-ml-XXXX` - share it to your registry first |
| Can't delete PROD workspace / resource group | A delete lock exists - `remove-aml-governance.ps1` removes locks first |
| Batch/online image build fails on `bokeh` | Step 5 issue - the DEV model must be the fixed version from `register-best-automl-model.ps1` (tag `env_fix`) |
