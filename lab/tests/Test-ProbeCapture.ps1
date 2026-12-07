#Requires -Version 7.2
# Offline regression tests: functions shadow cloud CLIs for this script only.
# No Pester dependency, real Terraform state, cloud access or measured trial.
# Two modes start a real child process that writes to stderr and exits 0, the
# way az/aws print warnings; a mocked function alone cannot reproduce that.
# RemoteFailure makes the SSM waiter a real child process that exits 255 while
# this script, as the caller, has $PSNativeCommandUseErrorActionPreference set:
# the helper must still fetch, save and hash the remote result. Every mode also
# checks that the probe is started unbuffered (python3 -u).
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$labPath = Split-Path -Parent $PSScriptRoot
$helper = Join-Path $labPath 'scripts/Invoke-ProbeCapture.ps1'
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('cloudstrike-capture-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $testRoot | Out-Null
$resolvedRoot = (Resolve-Path -LiteralPath $testRoot).Path
$nativeShell = (Get-Process -Id $PID).Path
$mode = ''

$header = 'utc_time,trial_id,cloud,scenario,case,operation,resource,identity,outcome'
function New-MockCsv([string[]]$Outcomes) {
    $rows = @($header)
    foreach ($outcome in $Outcomes) { $rows += "2026-01-01T00:00:00+00:00,PILOT-secure,MOCK,read,mock_case,GetObject,mock://resource,mock-identity,$outcome" }
    return ($rows -join "`r`n") + "`r`n"
}
$goodCsv = New-MockCsv @('DENY','ALLOW','DENY')
$mockDetail = '{"probe_detail": {"case": "mock_case", "outcome": "DENY"}}'
function Write-NativeWarning {
    & $nativeShell -NoProfile -NonInteractive -Command "[Console]::Error.WriteLine('mock CLI warning'); exit 0"
}
function New-AzureReply([string]$Csv) {
    return @{ value = @(@{ code = 'ProvisioningState/succeeded'; message = "Enable succeeded: `n[stdout]`n$Csv`n[stderr]`n$mockDetail`n" }) } | ConvertTo-Json -Depth 5 -Compress
}

function terraform {
    if ($mode -eq 'TerraformFailure') { $global:LASTEXITCODE = 1; return }
    $global:LASTEXITCODE = 0
    switch ($args[-1]) {
        'aws_instance_id' { 'i-mock' }
        'aws_data_bucket' { 'mock-bucket' }
        'aws_region' { 'us-east-1' }
        'azure_resource_group' { 'rg-mock' }
        'azure_vm_name' { 'vm-mock' }
        'azure_storage_account' { 'mockstorage' }
        default { throw 'Unexpected mocked Terraform output' }
    }
}
function aws {
    if ($mode -eq 'AwsWarningOnStderr') { Write-NativeWarning }
    $global:LASTEXITCODE = 0
    switch ($args[1]) {
        'send-command' {
            if ($mode -eq 'SubmissionFailure') { $global:LASTEXITCODE = 1 } else { 'mock-command-id' }
        }
        'wait' { if ($mode -eq 'RemoteFailure') { & $nativeShell -NoProfile -NonInteractive -Command 'exit 255' } }
        'get-command-invocation' {
            if ($mode -eq 'RemoteFailure') {
                @{ Status = 'Failed'; ResponseCode = 1; StandardOutputContent = (New-MockCsv @('DENY','ERROR','DENY')); StandardErrorContent = 'mock transport error' } | ConvertTo-Json -Compress
            } elseif ($mode -eq 'AwsMissingRow') {
                @{ Status = 'Success'; ResponseCode = 0; StandardOutputContent = (New-MockCsv @('DENY','ALLOW')); StandardErrorContent = $mockDetail } | ConvertTo-Json -Compress
            } else {
                @{ Status = 'Success'; ResponseCode = 0; StandardOutputContent = $goodCsv; StandardErrorContent = $mockDetail } | ConvertTo-Json -Compress
            }
        }
        default { throw 'Unexpected mocked AWS operation' }
    }
}
function az {
    if (($args -join ' ') -notmatch 'python3 -u /opt/capstone/azure_probe\.py ') { throw 'Azure probe must run unbuffered (python3 -u)' }
    switch ($mode) {
        'AzureFailure' { $global:LASTEXITCODE = 1; '{"error":"mock invocation failure"}' }
        'AzureProbeError' { $global:LASTEXITCODE = 0; New-AzureReply (New-MockCsv @('DENY','ERROR','DENY')) }
        'AzureNoSections' { $global:LASTEXITCODE = 0; '{"value":[{"code":"ProvisioningState/succeeded","message":"Enable succeeded with no script output"}]}' }
        default { Write-NativeWarning; $global:LASTEXITCODE = 0; New-AzureReply $goodCsv }
    }
}

# mode = cloud, whether the helper must stop with an error, files that must exist.
$cases = [ordered]@{
    Success            = @('AWS',   $false, @('stdout.csv','probe.stderr.txt','invocation.json'))
    AwsWarningOnStderr = @('AWS',   $false, @('stdout.csv','probe.stderr.txt','invocation.json'))
    SubmissionFailure  = @('AWS',   $true,  @('submit.stderr.txt'))
    RemoteFailure      = @('AWS',   $true,  @('stdout.csv','probe.stderr.txt','invocation.json'))
    AwsMissingRow      = @('AWS',   $true,  @('stdout.csv','probe.stderr.txt','invocation.json'))
    AzureSuccess       = @('Azure', $false, @('stdout.csv','probe.stderr.txt','invocation.json','stdout-and-stderr.txt'))
    AzureProbeError    = @('Azure', $true,  @('stdout.csv','probe.stderr.txt','invocation.json','stdout-and-stderr.txt'))
    AzureNoSections    = @('Azure', $true,  @('invocation.json','stdout-and-stderr.txt'))
    AzureFailure       = @('Azure', $true,  @('invocation.json'))
    TerraformFailure   = @('AWS',   $true,  @())
}

try {
    foreach ($mode in $cases.Keys) {
        $cloud, $mustFail, $expectedFiles = $cases[$mode]
        $caseRoot = Join-Path $testRoot $mode
        $failed = $false
        $failureMessage = ''
        try {
            & $helper -Cloud $cloud -Scenario read -Trial PILOT -State secure -EvidenceDirectory $caseRoot | Out-Null
        } catch { $failed = $true; $failureMessage = $_.Exception.Message }
        if ($failed -ne $mustFail) { throw "Unexpected completion status: $mode; $failureMessage" }
        $capture = @(Get-ChildItem -LiteralPath $caseRoot -Directory)
        if ($capture.Count -ne 1) { throw "Expected one retained attempt: $mode" }
        $folder = $capture[0].FullName
        $record = Get-Content -LiteralPath (Join-Path $folder 'capture.txt') -Raw
        if ($record -notmatch 'Capture ended UTC:') { throw "Missing completion timestamp: $mode" }
        if ($failed -and $record -notmatch 'Capture helper failed') { throw "Missing failure marker: $mode" }
        if ($cloud -eq 'AWS' -and $mode -ne 'TerraformFailure' -and
            (Get-Content -LiteralPath (Join-Path $folder 'ssm-parameters.json') -Raw) -notmatch 'python3 -u /opt/capstone/aws_probe\.py ') {
            throw "AWS probe must run unbuffered (python3 -u): $mode"
        }
        foreach ($name in $expectedFiles) {
            if (-not (Test-Path -LiteralPath (Join-Path $folder $name))) { throw "Missing retained file $name`: $mode" }
        }
        if ($mode -in 'Success','AwsWarningOnStderr','AzureSuccess') {
            $rows = @(Import-Csv -LiteralPath (Join-Path $folder 'stdout.csv'))
            if ($rows.Count -ne 3) { throw "Expected three retained case rows: $mode" }
            if ((Get-Content -LiteralPath (Join-Path $folder 'probe.stderr.txt') -Raw) -notmatch 'probe_detail') { throw "Missing probe detail: $mode" }
        }
        if ($mode -eq 'AwsWarningOnStderr' -and (Get-Content -LiteralPath (Join-Path $folder 'fetch.stderr.txt') -Raw) -notmatch 'mock CLI warning') { throw "CLI warning was not retained: $mode" }
        if ($mode -eq 'AzureSuccess' -and (Get-Content -LiteralPath (Join-Path $folder 'invoke.stderr.txt') -Raw) -notmatch 'mock CLI warning') { throw "CLI warning was not retained: $mode" }
        $hashes = @(Import-Csv -LiteralPath (Join-Path $folder 'hashes.csv'))
        $files = @(Get-ChildItem -LiteralPath $folder -File | Where-Object { $_.Name -ne 'hashes.csv' })
        if ($hashes.Count -ne $files.Count) { throw "Incomplete hashes: $mode" }
        foreach ($file in $files) {
            $entry = @($hashes | Where-Object { $_.Path -eq $file.FullName })
            if ($entry.Count -ne 1 -or $entry[0].Hash -ne (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash) {
                throw "Invalid capture hash: $mode"
            }
        }
        Write-Output "PASS: $mode retains expected files, timestamp and verified hashes"
    }
} finally {
    # Delete only the unique temporary directory created and resolved above.
    $currentRoot = (Resolve-Path -LiteralPath $testRoot).Path
    if ($currentRoot -ne $resolvedRoot -or (Split-Path -Leaf $currentRoot) -notlike 'cloudstrike-capture-test-*' -or
        (Split-Path -Parent $currentRoot) -ne ([IO.Path]::GetTempPath()).TrimEnd([IO.Path]::DirectorySeparatorChar)) {
        throw 'Refusing unexpected capture-test cleanup path'
    }
    Remove-Item -LiteralPath $currentRoot -Recurse -Force
}
$global:LASTEXITCODE = 0
Write-Output "Passed $($cases.Count) offline capture-integrity checks. No cloud operations performed."
