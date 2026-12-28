# Lab 1 — Reproduce container-scoped access

**Goal.** Use one Microsoft Entra user to test two private containers under the same storage account. Only `allowed` should accept that user’s blob operations. Keep the same user, network and account throughout the comparison.

| Starting point | Where to begin |
| --- | --- |
| Fresh, isolated subscription or unused lab group name | [Identify the operator](#1-identify-the-operator), then [deploy](#2-deploy-with-terraform). |
| Existing lab with local state | Complete section 1, skip deployment and [check the resources](#3-check-the-deployment). |
| Repeat the restricted download | Complete sections 1, 3 and [4](#4-test-a-known-blob). These checks leave permissions and Azure data unchanged. |

## 1. Identify the operator

Use the repository root in macOS Terminal (zsh) or Bash. Run the blocks individually in the same terminal. Stop on unexpected errors. Use a separate login session for the verifier.

### Prerequisites

- Git, Azure CLI 2.x, Terraform 1.17.x and standard Unix tools. The original run used Azure CLI 2.94.0 and Terraform 1.17.3. [version.tf](../version.tf) pins AzureRM 5.16.0. Keep the committed [lock file](../.terraform.lock.hcl). The `lab-1.1` tag includes AzureRM package checksums for Linux and macOS on x64 and ARM64, plus Windows x64.
- An active Azure public cloud subscription that permits Standard LRS StorageV2 in East US. The workstation must reach the Blob endpoint over HTTPS. Storage and transactions can incur charges. Check trial expiration, remaining credit and budget alerts before deploying. Alerts do not stop spending.
- A human Entra user with permission to create and remove the resource group, storage account and containers and to read, create and delete role assignments at the relevant scopes. Subscription Owner in a dedicated sandbox is sufficient. Use delegated permissions where available. No pre-existing data grant should give this user access to `restricted`, including through a group or parent scope.
- A **verifier** is a second user who already has read access to the synthetic blob in `restricted`. Storage Blob Data Reader there suffices. For an isolated lab without an existing verifier, see [Optional temporary verifier](#optional-temporary-verifier). Otherwise, leave the restricted download pending and continue the other tests.

For a new deployment, clone the repository at the `lab-1.1` tag. The default branch also contains the Function App. Git checks out the tag in detached HEAD mode, which is expected for this exercise. For an existing deployment, keep the directory that contains your state and skip cloning.

```bash
git clone --branch lab-1.1 https://github.com/abarnes285/azure-identity-labs.git
cd azure-identity-labs
git describe --tags --exact-match
```

Before deploying, confirm the last command printed `lab-1.1`. Never apply that tag against a state file that already includes Lab 2. Terraform would propose removing those additional resources.

Sign in as the operator if needed. Choose the sandbox subscription in the login prompt. Inspect the account locally before continuing. If already signed in, start at `az account show`. Keep account IDs, email addresses and tokens out of the repository.

```bash
az login --output none
az account show --query '{subscription:name,state:state,user:user.name,type:user.type}' -o table
```

Confirm the expected subscription is `Enabled` and the account is a user. Use a clean shell without alternate Terraform service credentials, storage keys, connection strings or SAS environment variables. Set the subscription for AzureRM, restrict permissions on new files and inspect the storage provider registration. The assignment in [rbac.tf](../rbac.tf) follows the identity running Terraform.

```bash
umask 077
RG=rg-azure-identity-lab
ARM_SUBSCRIPTION_ID="$(az account show --query id -o tsv)"
export ARM_SUBSCRIPTION_ID
az provider show --namespace Microsoft.Storage --subscription "$ARM_SUBSCRIPTION_ID" \
  --query registrationState -o tsv
```

Expect `Registered`. [providers.tf](../providers.tf) disables automatic provider registration. Only for a fresh deployment, if it is missing, an authorized subscription administrator can register Microsoft.Storage. Skip this block if already registered. Recheck the status before proceeding.

```bash
az provider register --namespace Microsoft.Storage --subscription "$ARM_SUBSCRIPTION_ID" --wait
```

## 2. Deploy with Terraform

**Fresh deployment only.** Check that the fixed group name is unused. Local Terraform state stays on the original machine. If the group exists, stop and recover the correct state or use the original checkout. Never point a fresh deployment at an existing group.

```bash
az group exists --name "$RG" --subscription "$ARM_SUBSCRIPTION_ID"
```

After a `false` result, install the locked provider, check formatting, validate the configuration and save a proposed deployment for review. State, backups and saved plans can contain secrets. Keep them private. The repository ignores `*.tfplan`. If you cancel deployment or teardown, delete the unused local plan before a later run.

```bash
terraform init -lockfile=readonly
terraform fmt -check -diff
terraform validate
terraform plan -out=lab1.tfplan
```

Expect **5 to add, 0 to change, 0 to destroy**. Review the group, storage account, `allowed`, `restricted` and a single Storage Blob Data Contributor assignment to the operator on `allowed`. The client configuration data source is a lookup. [storage.tf](../storage.tf) derives a name from the group ID. Azure requires a globally unique name. If Azure reports a name conflict, resolve it before proceeding.

Apply only the reviewed plan. Applying a saved plan immediately makes the changes without another approval prompt. After success, remove that local plan, inspect tracked addresses and check for drift.

```bash
terraform apply lab1.tfplan && rm -f lab1.tfplan
terraform state list
terraform plan
```

Expect five managed resources plus the client configuration lookup and a final plan with no changes. If an apply fails, retain the state, diagnose the error and regenerate the plan before retrying.

## 3. Check the deployment

Use Azure’s management API to locate the account in this dedicated group. This avoids hard-coding one environment’s name. Confirm there is exactly one matching account before continuing. Stop if it is empty, ambiguous or unexpected.

```bash
ACCOUNT="$(az storage account list --resource-group "$RG" --subscription "$ARM_SUBSCRIPTION_ID" \
  --query "[?starts_with(name, 'staziddata')].name" -o tsv)"
printf 'Lab storage account = %s\n' "$ACCOUNT"
```

Check provisioning, security settings and the two container names. A successful management lookup alone says nothing about access to blob contents.

```bash
az storage account show --name "$ACCOUNT" --resource-group "$RG" --subscription "$ARM_SUBSCRIPTION_ID" \
  --query '{state:provisioningState,region:location,https:enableHttpsTrafficOnly,tls:minimumTlsVersion,sharedKey:allowSharedKeyAccess,anonymous:allowBlobPublicAccess}' -o table
az storage container-rm list --storage-account "$ACCOUNT" --resource-group "$RG" \
  --subscription "$ARM_SUBSCRIPTION_ID" --query '[].{container:name,publicAccess:publicAccess}' -o table
```

Expect `Succeeded`, `eastus`, HTTPS enabled, `TLS1_2`, Shared Key and anonymous access both false, and `None` for public access on both containers. Private containers can still have a public network endpoint.

## 4. Test a known blob

Keep the operator signed in throughout. Every `--auth-mode login` uses the current Entra identity. The verifier should use a separate Azure CLI profile or their own workstation. Two terminal tabs using the same profile share a login.

| Operator action | Expected in `allowed` | Expected in `restricted` |
| --- | --- | --- |
| Download a verified synthetic blob | Bytes match the expected text | HTTP 403 with `AuthorizationPermissionMismatch` |
| List blobs | Success, including the test blob | Permission denied |
| Upload a new name | Success | Permission denied |

### A. Positive control

I uploaded `allowed/test.txt` with the exact contents `Azure Identity Lab Test` and no trailing newline. Terraform creates empty containers. For a clean deployment, [prepare the synthetic files](#preparing-test-data) first. Keep `test.txt` as the default for both sides, or set `RESTRICTED_BLOB` to the exact simple, URL-safe name of an existing approved test blob supplied by the verifier.

Create a private temporary directory outside Git. An empty directory prevents a stale local file from looking like a successful download. Compare bytes only after a successful transfer.

```bash
ALLOWED_BLOB=test.txt
RESTRICTED_BLOB=test.txt
RUN_DIR="$(mktemp -d)"
printf '%s' 'Azure Identity Lab Test' > "${RUN_DIR:?}/expected.txt"
az storage blob download --account-name "$ACCOUNT" --container-name allowed \
  --name "$ALLOWED_BLOB" --auth-mode login --file "$RUN_DIR/allowed.txt" \
  --no-progress --output none &&
  cmp "$RUN_DIR/expected.txt" "$RUN_DIR/allowed.txt" &&
  printf '%s\n' 'Allowed download matched'
```

Continue only on `Allowed download matched`. Without a verifier, skip B through D and [test list and write access](#5-test-listing-and-writing). Allow up to ten minutes for a new role to propagate. Retry the control before diagnosing the negative case. Do not grant a broader role to make the test pass.

### B. Verifier checks the restricted blob

In the verifier’s separate session, set the account to the **same** name printed in section 3. Use the agreed blob name. The verifier checks metadata without downloading the contents. If the blob changes, its ETag changes.

```bash
ACCOUNT='<account name from section 3>'
RESTRICTED_BLOB=test.txt
az account show --query '{subscription:name,user:user.name}' -o table
date -u '+%Y-%m-%dT%H:%M:%SZ'
az storage blob show --account-name "$ACCOUNT" --container-name restricted \
  --name "$RESTRICTED_BLOB" --auth-mode login \
  --query '{name:name,bytes:properties.contentLength,etag:properties.etag}' -o json
```

Record the UTC time, account, container, name, nonzero byte count and ETag privately. If the verifier gets a 404, a permission error or no ETag, **skip C and D**. A previous denied upload gives no evidence of existence. Use an approved fixture or mark the download pending and [continue with list and write tests](#5-test-listing-and-writing).

### C. Operator attempts the restricted download

Return to the original operator session. Check the identity still matches section 1 and confirm the printed target matches the verifier’s evidence. If the identity or target differs, stop. Use a fresh local path for this download.

```bash
az account show --query '{subscription:name,user:user.name}' -o table
printf 'Target = %s/restricted/%s\n' "$ACCOUNT" "$RESTRICTED_BLOB"
date -u '+%Y-%m-%dT%H:%M:%SZ'
az storage blob download --account-name "$ACCOUNT" --container-name restricted \
  --name "$RESTRICTED_BLOB" --auth-mode login --file "${RUN_DIR:?}/restricted.txt" \
  --no-progress --output none
```

Expect a permission error. A successful download fails the isolation test. If the CLI only prints a generic permission message, repeat the GET with `az rest` below to expose the service error code. It uses the signed-in user’s Entra token for Azure Storage. The API version and UTC date supply the required request headers. Keep verbose output private.

```bash
az rest --method get --resource https://storage.azure.com/ \
  --url "https://${ACCOUNT}.blob.core.windows.net/restricted/${RESTRICTED_BLOB}" \
  --headers 'x-ms-version=2023-11-03' "x-ms-date=$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S GMT')" \
  --output-file "${RUN_DIR:?}/restricted-rest.txt" --verbose --output none
```

### D. Verifier checks the object again

Immediately repeat the timestamp and `az storage blob show` from step B in the verifier session. Confirm the same account, blob name, length and ETag. Do not infer success from a nonzero exit status, a missing output file or an empty output file.

| Evidence | Decision |
| --- | --- |
| Positive control matched, both verifier checks match, restricted GET returned `403 Forbidden` with `AuthorizationPermissionMismatch` | **Pass.** The user lacked read permission on an existing blob. |
| Restricted GET succeeded | **Fail.** Check the active principal, group memberships and inherited data roles at the account, resource group and subscription. |
| `404 BlobNotFound`, changed ETag, missing proof, failed control or generic 403 | **Inconclusive.** Check the exact path, verifier access and network rules. Repeat the full comparison. |
| 401, DNS failure, timeout or local file error | **Inconclusive.** Correct the login, connection or destination and rerun. |

For the lab record, save the date, operator alias, synthetic filename, matching ETag check, control result, HTTP status and service code. Redact personal details, IDs, tokens and raw logs before committing. Update the [README table](../README.md#observed-results) only when the evidence supports it.

### Optional temporary verifier

Skip this section when a separate authorized user can already verify the blob. For an empty lab, use a dedicated, non-admin Entra member with no inherited blob access. This optional exercise **adds temporary permissions** and requires authorization. If the file already exists, use Storage Blob Data Reader for verification alone. The Contributor example below is for creating the test file and also permits deletion.

1. **Terminal 2, verifier.** Use a separate CLI profile. Browser login lets a user without a visible subscription sign in to the tenant. Choose the verifier explicitly. If Security Defaults blocks device code sign-in with `530035`, use the browser login below and leave the policy enabled. Check the displayed name and keep the object ID private.

```bash
mkdir -p -m 700 "$HOME/.azure-lab-verifier"
export AZURE_CONFIG_DIR="$HOME/.azure-lab-verifier"
az login --allow-no-subscriptions --output none
az ad signed-in-user show --query '{name:displayName,objectId:id}' -o json
```

2. **Terminal 2, baseline.** Set the verified account name from section 3. Check both containers before the grant. Expect two permissions errors. Investigate any successful list, including `[]`, before adding access.

```bash
ACCOUNT='<account name from section 3>'
for container in allowed restricted; do
  printf '%s\n' "$container"
  az storage blob list --account-name "$ACCOUNT" --container-name "$container" \
    --auth-mode login --query '[].name' --output json
done
```

3. **Terminal 1, operator.** Confirm the original operator with `az account show`. Keep the original checkout, local state and operator session for every Terraform command. Only if the temporary resource is absent, add this local `verifier.tf` alongside `rbac.tf`. The variable supplies the verifier’s identity. Reusing the current Terraform client’s object ID would give the operator access and invalidate the test.

```hcl
variable "verifier_object_id" {
  description = "Microsoft Entra object ID of the Lab Storage Verifier user"
  type        = string
}

resource "azurerm_role_assignment" "verifier_restricted" {
  scope                = azurerm_storage_container.test["restricted"].id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = var.verifier_object_id
  principal_type       = "User"
}
```

4. Format the local file, validate and preview. Enter the verifier’s object ID when prompted. Keep this file in place until cleanup. Subsequent plans ask for the same input while it is present.

```bash
terraform fmt verifier.tf
terraform validate
terraform plan -out=verifier.tfplan
```

5. Proceed only if the plan adds `azurerm_role_assignment.verifier_restricted` for the verifier on `restricted`, with **1 to add, 0 to change, 0 to destroy**. Applying a saved plan does not prompt again. Remove the local plan after a successful apply.

```bash
terraform apply verifier.tfplan && rm -f verifier.tfplan
```

6. In Terminal 2, repeat the list checks. After propagation, `restricted` should list successfully and `allowed` should remain denied. Use [Preparing test data](#preparing-test-data) only if the file is absent. Complete the download checks and [revoke the temporary grant](#revoke-the-temporary-grant).

### Preparing test data

**Skip this subsection for existing fixtures.** For a new lab, the operator can create `allowed/test.txt`. A different user with existing write access to `restricted` can create `restricted/test.txt` if authorized. If no such user exists, leave the restricted read pending. These steps make no additional role assignments.

Choose the target in each writer’s own session. The operator keeps the account from section 3 and sets the target as follows.

```bash
TARGET=allowed
```

Only the already-authorized restricted writer runs the next block. Replace the placeholder with the exact account from section 3.

```bash
ACCOUNT='<account name from section 3>'
TARGET=restricted
```

Each writer then runs this block in their own session. It uses a temporary local file and refuses to overwrite an existing blob. Confirm the printed destination first. If the upload fails, resolve the error or verify a pre-existing synthetic file before testing.

```bash
printf 'Destination = %s/%s/test.txt\n' "${ACCOUNT:?}" "${TARGET:?}"
```

```bash
SEED_DIR="$(mktemp -d)"
printf '%s' 'Azure Identity Lab Test' > "${SEED_DIR:?}/test.txt"
az storage blob upload --account-name "$ACCOUNT" --container-name "${TARGET:?}" \
  --name test.txt --auth-mode login --file "$SEED_DIR/test.txt" \
  --overwrite false --no-progress --output none
rm -f "${SEED_DIR:?}/test.txt"
rmdir "$SEED_DIR"
```

Return to [the positive control](#a-positive-control) and verify existence independently.

## 5. Test listing and writing

Back in the operator session, list the test name in each container. A successful empty result is a successful list operation. Only an authorization error demonstrates a denied list.

```bash
az storage blob list --account-name "$ACCOUNT" --container-name allowed \
  --auth-mode login --prefix "$ALLOWED_BLOB" --query '[].name' -o tsv
az storage blob list --account-name "$ACCOUNT" --container-name restricted \
  --auth-mode login --prefix "$RESTRICTED_BLOB" --query '[].name' -o tsv
```

Upload the same data under a fresh name. This keeps the read fixture unchanged and avoids confusing a filename collision with a denial. Expect the first upload to succeed and the second to report insufficient permissions. If the second succeeds, record the unexpected access and the name for cleanup.

```bash
PROBE="write-${RUN_DIR##*/}.txt"
az storage blob upload --account-name "$ACCOUNT" --container-name allowed \
  --name "$PROBE" --file "${RUN_DIR:?}/expected.txt" --auth-mode login \
  --overwrite false --no-progress --output none
az storage blob upload --account-name "$ACCOUNT" --container-name restricted \
  --name "$PROBE" --file "$RUN_DIR/expected.txt" --auth-mode login \
  --overwrite false --no-progress --output none
```

## 6. Clean up

### Keep the lab for later exercises

If you are moving on to Lab 2, keep both test.txt blobs. Only after a successful `allowed` probe upload in section 5, delete that single probe. If the restricted upload unexpectedly succeeded, have an authorized operator remove only that same newly created probe from `restricted`. Preserve pre-existing files. Retain the synthetic read fixtures for Lab 2 only if intended.

```bash
az storage blob delete --account-name "$ACCOUNT" --container-name allowed \
  --name "${PROBE:?}" --auth-mode login --output none
az storage blob exists --account-name "$ACCOUNT" --container-name allowed \
  --name "$PROBE" --auth-mode login --query exists -o tsv
```

Expect `false` for the removed probe. To remove a fixture you created, use the same delete and existence check in the authorized creator’s session with the exact container and fixture name. Never delete an existing verifier’s blob as part of a read check.

After saving the sanitized results, remove only this run’s local test files. The `:?` expression stops expansion when the directory variable is empty. The final command removes the directory only if empty.

```bash
rm -f "${RUN_DIR:?}/expected.txt" "$RUN_DIR/allowed.txt" \
  "$RUN_DIR/restricted.txt" "$RUN_DIR/restricted-rest.txt"
rmdir "$RUN_DIR"
```

### Revoke the temporary grant

Only for the optional verifier exercise. Finish the before-and-after checks and any cleanup that needs the verifier first. In Terminal 1, confirm `verifier.tf` contains only the temporary variable and role assignment shown above. Rename it locally so Terraform stops loading it. The saved state still tracks the assignment.

```bash
mv -i verifier.tf verifier.tf.disabled
terraform plan -out=revoke-verifier.tfplan
```

Expect **0 to add, 0 to change, 1 to destroy**, exclusively `azurerm_role_assignment.verifier_restricted`. If anything else changes, stop, restore the filename and discard the unused plan. Never run a full destroy to remove one grant.

Apply only the reviewed revocation. The original operator grant, both containers and the test data should remain intact.

```bash
terraform apply revoke-verifier.tfplan && rm -f revoke-verifier.tfplan
terraform state list
terraform plan
```

Verify the temporary assignment is absent from state and the new plan shows no changes. In the portal, open the `restricted` container and use **Access control (IAM) → Check access** for the verifier. Review both direct and inherited assignments. Removing the only applicable grant is enough to revoke access. An explicit deny is unnecessary.

In Terminal 2, verify the signed-in account and repeat the same properties check from section 4B using the same account, container and blob name. Record the UTC time of each attempt so you can measure any delay.

```bash
az ad signed-in-user show --query displayName -o tsv
date -u '+%Y-%m-%dT%H:%M:%SZ'
az storage blob show --account-name "${ACCOUNT:?}" --container-name restricted \
  --name "${RESTRICTED_BLOB:?}" --auth-mode login \
  --query '{name:name,bytes:properties.contentLength,etag:properties.etag}' -o json
```

Expect an authorization error for the same identity that could previously read the properties. A failed sign-in or missing file is inconclusive. If the first request still succeeds, keep the session unchanged and retry after allowing up to ten minutes for [RBAC propagation](https://learn.microsoft.com/en-us/azure/storage/blobs/assign-azure-role-data-access). If access persists, check group memberships and inherited roles before making further changes.

For additional coverage, repeat the verifier’s list checks on both containers and the operator’s positive control on `allowed` in a fresh temporary directory. Expect both verifier lists to be denied and the operator’s download to succeed. Remove the local `verifier.tf.disabled` and any remaining verifier plan files once verified. Keep them out of Git. The verifier’s Entra account remains in the directory.

### Remove the entire lab

**Destructive. Skip this path if continuing to Lab 2.** Deleting the resource group can remove all contents, including blobs and resources created outside Terraform. Confirm the operator, subscription, original state and group ownership. Inspect the group inventory, separately account for any data to retain, and review the destroy plan.

```bash
az account show --query '{subscription:name,user:user.name}' -o table
az resource list --resource-group "$RG" --subscription "$ARM_SUBSCRIPTION_ID" \
  --query '[].{name:name,type:type}' -o table
terraform state list
terraform plan -destroy -out=lab1-destroy.tfplan
```

For the unchanged Lab 1 deployment, expect **0 to add, 0 to change, 5 to destroy**. Stop if there are unfamiliar resources, a different assignment or an incorrect subscription. The group inventory omits individual blobs. Applying the saved plan deletes the resources without prompting again.

```bash
terraform apply lab1-destroy.tfplan && rm -f lab1-destroy.tfplan
```

Verify independently in Azure and Terraform. Expect `false` and no managed lab resources. If a command fails, retain state and inspect the error before retrying. A subscription budget and provider registrations are outside this configuration. Review Cost Management after usage posts.

```bash
az group exists --name "$RG" --subscription "$ARM_SUBSCRIPTION_ID"
terraform state list
```

## 7. Continue to Lab 2

Keep both test files, remove the temporary verifier grant and confirm that only the five Lab 1 resources remain in state. Keep your original directory, operator and subscription. Check for edits with `git status --short` and resolve any unexpected changes before switching.

```bash
git switch main
git status --short --branch
terraform state list
```

Open [the Lab 2 guide on main](https://github.com/abarnes285/azure-identity-labs/blob/main/docs/lab-2.md) before applying anything. Start without the Reader assignment so you can observe the initial pair of denied reads.

## References

- [Microsoft Entra Security Defaults](https://learn.microsoft.com/en-us/entra/fundamentals/security-defaults) · [Azure CLI interactive sign-in](https://learn.microsoft.com/en-us/cli/azure/authenticate-azure-cli-interactively) · [Remove a Terraform resource](https://developer.hashicorp.com/terraform/language/resources/destroy)
- [Microsoft Learn — Entra authentication for blob commands](https://learn.microsoft.com/en-us/azure/storage/blobs/authorize-data-operations-cli) · [Role scope and propagation](https://learn.microsoft.com/en-us/azure/storage/blobs/assign-azure-role-data-access)
- [Azure CLI blob commands](https://learn.microsoft.com/en-us/cli/azure/storage/blob) · [Get Blob request](https://learn.microsoft.com/en-us/rest/api/storageservices/get-blob) · [403 troubleshooting](https://learn.microsoft.com/en-us/troubleshoot/azure/azure-storage/blobs/authentication/storage-troubleshoot-403-errors) · [Blob error codes](https://learn.microsoft.com/en-us/rest/api/storageservices/blob-service-error-codes)
- [HashiCorp — Plans](https://developer.hashicorp.com/terraform/cli/commands/plan) · [Applying saved plans](https://developer.hashicorp.com/terraform/cli/commands/apply) · [Protecting state](https://developer.hashicorp.com/terraform/language/manage-sensitive-data)
