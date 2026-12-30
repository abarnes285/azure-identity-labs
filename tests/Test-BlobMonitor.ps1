#requires -Version 7.4
# All Azure CLI and HTTP calls are simulated in this script's scope.
$ErrorActionPreference = 'Stop'
$monitor = Join-Path $PSScriptRoot '../scripts/Watch-BlobAccess.ps1'
$fixture = @{
    SubscriptionName = 'Offline fixture'
    ResourceGroup    = 'rg-offline'
    FunctionApp      = 'offline-app'
}
$fakeKey = 'offline-' + [guid]::NewGuid().ToString('N')
$fakeHost = 'offline-app-sample.region-01.azurewebsites.net'

function az {
    $global:LASTEXITCODE = 0
    $command = $args -join ' '
    if ($command -like 'account show *') {
        return '{"name":"Offline fixture","state":"Enabled","id":"offline-subscription"}'
    }
    if ($command -like 'functionapp show *') {
        if ($Scenario -eq 'Bad host') { return "$fakeHost.example.invalid" }
        return $fakeHost
    }
    if ($command -like 'functionapp function keys list *') {
        $calls.Keys++
        if ($Scenario -eq 'Missing key') { return '' }
        if ($command -notlike '*--function-name TestBlobAccess --query default *') { throw 'Unexpected key request' }
        return $fakeKey
    }
    throw 'Unexpected Azure CLI command'
}

function Start-Sleep { param($Milliseconds) }

function Join-Path {
    param($Path, $ChildPath)
    # Redirect the evidence directory to an isolated location for this run.
    if ($Path -eq $HOME -and $ChildPath -eq 'AzureLabEvidence') { return $tempDir.FullName }
    Microsoft.PowerShell.Management\Join-Path -Path $Path -ChildPath $ChildPath
}

function Invoke-RestMethod {
    param(
        $Uri, $Headers, $Method, $MaximumRedirection, $SkipHttpErrorCheck,
        $ConnectionTimeoutSeconds, $OperationTimeoutSeconds, $StatusCodeVariable, $ErrorAction
    )
    if ($Uri -cne "https://$fakeHost/api/TestBlobAccess" -or $Method -ne 'Get' -or
        $Headers['x-functions-key'] -cne $fakeKey -or $MaximumRedirection -ne 0) {
        throw 'Unexpected request'
    }
    $next = $Sequence[$calls.Reads++]
    $http = switch ($next) {
        'BadKey' { 401 }
        'Blocked' { 403 }
        'NoToken' { 503 }
        default { 200 }
    }
    Set-Variable -Name $StatusCodeVariable -Value $http -Scope 1
    if ($next -eq 'Timeout') { throw "Simulated transport failure ($fakeKey)" }
    if ($http -ne 200) { return @{ TokenAcquired = $false } }
    $rows = @(
        @{ Container = 'allowed'; StatusCode = 200; ErrorCode = '' },
        @{ Container = 'restricted'; StatusCode = 403; ErrorCode = 'AuthorizationPermissionMismatch' }
    )
    switch ($next) {
        'Denied' { $rows[0].StatusCode = 403; $rows[0].ErrorCode = 'AuthorizationPermissionMismatch' }
        'WrongError' { $rows[0].StatusCode = 403; $rows[0].ErrorCode = 'AuthenticationFailed' }
        'UnexpectedRead' { $rows[1].StatusCode = 200; $rows[1].ErrorCode = '' }
        'Partial' { $rows = @($rows[0]) }
        'Readable' {}
        default { throw 'Unexpected test sample' }
    }
    @{ TokenAcquired = $true; Results = $rows }
}

function Test-Monitor {
    param(
        [string]$Scenario, [string[]]$Sequence = @(), [int]$ExpectedExit = 1,
        [int]$ExpectedKeys = 1, [switch]$VerifyOnly, [string]$ExpectedMessage
    )
    $calls = @{ Reads = 0; Keys = 0 }
    $env:ARM_SUBSCRIPTION_ID = if ($Scenario -eq 'Wrong subscription') { 'other' } else { 'offline-subscription' }
    $output = (& $monitor @fixture -VerifyOnly:$VerifyOnly *>&1 | Out-String)
    if ($output.Contains($fakeKey)) { throw "$Scenario - exposed key" }
    if ($LASTEXITCODE -ne $ExpectedExit -or $calls.Reads -ne $Sequence.Count -or $calls.Keys -ne $ExpectedKeys) {
        throw "$Scenario - unexpected exit code or request count"
    }
    if ($ExpectedMessage -and !$output.Contains($ExpectedMessage)) { throw "$Scenario - missing expected message" }
    if ($ExpectedExit -ne 0 -and $output -match 'TWO DENIALS OBSERVED|ACCESS VERIFIED') { throw "$Scenario - false success" }
    if ($calls.Reads) {
        $path = ($output -split 'CSV  ')[-1].Trim()
        if ([IO.Path]::GetDirectoryName($path) -ne $tempDir.FullName) { throw "$Scenario - unexpected CSV path" }
        $csv = @(Import-Csv -LiteralPath $path)
        if ($csv.Count -ne $calls.Reads -or (Get-Content -Raw -LiteralPath $path).Contains($fakeKey)) {
            throw "$Scenario - incomplete or unsafe CSV"
        }
        if ($Scenario -eq 'Full cycle' -and (($csv.Stage -join ',') -ne 'Baseline,Baseline,Revoke,Revoke,Revoke,Restore,Restore' -or
            $output -notmatch 'TWO DENIALS OBSERVED' -or $output -notmatch 'ACCESS VERIFIED')) {
            throw 'Unexpected phase transitions'
        }
        if ($VerifyOnly -and ($csv.Stage -ne 'Verify')) { throw 'Unexpected change prompt during verification' }
    }
    Write-Output "PASS - $Scenario"
}

$previousSubscription = $env:ARM_SUBSCRIPTION_ID
$tempDir = [IO.Directory]::CreateTempSubdirectory('blob-monitor-')
try {
    Test-Monitor 'Full cycle' Readable,Readable,Readable,Denied,Denied,Readable,Readable -ExpectedExit 0
    Test-Monitor 'Only verify recovery' Denied,Denied,Readable,Readable -VerifyOnly -ExpectedExit 0 -ExpectedMessage 'ACCESS VERIFIED'
    Test-Monitor 'Timeout resets denial streak' Readable,Readable,Denied,Timeout,Denied,Denied,Denied,Readable,Readable -ExpectedExit 0 -ExpectedMessage '(sample 5)'
    Test-Monitor 'Unsuccessful baseline' Denied -ExpectedMessage 'Baseline failed'
    Test-Monitor 'Restricted read' Readable,Readable,UnexpectedRead -ExpectedMessage 'Unexpected read of restricted'
    Test-Monitor 'Unauthorized invocation' Readable,Readable,BadKey -ExpectedMessage 'Function HTTP 401'
    Test-Monitor 'Blocked invocation' Readable,Readable,Blocked -ExpectedMessage 'Function HTTP 403'
    Test-Monitor 'Token failure' NoToken
    Test-Monitor 'Different blob error' Readable,Readable,WrongError,WrongError,WrongError
    Test-Monitor 'Timeout' Readable,Readable,Timeout,Timeout,Timeout
    Test-Monitor 'Incomplete results' Partial
    Test-Monitor 'Bad host' -ExpectedKeys 0
    Test-Monitor 'Wrong subscription' -ExpectedKeys 0
    Test-Monitor 'Missing key'
} finally {
    $env:ARM_SUBSCRIPTION_ID = $previousSubscription
    $tempDir.Delete($true)
}
