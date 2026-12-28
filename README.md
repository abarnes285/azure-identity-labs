# Azure identity labs

I removed an Azure Function’s access to a file, confirmed the role assignment was gone, and ran the same request again. The function could still read the file.

I built these two labs to see how Azure Storage evaluates access for a person and for an application. Both use the same storage account, two private containers and a file named `test.txt` in each. Terraform manages the infrastructure and role assignments. The tests check what each identity can actually do.

[Lab 1 guide](docs/lab-1.md) · [Lab 2 guide](docs/lab-2.md) · [PowerShell function](app/TestBlobAccess/run.ps1) · [Offline tests](tests/Test-BlobFunction.ps1)

## Lab 1 · Microsoft Entra user

My subscription Owner role let me manage the storage account. When I signed in through Azure CLI and tried to upload a file, I still needed permission to write blob data. I assigned [Storage Blob Data Contributor](rbac.tf) on `allowed` only.

### Observed results

| Operation with my Entra account | `allowed` | `restricted` |
| --- | --- | --- |
| List blobs | Succeeded | Denied |
| Upload a new file | Succeeded | Denied |
| Download `test.txt` | Matched the expected text | 403 · `AuthorizationPermissionMismatch` |

I used a second account in a separate terminal to [verify that the restricted file existed](docs/lab-1.md#b-verifier-checks-the-restricted-blob). It was 23 bytes with the same ETag immediately before and after my denied download. That ruled out a missing file.

After I removed the second account’s temporary role, its first request for the file’s properties still succeeded. A later request returned a permissions error.

## Lab 2 · Azure Function with a managed identity

I ran the same read test from a PowerShell Azure Function. Its system-assigned managed identity had [Storage Blob Data Reader](function-rbac.tf) on one container during the grant. A [separate identity](identity.tf) handled deployment and host storage.

| What I changed | `allowed/test.txt` | `restricted/test.txt` |
| --- | ---: | ---: |
| Started with no data role | 403 | 403 |
| Granted Reader on `allowed` | 200 | 403 |
| First check after removing Reader | 200 | 403 |
| Retested later without changing permissions | 403 | 403 |
| Restored Reader on `allowed` | 200 | 403 |

These are the **Blob Storage responses**. The function itself returned HTTP 200 and acquired a token in every phase, including when both reads failed.

[The Activity Log](docs/lab-2.md#investigate-a-read-that-still-succeeds) showed exactly when Azure removed the role. I hadn’t timestamped each read, so I couldn’t tell how long the function retained access. The delay was consistent with [RBAC propagation](https://learn.microsoft.com/en-us/azure/storage/common/storage-auth-aad-rbac-portal). The [test command](docs/lab-2.md#3-test-both-blobs) now records UTC on every run.

## Run the labs

Use a dedicated Azure sandbox. Resources can incur charges. Both labs share local Terraform state, and a full teardown on `main` affects both labs.

1. Start at the [Lab 1 tag, version 1.1](https://github.com/abarnes285/azure-identity-labs/tree/lab-1.1). Follow the [setup and access tests](docs/lab-1.md#1-identify-the-operator) with synthetic data.
2. Keep the two test files and [switch to main](docs/lab-1.md#7-continue-to-lab-2) in the same directory. Follow [Lab 2](docs/lab-2.md#2-deploy-from-lab-1) to establish the baseline before granting Reader.
3. [Revoke and restore the grant](docs/lab-2.md#4-change-only-the-reader-assignment). Confirm both reads after each change and review [cleanup scope](docs/lab-2.md#5-verify-restoration).

> [!WARNING]
> Do not apply the Lab 1 tag after deploying Lab 2. Terraform would propose removing the Function App and its supporting resources.

## Check the code without deploying

The tables above reflect the original Azure runs. This version uses a Terraform [app setting](function-app.tf) called `LAB_DATA_STORAGE_ACCOUNT` so the function targets the reader’s own data account. The offline tests simulate identity and storage responses. The [validation workflow](https://github.com/abarnes285/azure-identity-labs/actions/workflows/validate.yml) checks both Terraform configurations and runs the PowerShell tests without signing in to Azure.

```sh
terraform fmt -check -recursive
terraform init -backend=false -lockfile=readonly
terraform validate
pwsh -NoProfile -File tests/Test-BlobFunction.ps1
```
