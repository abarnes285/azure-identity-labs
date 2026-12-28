#requires -Version 7.0
param([string]$ScriptPath = "$PSScriptRoot/../app/TestBlobAccess/run.ps1")

$ErrorActionPreference = 'Stop'
$ScriptPath = (Resolve-Path -LiteralPath $ScriptPath).Path

# Stand in for the Azure Functions worker and both outbound HTTP commands.
class HttpResponseContext {
    [int]$StatusCode
    [object]$Body
}

function Push-OutputBinding {
    param($Name, $Value)
    if ($Name -ne 'Response') { throw 'Unexpected output binding' }
    $Value
}

function Invoke-RestMethod {
    param($Uri, $Headers, $Method)
    $calls.Tokens++
    if ($FailToken) { throw 'Simulated managed identity failure' }
    @{ access_token = 'offline-token' }
}

function Invoke-WebRequest {
    param($Uri, $Method, $Headers, $MaximumRedirection, [switch]$SkipHttpErrorCheck)
    $calls.Reads += $Uri
    if ($Method -ne 'Get' -or $Headers.Authorization -ne 'Bearer offline-token') {
        throw 'Unexpected blob request'
    }
    if ($AllowRead -and $Uri.EndsWith('/allowed/test.txt')) {
        return @{ StatusCode = 200; Headers = @{} }
    }
    @{ StatusCode = 403; Headers = @{ 'x-ms-error-code' = 'AuthorizationPermissionMismatch' } }
}

function Test-Case {
    param($Name, $Account, $ExpectedHttp, [switch]$FailToken, [switch]$AllowRead)
    $env:LAB_DATA_STORAGE_ACCOUNT = $Account
    $calls = @{ Tokens = 0; Reads = @() }
    $response = & $ScriptPath
    $body = $response.Body
    if ($response.StatusCode -ne $ExpectedHttp) { throw "$Name - unexpected function status" }
    if (($body | ConvertTo-Json -Depth 8) -match 'offline-token') { throw "$Name - token in response" }

    if ($ExpectedHttp -eq 500) {
        if ($body.ErrorCode -ne 'InvalidDataAccount' -or $calls.Tokens -or $calls.Reads.Count) {
            throw "$Name - invalid account must fail before any HTTP request"
        }
    } elseif ($FailToken) {
        if ($body.TokenAcquired -ne $false -or $calls.Tokens -ne 1 -or $calls.Reads.Count) {
            throw "$Name - token failure must prevent blob reads"
        }
    } else {
        if ($body.TokenAcquired -ne $true -or $calls.Tokens -ne 1 -or
            $calls.Reads.Count -ne 2 -or $body.Results.Count -ne 2) { throw "$Name - incomplete checks" }
        foreach ($container in 'allowed', 'restricted') {
            $url = "https://$Account.blob.core.windows.net/$container/test.txt"
            $row = $body.Results | Where-Object Container -eq $container
            $expected = if ($AllowRead -and $container -eq 'allowed') { 200 } else { 403 }
            if ($url -cnotin $calls.Reads -or $row.StatusCode -ne $expected -or
                ($expected -eq 403 -and $row.ErrorCode -ne 'AuthorizationPermissionMismatch')) {
                throw "$Name - unexpected request or result for $container"
            }
        }
    }
    Write-Output "PASS - $Name"
}

$previousAccount = $env:LAB_DATA_STORAGE_ACCOUNT
try {
    Test-Case 'Missing account' $null 500
    Test-Case 'Invalid account' 'bad.account' 500
    Test-Case 'Token failure' 'offlinefixture' 503 -FailToken
    Test-Case 'Both reads denied' 'offlinefixture' 200
    Test-Case 'Only allowed succeeds' 'otherfixture' 200 -AllowRead
} finally {
    $env:LAB_DATA_STORAGE_ACCOUNT = $previousAccount
}
