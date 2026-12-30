# Azure identity labs

I removed an Azure Function’s access to a file, confirmed the role assignment was gone, and ran the same request again. The function could still read the file.

I built these labs to see how Azure Storage evaluates access for a person and for an application. I used two private containers with a synthetic `test.txt` in each. Terraform manages the infrastructure and role assignments. In Lab 3 I compared the application's responses with Azure's record of each read.

[Lab 1 guide](docs/lab-1.md) · [Lab 2 guide](docs/lab-2.md) · [Lab 3 guide](docs/lab-3.md) · [PowerShell function](app/TestBlobAccess/run.ps1) · [Offline tests](tests/)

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

## Lab 3 · Measuring access after a role change

This time I logged both sides of the test. The first Storage denial came **76 seconds** after the role deletion. Four seconds later, Storage logged a successful read. The authorization details named the exact assignment I had removed.

| Seconds after deletion | Response on the allowed blob | Storage decision |
| ---: | ---: | --- |
| 76.15 | 403 | No applicable policy |
| 80.33 | 200 | Removed Reader assignment granted access |
| 81.37 | 403 | No applicable policy |

I counted 16 successful reads in the Storage logs between deletion and restoration. The [PowerShell monitor](scripts/Watch-BlobAccess.ps1) recorded 14 in that same interval. [Lab 3](docs/lab-3.md) explains how I checked the difference, what the timestamps can establish and how I verified recovery. The [KQL queries](queries/) let you repeat the investigation with your own data.

## Run the labs

Use a dedicated Azure sandbox. Resources can incur charges. All three labs share local Terraform state. Monitoring is off by default. A full teardown affects every deployed lab in that state.

1. Start at the [Lab 1 tag, version 1.1](https://github.com/abarnes285/azure-identity-labs/tree/lab-1.1). Follow the [setup and access tests](docs/lab-1.md#1-identify-the-operator) with synthetic data.
2. Keep the two test files and [switch to main](docs/lab-1.md#7-continue-to-lab-2) in the same directory. Follow [Lab 2](docs/lab-2.md#2-deploy-from-lab-1) to establish the baseline before granting Reader.
3. [Revoke and restore the grant](docs/lab-2.md#4-change-only-the-reader-assignment). Confirm both reads after each change and review [cleanup scope](docs/lab-2.md#5-verify-restoration).
4. With Lab 2 restored, follow [Lab 3](docs/lab-3.md) to enable read logging, monitor both blobs and compare the results with the Activity Log.

> [!WARNING]
> Use the earlier tags for reference after deploying later labs. Applying an older configuration to newer state can remove the Function App, its dependencies or the monitoring workspace.

## Check the code without deploying

The tables above reflect the original Azure runs. This version uses a Terraform [app setting](function-app.tf) called `LAB_DATA_STORAGE_ACCOUNT` so the function targets the reader’s own data account. The offline tests simulate the identity, Storage and monitor responses. The [validation workflow](https://github.com/abarnes285/azure-identity-labs/actions/workflows/validate.yml) checks the Lab 1.1 tag and the current Terraform configuration and runs both PowerShell test suites without signing in to Azure.

```sh
terraform fmt -check -recursive
terraform init -backend=false -lockfile=readonly
terraform validate
pwsh -NoProfile -File tests/Test-BlobFunction.ps1
pwsh -NoProfile -File tests/Test-BlobMonitor.ps1
```
