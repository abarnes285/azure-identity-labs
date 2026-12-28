# Azure identity labs

## Lab 1 · Testing blob access with a Microsoft Entra user

I used Terraform to create two private containers in the same storage account. My account could manage the storage account as a subscription Owner, but my first attempt to upload a file using my Entra sign-in failed.

I assigned myself **Storage Blob Data Contributor** on `allowed` and tried the same operations on both containers.

## Observed results

| Operation | `allowed` | `restricted` |
| --- | --- | --- |
| List blobs | Succeeded | Denied |
| Upload a test file | Succeeded | Denied |
| Download `test.txt` | Matched the expected content | HTTP 403 · `AuthorizationPermissionMismatch` |

I used a second account to check `restricted/test.txt` before and after my denied download. The file was 23 bytes and the ETag matched both times. That gave me a way to rule out a missing file.

When I removed the second account’s temporary role assignment, the first request for the file’s properties still worked. A later request failed with a permissions error.

**[Reproduce Lab 1](docs/lab-1.md)** · [Inspect the role assignment](rbac.tf) · [Clean up](docs/lab-1.md#6-clean-up)

This tag contains Lab 1 only. To continue with the same Terraform state, [switch to the main branch](docs/lab-1.md#7-continue-to-lab-2) after the verifier test. If you have already deployed Lab 2, stay on `main`.
