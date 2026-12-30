#requires -Version 7.4
<#
.SYNOPSIS
Watch the Azure identity lab's TestBlobAccess function through a manual RBAC change.
.DESCRIPTION
Run with pwsh -NoProfile using the active Azure CLI subscription. The operator
must be able to read the Function App and retrieve its function-specific key.
The function reads two synthetic blobs. No Terraform or RBAC writes occur here.
The normal cycle is baseline, revocation, restoration. Change access separately,
only after reviewing the Terraform plan. If interrupted, restore the role first
and use -VerifyOnly to check recovery. Each phase has its own time limit.
The CSV contains client UTC request intervals. For service timestamps correlate
the role deletion in Activity Log with GetBlob events in StorageBlobLogs.
The Stage column tracks the operator prompts. It can change before the role does.
Two consecutive denials apply only to those requests. Check later reads as well.
.OUTPUTS
The script writes a CSV in ~/AzureLabEvidence, separate from the working tree.
It exits 0 after two consecutive samples with allowed 200 and restricted 403
during restoration or verification. An aborted or timed-out run exits 1.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$SubscriptionName,
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9._()-]+$')][string]$ResourceGroup,
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9-]+$')][string]$FunctionApp,
    [ValidateRange(2,60)][int]$IntervalSeconds = 5,
    [ValidateRange(1,60)][int]$PhaseMinutes = 15,
    [switch]$VerifyOnly
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$VerbosePreference = 'SilentlyContinue'
$DebugPreference = 'SilentlyContinue'
$request = $null
$key = $null
$exitCode = 1
$stage = if ($VerifyOnly) { 'Verify' } else { 'Baseline' }
$failure = 'Check Azure CLI and the active lab subscription.'
$logPath = $null

function Get-BlobOutcome([object]$Row) {
    # Accept only an actual successful read or the expected permission error.
    if ($null -eq $Row.StatusCode) { return 'NoStatus' }
    if ([string]$Row.StatusCode -eq '200') { return '200' }
    if ([string]$Row.StatusCode -eq '403' -and $Row.ErrorCode -ceq 'AuthorizationPermissionMismatch') {
        return '403'
    }
    if ([string]$Row.StatusCode -match '^[1-5][0-9]{2}$') { return "Other-$($Row.StatusCode)" }
    return 'InvalidStatus'
}

try {
    $account = az account show --query '{name:name,id:id,state:state}' -o json --only-show-errors | ConvertFrom-Json
    if ($LASTEXITCODE -ne 0 -or !$account.id -or $account.name -ne $SubscriptionName -or $account.state -ne 'Enabled') {
        throw 'Wrong or unavailable subscription'
    }
    if ($env:ARM_SUBSCRIPTION_ID -and $env:ARM_SUBSCRIPTION_ID -ne $account.id) {
        $failure = 'The active CLI subscription differs from ARM_SUBSCRIPTION_ID. Check the target before proceeding.'
        throw 'Target mismatch'
    }
    $target = @('--name',$FunctionApp,'--resource-group',$ResourceGroup,'--subscription',$account.id)
    $failure = 'Cannot verify the requested Function App hostname. No key sent.'
    $domain = az functionapp show @target --query 'properties.defaultHostName || defaultHostName' -o tsv --only-show-errors
    $hostPattern = '^' + [regex]::Escape($FunctionApp) + '(-[a-z0-9-]+)?(\.[a-z0-9-]+)*\.azurewebsites\.net$'
    if ($LASTEXITCODE -ne 0 -or $domain -isnot [string] -or $domain -notmatch $hostPattern) { throw 'Bad host' }

    $failure = 'Could not retrieve the default TestBlobAccess function key. Check access locally. Do not paste key values.'
    $key = az functionapp function keys list @target --function-name TestBlobAccess --query default -o tsv --only-show-errors 2>$null
    if ($LASTEXITCODE -ne 0 -or $key -isnot [string] -or [string]::IsNullOrWhiteSpace($key)) { throw 'Key unavailable' }
    $request = @{
        Uri = "https://$domain/api/TestBlobAccess"
        Method = 'Get'
        Headers = @{ 'x-functions-key' = $key }
        MaximumRedirection = 0
        SkipHttpErrorCheck = $true
        ConnectionTimeoutSeconds = 30
        OperationTimeoutSeconds = 60
        ErrorAction = 'Stop'
    }
    $key = $null
    $failure = 'Cannot create the local evidence directory.'
    $dir = Join-Path $HOME 'AzureLabEvidence'
    [void][IO.Directory]::CreateDirectory($dir)
    $stamp = [DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss-fff')
    $logPath = Join-Path $dir "BlobAccess-$stamp-$([guid]::NewGuid().ToString('N').Substring(0,6)).csv"
    Write-Host "Evidence file  $logPath"
    Write-Host 'In the blob columns, 403 means AuthorizationPermissionMismatch. HTTP is the Function response.'
    Write-Host 'UTC start                       Stage      HTTP  Token  Allowed  Restricted'
    $streak = 0
    $faults = 0
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $firstCandidate = $null
    $lastSuccess = $null
    $sample = 0
    while ($true) {
        $failure = "Timed out in $stage. Check the CSV and the actual role assignment."
        if ($clock.Elapsed.TotalMinutes -ge $PhaseMinutes) { throw 'Timeout' }
        $startTick = $clock.Elapsed.TotalMilliseconds
        $start = [DateTime]::UtcNow
        $sample++
        $http = 0
        $tokenOK = $false
        $allowed = $restricted = '-'
        $kind = 'TransportError'
        $body = $null
        try {
            $body = Invoke-RestMethod @request -StatusCodeVariable http
            $kind = 'FunctionError'
        } catch {
            # Never print request objects, raw HTTP responses or exception text.
            $http = 0
        }
        $end = [DateTime]::UtcNow
        $failure = 'Unexpected function response. Verify TestBlobAccess before continuing.'
        if ($http -in 401,403) { $kind = 'FunctionAccessDenied' }
        if ($http -eq 200) {
            $tokenOK = $body.TokenAcquired -is [bool] -and $body.TokenAcquired
            $rows = @($body.Results)
            $a = @($rows | Where-Object { $_.Container -ceq 'allowed' })
            $r = @($rows | Where-Object { $_.Container -ceq 'restricted' })
            $kind = if ($body.TokenAcquired -is [bool] -and !$tokenOK) { 'TokenFailure' } else { 'InvalidResponse' }
            if ($tokenOK -and $rows.Count -eq 2 -and $a.Count -eq 1 -and $r.Count -eq 1) {
                $allowed = Get-BlobOutcome $a[0]
                $restricted = Get-BlobOutcome $r[0]
                $kind = 'UnexpectedBlobResult'
                if ($restricted -eq '403' -and $allowed -eq '200') { $kind = 'Readable' }
                if ($restricted -eq '403' -and $allowed -eq '403') { $kind = 'Denied' }
                if ($restricted -eq '200') { $kind = 'RestrictedReadable' }
            }
        }
        $entry = [pscustomobject][ordered]@{
            Sample = $sample
            StartUTC = $start.ToString('o')
            EndUTC = $end.ToString('o')
            Stage = $stage
            FunctionHTTP = [int]$http
            TokenAcquired = $tokenOK
            Allowed = $allowed
            Restricted = $restricted
            Result = $kind
        }
        $failure = 'Could not write the evidence CSV. Check disk space and directory permissions.'
        $entry | Export-Csv -LiteralPath $logPath -Append -Encoding utf8
        Write-Host ('{0}  {1,-9}  {2,-4}  {3,-5}  {4,-7}  {5}' -f $entry.StartUTC,$stage,$http,$tokenOK,$allowed,$restricted)

        if ($kind -eq 'RestrictedReadable') {
            $failure = 'Unexpected read of restricted. Stop the experiment and inspect the effective permissions.'
            throw 'Control failure'
        }
        if ($kind -notin 'Readable','Denied') {
            $streak = 0
            $faults++
            $failure = "Invalid sample ($kind). Check the Function and its identity before interpreting Blob access."
            if ($kind -eq 'FunctionAccessDenied') {
                $failure = "Function HTTP $http. Check the endpoint and function key. Blob access is unknown."
            }
            if ($stage -eq 'Baseline' -or $faults -ge 3 -or $http -in 401,403) { throw 'Invalid sample' }
        } else {
            $faults = 0
            if ($stage -eq 'Baseline' -and $kind -ne 'Readable') {
                $failure = 'Baseline failed. Expected allowed 200 and restricted 403. Do not revoke access.'
                throw 'Bad baseline'
            }
            if ($stage -in 'Baseline','Revoke' -and $kind -eq 'Readable') { $lastSuccess = $entry }
            $expected = if ($stage -eq 'Revoke') { 'Denied' } else { 'Readable' }
            if ($kind -eq $expected) {
                if ($streak -eq 0) { $firstCandidate = $entry }
                $streak++
            } else { $streak = 0 }
            if ($streak -ge 2) {
                if ($stage -eq 'Baseline') {
                    Write-Host 'BASELINE READY | Two 200/403 samples. Review the single Reader removal in the Terraform terminal.'
                    $stage = 'Revoke'
                } elseif ($stage -eq 'Revoke') {
                    Write-Host "TWO DENIALS OBSERVED | Last success sample $($lastSuccess.Sample) at $($lastSuccess.StartUTC)"
                    Write-Host "First of two denials at $($firstCandidate.StartUTC) (sample $($firstCandidate.Sample))."
                    Write-Host 'Confirm the removal in the Terraform terminal, then restore the same Reader assignment.'
                    $stage = 'Restore'
                } else {
                    Write-Host "ACCESS VERIFIED | Two 200/403 samples starting at $($firstCandidate.StartUTC)."
                    $exitCode = 0
                    break
                }
                $streak = 0
                $clock.Restart()
                $startTick = 0
            }
        }
        $delay = [int][Math]::Max(0.0, 1000.0 * $IntervalSeconds - ($clock.Elapsed.TotalMilliseconds - $startTick))
        if ($delay -gt 0) { Start-Sleep -Milliseconds $delay }
    }
} catch {
    Write-Host "STOP | $failure"
} finally {
    $key = $null
    if ($request) { $request.Headers.Clear() }
    if ($exitCode -ne 0) {
        Write-Host 'This monitor cannot restore RBAC. If the role was removed, restore it with the reviewed Terraform configuration.'
    }
    if ($logPath) { Write-Host "CSV  $logPath" }
}
exit $exitCode
