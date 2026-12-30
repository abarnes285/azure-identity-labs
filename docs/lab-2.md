# Lab 2 — Test a Function App’s managed identity

**Question.** Can a PowerShell function read `allowed/test.txt` while the same request to `restricted/test.txt` fails? Can we then revoke that access without taking the function offline?

**Original Azure test.** Granting Storage Blob Data Reader on `allowed` changed only that read. After removal, the first read still succeeded. A later request confirmed that Storage denied both reads. The function acquired a token in every phase.

| Phase | Function HTTP | Token acquired | `allowed/test.txt` | `restricted/test.txt` |
| --- | ---: | :---: | ---: | ---: |
| Baseline | 200 | Yes | 403 | 403 |
| Reader on `allowed` | 200 | Yes | 200 | 403 |
| First check after deletion | 200 | Yes | 200 | 403 |
| Later check after deletion | 200 | Yes | 403 | 403 |
| Reader restored on `allowed` | 200 | Yes | 200 | 403 |

Every Storage 403 above returned `AuthorizationPermissionMismatch`. The same deployed code made both GET requests during each test. The [final read and plan](#5-verify-restoration) confirmed that restoring one assignment returned the app to the intended access level.

The original test used a fixed storage account name. In this public version, Terraform passes the data account name to PowerShell through the [Function App settings](https://learn.microsoft.com/en-us/azure/azure-functions/functions-reference-powershell#environment-variables). The read test below records UTC for each invocation. The results above come from the original deployment.

## Which identity made the request?

| Operation | Credential or principal | Permission boundary |
| --- | --- | --- |
| Call `GET /api/TestBlobAccess` | Operator supplies a [function-specific key](https://learn.microsoft.com/en-us/azure/azure-functions/function-keys-how-to) in `x-functions-key` | The endpoint returned 401 without a key. |
| Load the deployment package and use host storage | [User-assigned identity](../identity.tf) | [Storage Blob Data Owner](../host-storage.tf) on the dedicated host account, including the private `function-deployment` container |
| Read the two synthetic blobs | Function App’s system-assigned identity | [Storage Blob Data Reader](../function-rbac.tf) on the data account’s `allowed` container during the grant |

[Function App configuration](../function-app.tf) selects the user-assigned identity by resource ID for [deployment storage](https://learn.microsoft.com/en-us/azure/azure-functions/flex-consumption-how-to) and by client ID for [host storage](https://learn.microsoft.com/en-us/azure/azure-functions/functions-app-settings#azurewebjobsstorage__clientid). Both storage accounts have Shared Key authorization disabled. The app can use either attached identity, so the two identities separate permissions within one app. They do not isolate its code from the host identity.

[run.ps1](../app/TestBlobAccess/run.ps1) requests a token for `https://storage.azure.com/` from the local managed identity endpoint. It omits the identity selector, which [selects the system-assigned identity](https://learn.microsoft.com/en-us/azure/app-service/overview-managed-identity). Terraform uses that identity’s **principal ID** for the role assignment. The operator’s [Lab 1 Contributor grant](../rbac.tf) belongs to a different principal.

The two containers are siblings. A Reader grant on the data account would cover both. Scoping it to `allowed` keeps `restricted` as a negative control. This experiment tested reads only.

## 1. Check the existing lab

After completing Lab 1, [switch to main in the same checkout](lab-1.md#7-continue-to-lab-2). Keep your state, subscription and operator. Confirm the branch is `main` before continuing. Work from the repository root in macOS Terminal with zsh. Run blocks separately and stop on unexpected output. The lab used Terraform 1.17.3, AzureRM 5.16.0, Azure CLI 2.94.0, local PowerShell 7.7 and a Linux Flex Consumption app running PowerShell 7.6 in East US.

- Follow [Lab 1 operator checks](lab-1.md#1-identify-the-operator) and [account discovery](lab-1.md#3-check-the-deployment) to set `ARM_SUBSCRIPTION_ID`, `RG` and `ACCOUNT`. Changing operators can change the Lab 1 assignment.
- Confirm both containers hold a known synthetic `test.txt`. Use [Lab 1 fixture preparation](lab-1.md#preparing-test-data) if needed. Terraform creates the containers. The fixtures and function package require separate steps.
- For provisioning, confirm permission to manage the lab resources, attach the identity, assign roles and deploy the app. For testing, use an authorized operator who can read the app and retrieve the function key. Keep state, connection strings, tokens and keys private.

```bash
git status --short --branch
terraform state list
for provider in Microsoft.Storage Microsoft.ManagedIdentity Microsoft.Web; do
  az provider show --namespace "$provider" --subscription "$ARM_SUBSCRIPTION_ID" \
    --query '{Provider:namespace,State:registrationState}' -o table
done
```

Expect each provider to be `Registered`. [Automatic registration](../providers.tf) is disabled. Resolve missing registrations or unexpected state before proceeding. Keep the [Lab 3 monitoring option](../monitoring.tf) at its default of `false` for a new Lab 2 deployment. The deployed resources can incur Azure charges.

| Starting point | Path |
| --- | --- |
| Existing deployed function, including after restoration | Set the app variables below, then go to [verification](#5-verify-restoration). No redeployment is needed. |
| Existing Lab 1 only | Start with [deployment](#2-deploy-from-lab-1) to capture the pre-grant baseline. |
| Existing Lab 2, authorized revocation exercise | Run [the read test](#3-test-both-blobs) first, then [revoke and restore](#4-change-only-the-reader-assignment). |

### Set the app variables

Once the app exists, replace the `APP` placeholder with its exact name from the verified resource group. Reuse this terminal for the remaining steps. The commands use the nested `properties` fields returned by the tested CLI.

```bash
export RG ARM_SUBSCRIPTION_ID
export APP='<your-lab-function-app-name>'
az functionapp show -g "$RG" -n "$APP" --subscription "$ARM_SUBSCRIPTION_ID" \
  --query '{State:properties.state,HTTPS:properties.httpsOnly,Identities:identity.type}' -o json
APP_PID="$(az functionapp show -g "$RG" -n "$APP" --subscription "$ARM_SUBSCRIPTION_ID" \
  --query identity.principalId -o tsv)"
```

Expect `Running`, HTTPS enabled and both identity types. Stop if `APP_PID` is empty. Compare it locally with the principal in the Reader plan. Keep the host identity’s separate assignment intact.

### Check host settings independently

Terraform repeatedly proposed a null value for the bare `AzureWebJobsStorage` key even though the configuration and live setting both showed an empty string. The temporary [ignore_changes](https://developer.hashicorp.com/terraform/language/meta-arguments/lifecycle#ignore_changes) rule covers only this key. A clean plan can miss a change there. Inspect the live setting without printing any values.

```bash
az functionapp config appsettings list -g "$RG" -n "$APP" --subscription "$ARM_SUBSCRIPTION_ID" \
  --query "[?starts_with(name, 'AzureWebJobsStorage')].{Setting:name,Empty:value==''}" -o table
```

Expect `Empty=true` for the bare key and `false` for `__accountName`, `__credential` and `__clientId`. This checks presence and emptiness only. Investigate missing or unexpected settings separately from the role change.

## 2. Deploy from Lab 1

**Skip this section for a deployed app.** This path assumes the five original Lab 1 resources and no temporary verifier assignment. The original build was staged. The combined plan below is an expected result for that starting point.

The checked-in configuration already includes the Reader grant. For a baseline, start with a clean working tree and temporarily move only [function-rbac.tf](../function-rbac.tf) outside Terraform’s `.tf` file set. Check that the backup name is unused. Keep the change local and avoid switching branches during this exercise.

```bash
mv -n function-rbac.tf function-rbac.tf.disabled
git status --short
terraform init -lockfile=readonly
terraform validate
terraform plan
```

Expect six additions and no other actions. Check for the host identity, host account, host Blob Data Owner assignment, deployment container, FC1 plan and Function App. If the plan differs, stop and investigate. If abandoning the exercise, move the file back before leaving the checkout.

Run `terraform apply` and review the new plan at the prompt. Approve only the expected resources. [Set the app variables](#set-the-app-variables) and check host settings. The HTTP trigger requires a separate code deployment.

### Package and deploy the function

Confirm that Terraform set `LAB_DATA_STORAGE_ACCOUNT` to the **data** account discovered in Lab 1. The host account serves deployment and runtime storage. No local changes to the PowerShell file are required.

```bash
configured_account="$(az functionapp config appsettings list -g "$RG" -n "$APP" \
  --subscription "$ARM_SUBSCRIPTION_ID" \
  --query "[?name=='LAB_DATA_STORAGE_ACCOUNT'].value" -o tsv)" &&
  test -n "${ACCOUNT:-}" && test "$configured_account" = "$ACCOUNT" &&
  printf '%s\n' 'Data account matches Lab 1'
```

Stop unless the command prints `Data account matches Lab 1`. Check your subscription, app name and Terraform configuration before continuing.

Build a fresh ZIP outside the repository. Check that the archive contains exactly the three listed files with `host.json` at the root.

```bash
pkgdir="$(mktemp -d)" &&
  (cd app && zip -q -MM "$pkgdir/lab.zip" host.json TestBlobAccess/function.json TestBlobAccess/run.ps1) &&
  unzip -l "$pkgdir/lab.zip"
```

The following command publishes code to the selected Function App. Verify the target before running it. Wait for successful deployment and trigger sync, then confirm that Azure lists `TestBlobAccess`. HTTP 202 alone indicates only acceptance.

```bash
az functionapp deployment source config-zip -g "$RG" -n "$APP" \
  --subscription "$ARM_SUBSCRIPTION_ID" --src "$pkgdir/lab.zip" --build-remote false
az functionapp function list -g "$RG" -n "$APP" --subscription "$ARM_SUBSCRIPTION_ID" \
  --query '[].name' -o tsv
```

Run the next test before adding the grant. Expect two denials with a token. Then [enable the Reader assignment](#grant-or-restore) and repeat the test without changing the package.

## 3. Test both blobs

Start with the [app variables](#set-the-app-variables) and run this block in that same zsh session. It starts a short-lived PowerShell process, retrieves the function-specific key into memory and sends it in a header. Keep shell tracing and debug logging off. The request reads the synthetic blobs and prints only status fields. Record the UTC timestamp for each attempt.

```bash
pwsh -NoProfile -Command '
$ErrorActionPreference = "Stop"
if (!$env:APP -or !$env:RG -or !$env:ARM_SUBSCRIPTION_ID) { throw "Set the lab variables first." }
$target = @("--name", $env:APP, "--resource-group", $env:RG, "--subscription", $env:ARM_SUBSCRIPTION_ID)
$domain = az functionapp show @target --query properties.defaultHostName -o tsv --only-show-errors
if ($LASTEXITCODE -ne 0 -or $domain -notmatch "^[a-z0-9.-]+\.azurewebsites\.net$") {
    throw "Check the app hostname before sending a key."
}
$key = az functionapp function keys list @target --function-name TestBlobAccess --query default -o tsv --only-show-errors
if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($key)) { throw "Function key unavailable." }
$request = @{
    Uri = "https://$domain/api/TestBlobAccess"
    Method = "Get"
    Headers = @{"x-functions-key" = $key}
    MaximumRedirection = 0
    SkipHttpErrorCheck = $true
    ConnectionTimeoutSeconds = 90
}
"UTC = $([DateTime]::UtcNow.ToString("o"))"
$result = Invoke-RestMethod @request -StatusCodeVariable functionStatus
"Function HTTP = $functionStatus"
"Token acquired = $($result.TokenAcquired)"
if ($functionStatus -eq 500 -and $result.ErrorCode -eq "InvalidDataAccount") { throw "Check LAB_DATA_STORAGE_ACCOUNT." }
if ($functionStatus -ne 200 -or $result.TokenAcquired -ne $true) { throw "Check the trigger and identity." }
$rows = @($result.Results)
if ($rows.Count -ne 2 -or $rows.Container -notcontains "allowed" -or $rows.Container -notcontains "restricted") {
    throw "Expected one result for each container."
}
$rows | Format-Table Container, StatusCode, ErrorCode -AutoSize
'
```

| Observation | Interpretation and next check |
| --- | --- |
| Function 401 | Check the function key and [trigger authorization](../app/TestBlobAccess/function.json). The blob test has yet to run. |
| Function 500 with `InvalidDataAccount` | Check that `LAB_DATA_STORAGE_ACCOUNT` contains a [valid storage account name](https://learn.microsoft.com/en-us/azure/azure-resource-manager/troubleshooting/error-storage-account-name). The function stops before requesting a token. |
| Function 503 and `TokenAcquired=False` | The script could not get a token. Check the app’s system-assigned identity and token request. |
| Function 200 and token acquired | Inspect **both** Storage rows. A successful invocation can contain two denials. |
| Storage 403 with `AuthorizationPermissionMismatch` | Check the principal, data role, exact scope and time since the last role change. |
| Storage 404 or `RequestFailed` with no status | Verify the account, fixture and network path. Neither result demonstrates an RBAC denial. |
| Unexpected Storage 200 on `restricted` | Stop. Confirm the deployed target and identity. Inspect direct, inherited and group grants before changing access. |

## 4. Change only the Reader assignment

Each change below requires approval to modify access in the sandbox. Keep the same code, principal and test data. Do not commit the temporary rename. Run `terraform apply` only when its interactive plan matches the reviewed action exactly.

### Grant or restore

With the Reader file disabled and the role absent, bring it back and review the plan.

```bash
mv -n function-rbac.tf.disabled function-rbac.tf
terraform validate
terraform plan
```

Expect **1 to add, 0 to change, 0 to destroy**. Verify `azurerm_role_assignment.function_allowed_reader` names the app’s system-assigned principal, Storage Blob Data Reader and the data account’s `/blobServices/default/containers/allowed` scope. No host setting should change. Apply with `terraform apply` and follow [verification](#5-verify-restoration).

### Revoke

Begin with the verified `200 / 403` result and a clean plan. Removing this grant interrupts the app’s read access to `allowed`. The function, its identities, host storage, both containers and their contents should remain in place.

```bash
mv -n function-rbac.tf function-rbac.tf.disabled
terraform validate
terraform plan
```

Expect **0 to add, 0 to change, 1 to destroy**. Only `azurerm_role_assignment.function_allowed_reader` should be removed. Review and approve that action with `terraform apply`. Repeat [the same two reads](#3-test-both-blobs) and record the results. Expect `403 / 403` once the change takes effect.

### Investigate a read that still succeeds

Check the Azure Activity Log for the exact role assignment’s delete event. Review the principal’s direct and inherited grants at the container. The following query also surfaces group assignments for investigation. A group row alone does not establish membership.

```bash
DATA_ID="$(az storage account show -g "$RG" -n "$ACCOUNT" --subscription "$ARM_SUBSCRIPTION_ID" \
  --query id -o tsv)"
SCOPE="$DATA_ID/blobServices/default/containers/allowed"
az role assignment list --scope "$SCOPE" --include-inherited --fill-principal-name false \
  --subscription "$ARM_SUBSCRIPTION_ID" \
  --query "[?principalId=='$APP_PID' || principalType=='Group'].{Role:roleDefinitionName,Type:principalType,Scope:scope}" -o table
```

On December 20, 2026, the Activity Log recorded a successful assignment write at 15:14:44 UTC and deletion at 15:34:49 UTC. The scope query returned no matching rows. The first post-removal read still succeeded on `allowed`. A later read returned 403 on both containers.

That sequence is consistent with [RBAC propagation](https://learn.microsoft.com/en-us/azure/storage/blobs/assign-azure-role-data-access). The roughly 20 minutes between the two events measures the **grant lifetime**. The original read attempts lacked timestamps, so the enforcement delay is unknown. Terraform reported no changes even while the first read still succeeded. The plan checked the declared resources. Repeating the blob request confirmed that access eventually stopped.

For a new test, repeat the read after a short wait. If the mismatch persists, verify the deployed script, effective identity, scope and response codes before changing anything else. To return to the checked-in configuration, [restore the grant](#grant-or-restore).

## 5. Verify restoration

Terraform recreated the Reader assignment in 32 seconds with one addition, zero changes and zero deletions. The next plan reported no changes. A separate check of the live host settings showed an empty `AzureWebJobsStorage` and three populated identity settings.

The first post-restoration test returned `200 / 403`. A repeat invocation started on December 20, 2026 at 16:27:01 UTC. The function returned HTTP 200 with `TokenAcquired=True`. Storage returned 200 for `allowed/test.txt` and 403 with `AuthorizationPermissionMismatch` for `restricted/test.txt`.

For future runs, verify both the application and configuration.

- [ ] [Repeat the function test](#3-test-both-blobs). Expect function HTTP 200, a token, `allowed` 200 and `restricted` 403 with `AuthorizationPermissionMismatch`.
- [ ] Run `terraform plan` with `function-rbac.tf` present. Expect no changes. [Check the ignored host setting](#check-host-settings-independently) separately.

Run `git status --short` to confirm the rename is reversed. Keep only sanitized outcomes and timestamps in documentation. Store any required evidence securely outside version control.

**Cleanup scope.** Revoking one grant leaves the app and storage running. A full `terraform destroy` in this root affects every deployed lab, including test data and any Lab 3 workspace. Review a destroy plan and preserve any required data before an authorized teardown. A clean rebuild and full teardown were outside this test.

**Continue to [Lab 3](lab-3.md).** Keep the app, both blobs and the restored Reader assignment. The next experiment compares timed reads with Azure's authorization decisions.
