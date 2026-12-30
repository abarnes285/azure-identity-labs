# Lab 3 · Did the Function still have access?

In [Lab 2](lab-2.md), I saw a successful read after I removed the Function's Reader role. I hadn't recorded the time of each request. This time I polled the same two blobs about every five seconds and compared the results with Azure's record of the role changes and read requests.

**One denial would have ended the investigation too early.** Storage logged a successful read roughly four seconds after its first denial. The policy details for that read named the assignment I had just removed.

## What I observed

Times below are relative to the two successful Activity Log operations. I kept the account, principal and assignment identifiers out of the published results.

| Elapsed time | Evidence from the original Azure run |
| --- | --- |
| Deletion + 0 s | The Activity Log recorded a successful role assignment deletion. |
| Deletion + 76.15 s | Storage logged the first HTTP 403 for `allowed/test.txt`. The decision was `Denied` with reason `NoApplicablePolicy`. |
| Deletion + 80.33 s | Storage logged HTTP 200. The decision was `Granted` and the assignment ID matched the removed grant. |
| Deletion + 81.37 s | Storage logged another HTTP 403 with `NoApplicablePolicy`. |
| Deletion + 190.39 s | The Activity Log recorded the successful role assignment write. |
| Restoration + 121.35 s | Storage logged the first successful read after the write. The final two client samples both returned the intended 200 and 403. |

All five requests in the detailed authorization check used OAuth and the Function's system-assigned object ID. All three grants named the same container-level Reader assignment. This is consistent with [delayed RBAC enforcement](https://learn.microsoft.com/en-us/azure/role-based-access-control/troubleshooting). I couldn't establish the exact moment continuous denial began or which internal mechanism caused the delay.

### Why I kept two counts

I counted reads of `allowed/test.txt` from the successful delete up to, but excluding, the successful write. The monitor's `Stage` column tracks operator prompts and can change before the role does.

| Source | HTTP 200 | Permission denied | Total |
| --- | ---: | ---: | ---: |
| Storage service logs | 16 | 18 | 34 |
| Function calls entirely inside the interval | 14 | 24 | 38 |

Of the 34 Storage timestamps, 25 fell within a client request window. All 25 agreed on status. The other nine landed on exact ten-second boundaries in the export. Each Storage record had a distinct `CorrelationId`, but `ClientRequestId` was empty. I couldn't pair the remaining events with confidence. A future test could send a unique [client request ID](https://learn.microsoft.com/en-us/rest/api/storageservices/get-blob) on each outbound Blob GET and return it to the monitor.

Across all 75 calls the Function returned HTTP 200, acquired a token and received HTTP 403 for `restricted/test.txt`. That second blob helped me check that restoring the grant had kept access limited to `allowed`.

## 1. Check the starting point

Use an isolated subscription with synthetic blobs and the same checkout, state and operator as [Lab 2](lab-2.md#5-verify-restoration). The public Terraform example makes monitoring optional. The results above come from the original run. The public monitor takes your own resource names and the queries use example times.

- Use Azure CLI, PowerShell 7.4 or later and the repository's pinned Terraform configuration. The shell commands below use zsh from the repository root.
- The operator needs permission to manage the lab's workspace, diagnostic setting and role assignment, retrieve the function-specific key, read the Activity Log and query the workspace.
- Confirm the [operator and subscription](lab-1.md#1-identify-the-operator), [storage variables](lab-1.md#3-check-the-deployment) and [app variables](lab-2.md#set-the-app-variables). Use the data account for `ACCOUNT`. Keep `ARM_SUBSCRIPTION_ID` exported in **both** terminals.

Run these checks in the terminal you'll use for Terraform. Stop unless both providers are registered, the plan is clean and the [initial read test](lab-2.md#3-test-both-blobs) returns `200 / 403`. Automatic provider registration is disabled in this project.

```bash
for provider in Microsoft.OperationalInsights Microsoft.Insights; do
  az provider show --namespace "$provider" --subscription "$ARM_SUBSCRIPTION_ID" \
    --query '{Provider:namespace,State:registrationState}' -o table
done
terraform validate
terraform plan
```

Before removal, look up the assignment in the same terminal. Keep its GUID and the system-assigned principal ID private for the queries. Expect one matching Reader grant on this exact container. Stop if the principal, scope or role differs.

```bash
DATA_ID="$(az storage account show -g "$RG" -n "$ACCOUNT" \
  --subscription "$ARM_SUBSCRIPTION_ID" --query id -o tsv)"
SCOPE="$DATA_ID/blobServices/default/containers/allowed"
az role assignment list --scope "$SCOPE" --subscription "$ARM_SUBSCRIPTION_ID" \
  --fill-principal-name false \
  --query "[?principalId=='$APP_PID' && roleDefinitionName=='Storage Blob Data Reader'].{Assignment:name,Scope:scope}" -o table
```

## 2. Enable reads on the data account

[monitoring.tf](../monitoring.tf) sends only [StorageRead](https://learn.microsoft.com/en-us/azure/azure-monitor/reference/supported-logs/microsoft-storage-storageaccounts-blobservices-logs) from the data account's Blob service to a dedicated lab workspace. The host account, write logs and delete logs are outside this test. Retention is 30 days. The 0.1 GB [daily cap](https://learn.microsoft.com/en-us/azure/azure-monitor/logs/daily-cap) can interrupt logging and excess ingestion can still be billed.

Create the following Git-ignored file only if it doesn't already exist. If it exists, inspect it first. Terraform [automatically loads](https://developer.hashicorp.com/terraform/language/values/variables) the file on each plan and apply.

```bash
test ! -e lab-3.auto.tfvars && printf '%s\n' 'enable_blob_read_monitoring = true' > lab-3.auto.tfvars
terraform plan
```

From the restored Lab 2 baseline expect **two additions** and no other changes. Confirm the workspace and diagnostic setting target the intended subscription, resource group and Blob service. Run `terraform apply` and approve only that same plan. Keep the file in place throughout the test. Removing it can schedule both resources for deletion.

## 3. Confirm the evidence is arriving

In the second terminal, set the same [app variables](lab-2.md#set-the-app-variables). Confirm the active account and the expected subscription name. The [monitor](../scripts/Watch-BlobAccess.ps1) retrieves the function key in memory, uses an HTTPS header and saves intervals and results under `~/AzureLabEvidence`. Keep tracing off and keep exports outside Git.

```bash
SUB_NAME="$(az account show --subscription "$ARM_SUBSCRIPTION_ID" --query name -o tsv)"
pwsh -NoProfile -File ./scripts/Watch-BlobAccess.ps1 \
  -SubscriptionName "$SUB_NAME" -ResourceGroup "$RG" -FunctionApp "$APP" -VerifyOnly
```

Expect two consecutive `200 / 403` samples. In the new workspace, open **Logs → KQL mode**. Replace both placeholders and run this query in the portal. Wait for recent rows for both test blobs before changing the role. The table is [created when events first arrive](https://learn.microsoft.com/en-us/azure/azure-monitor/data-collection/diagnostic-settings).

```kusto
StorageBlobLogs
| where TimeGenerated > ago(30m)
| where AccountName == "<data-storage-account>" and OperationName == "GetBlob"
| where RequesterObjectId =~ "<system-assigned-object-id>"
| extend Container = tostring(split(ObjectKey, "/")[2])
| where Container in ("allowed", "restricted")
| where ObjectKey == strcat("/", AccountName, "/", Container, "/test.txt")
| project TimeGenerated, Container, StatusCode, StatusText
| order by TimeGenerated desc
```

## 4. Run the controlled change

This exercise temporarily removes the Function's ability to read the allowed blob. Keep the deployment, test data, host identity and operator access unchanged. Run the monitor in the second terminal without `-VerifyOnly`.

```bash
pwsh -NoProfile -File ./scripts/Watch-BlobAccess.ps1 \
  -SubscriptionName "$SUB_NAME" -ResourceGroup "$RG" -FunctionApp "$APP"
```

| Monitor output | Action in the Terraform terminal |
| --- | --- |
| `BASELINE READY` | Follow [Revoke](lab-2.md#revoke). Review the plan and remove only `azurerm_role_assignment.function_allowed_reader`. |
| `TWO DENIALS OBSERVED` | Confirm the removal completed. Follow [Grant or restore](lab-2.md#grant-or-restore) to restore only that same principal, role and container scope. |
| `ACCESS VERIFIED` | Confirm that the role write actually completed. Repeat `-VerifyOnly` after the write and check `terraform plan` for no changes. |

**If the monitor fails**, check the current assignment and restore `function-rbac.tf` if it was moved. Review the plan and apply only a missing Reader grant. The monitor cannot change RBAC. A failed token request or a Function 401 gives no evidence of a Blob permission denial. If `restricted` becomes readable, stop and inspect the selected account, identity and inherited roles before granting anything else.

## 5. Reconcile the events

Find the [successful role changes](https://learn.microsoft.com/en-us/azure/role-based-access-control/change-history-report) in the Activity Log. The following read-only command returns candidate events for the resource group. Match the original assignment ID on deletion and verify the restored grant's scope and identity on creation. A recreated assignment can have a different GUID.

```bash
az monitor activity-log list --resource-group "$RG" --subscription "$ARM_SUBSCRIPTION_ID" \
  --offset 2h --query "[?status.value=='Succeeded' && (operationName.value=='Microsoft.Authorization/roleAssignments/delete' || operationName.value=='Microsoft.Authorization/roleAssignments/write')].{UTC:eventTimestamp,Operation:operationName.value,Resource:resourceId}" -o json
```

Run each linked query separately in Log Analytics. Use the full UTC precision from the Activity Log. The dates in the scripts are examples.

| Query input | Local value |
| --- | --- |
| `LabDataAccount` | `ACCOUNT` from Lab 1 |
| `LabPrincipal` | `APP_PID` from Lab 2, the system-assigned principal's object ID |
| `Revoked` and `Restored` | UTC times of the successful delete and write |
| `RemovedGrant` | Original assignment GUID from step 1, used in the detail query |

1. [Measure the window](../queries/role-change.kql). Check `SuccessAfterDenial` as well as the first denial. The query looks for recovery through ten minutes after the write. Extend the window if needed. An empty result or a missing timestamp leaves the observation unresolved.
2. [Inspect the authorization decisions](../queries/authorization.kql). This query keeps other callers visible. Compare the caller and assignment for the last success with the surrounding denials. Multiple policies can share one `LogRow`. Count reads with the first query.

## 6. Leave the lab in a known state

Verify the Reader is restored, `allowed` returns 200, `restricted` returns 403 and Terraform proposes no changes. Keep the workspace for further analysis only while needed. Preserve required evidence privately.

To remove monitoring alone, edit `lab-3.auto.tfvars` to set `enable_blob_read_monitoring = false`. From a healthy Lab 3 deployment, `terraform plan` should show only the workspace and diagnostic setting being removed. Review the effect on your logs before approving `terraform apply`. A full destroy affects the other labs as well. Avoid switching to an earlier tag against this state.
