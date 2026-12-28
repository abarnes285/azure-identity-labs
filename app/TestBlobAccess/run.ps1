using namespace System.Net

param($Request, $TriggerMetadata)

$ErrorActionPreference = "Stop"

# Validate the configured account before contacting either endpoint.
$storageAccount = $env:LAB_DATA_STORAGE_ACCOUNT
if ([string]::IsNullOrWhiteSpace($storageAccount) -or $storageAccount -cnotmatch '\A[a-z0-9]{3,24}\z') {
    Push-OutputBinding -Name Response -Value ([HttpResponseContext]@{
        StatusCode = 500
        Body = @{
            ErrorCode = "InvalidDataAccount"
            TokenAcquired = $false
        }
    })
    return
}

# Authenticate using the system-assigned managed identity
try {
    $resource = "https://storage.azure.com/"

    $tokenUri = $env:IDENTITY_ENDPOINT +
        "?resource=$resource&api-version=2019-08-01"

    $tokenResponse = Invoke-RestMethod `
        -Uri $tokenUri `
        -Headers @{
            "X-IDENTITY-HEADER" = $env:IDENTITY_HEADER
        } `
        -Method Get

    if (-not $tokenResponse.access_token) {
        throw "No access token received"
    }
}
catch {
    Push-OutputBinding -Name Response -Value ([HttpResponseContext]@{
        StatusCode = 503
        Body = @{
            TokenAcquired = $false
        }
    })

    return
}

$containers = @("allowed", "restricted")

# Test authorization against each container
$results = foreach ($container in $containers) {

    $blobUri = "https://$storageAccount.blob.core.windows.net/$container/test.txt"

    $headers = @{
        Authorization  = "Bearer $($tokenResponse.access_token)"
        "x-ms-version" = "2023-11-03"
        "x-ms-date"    = [DateTime]::UtcNow.ToString("R")
    }

    try {
        $response = Invoke-WebRequest `
            -Uri $blobUri `
            -Method Get `
            -Headers $headers `
            -MaximumRedirection 0 `
            -SkipHttpErrorCheck

        @{
            Container = $container
            StatusCode = [int]$response.StatusCode
            ErrorCode = ($response.Headers["x-ms-error-code"] -join ",")
        }
    }
    catch {
        @{
            Container = $container
            StatusCode = $null
            ErrorCode = "RequestFailed"
        }
    }
}

# Return sanitized test results
Push-OutputBinding -Name Response -Value ([HttpResponseContext]@{
    StatusCode = 200
    Body = @{
        TokenAcquired = $true
        Results = $results
    }
})
