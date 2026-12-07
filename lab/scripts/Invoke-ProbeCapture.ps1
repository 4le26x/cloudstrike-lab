<#
.SYNOPSIS
Runs one deployed workload probe and preserves its remote responses as evidence.
.DESCRIPTION
Uses Terraform outputs to target EC2 through SSM or the Azure VM through Run
Command. Each invocation requests three registered cases. PUT cases can write
synthetic objects/create versions; this is not a read-only cloud operation.
This helper does not change permissions, apply Terraform, or mark a trial passed.
Both clouds produce stdout.csv (the three case rows) and probe.stderr.txt (the
probe's JSON detail lines with the provider's raw response for every case).
The helper stops with an error, after saving everything, unless stdout.csv holds
the header and exactly three rows labelled ALLOW or DENY.
.PARAMETER Cloud
AWS or Azure. Select the cloud matching the scenario file you actually applied.
.PARAMETER Scenario
read for excess-read cases, or write for unnecessary-write cases.
.PARAMETER Trial
T1, T2, or T3 for measured trials; PILOT for separate formative checks.
.PARAMETER State
before, after, or secure is an evidence LABEL, not a permission change or check.
Confirm the actual applied policy/role and propagation readiness yourself.
.PARAMETER EvidenceDirectory
Private local export location outside cloud resources scheduled for destruction.
Keep original files and identifiers private; redact submission copies separately.
.EXAMPLE
.\scripts\Invoke-ProbeCapture.ps1 -Cloud AWS -Scenario read -Trial T1 -State before -EvidenceDirectory 'C:\PrivateLabEvidence\CloudStrike'
.EXAMPLE
.\scripts\Invoke-ProbeCapture.ps1 -Cloud Azure -Scenario write -Trial PILOT -State secure -EvidenceDirectory 'C:\PrivateLabEvidence\CloudStrike'
.NOTES
Read ../Terraform Beginner Guide.txt and the Task 3 execution guide first.
Get-Help .\scripts\Invoke-ProbeCapture.ps1 -Full shows these instructions.
#>
#Requires -Version 7.2
# PowerShell 7.2 or later (pwsh) is REQUIRED. Under Windows PowerShell 5.1 a cloud
# CLI warning on stderr aborts the capture after the remote probe has already run.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('AWS','Azure')][string]$Cloud,
    [Parameter(Mandatory)][ValidateSet('read','write')][string]$Scenario,
    [Parameter(Mandatory)][ValidateSet('T1','T2','T3','PILOT')][string]$Trial,
    [Parameter(Mandatory)][ValidateSet('before','after','secure')][string]$State,
    [Parameter(Mandatory)][string]$EvidenceDirectory
)
$ErrorActionPreference = 'Stop'
# Native exit codes are checked explicitly below. A caller that has enabled
# $PSNativeCommandUseErrorActionPreference must not turn a nonzero waiter or CLI
# exit into a terminating error before the remote result is fetched and saved.
$PSNativeCommandUseErrorActionPreference = $false
$labPath = Split-Path -Parent $PSScriptRoot
# These are outputs from the last applied state, not from an unapplied plan.
function Tf-Output([string]$Name) {
    $value = & terraform "-chdir=$labPath" output -raw $Name
    if ($LASTEXITCODE -ne 0) { throw "Terraform output failed: $Name" }
    return ($value | Out-String).Trim()
}
# Structural check only: it never compares outcomes with the expected results.
function Get-ProbeRowProblem([string]$Csv) {
    $lines = @($Csv -split "`r?`n" | Where-Object { $_.Trim() })
    if ($lines.Count -ne 4 -or $lines[0] -notmatch '^utc_time,') {
        return "expected the CSV header and three case rows, found $($lines.Count) non-empty lines"
    }
    $unusable = @($lines | ConvertFrom-Csv | Where-Object { $_.outcome -notin 'ALLOW','DENY' })
    if ($unusable.Count) { return "$($unusable.Count) case row(s) are ERROR or unlabelled" }
    return ''
}
# A unique UTC capture folder retains retries without overwriting prior attempts.
$stamp = [DateTime]::UtcNow.ToString('yyyyMMddTHHmmssfffZ')
$capturePath = Join-Path $EvidenceDirectory "$Trial-$State-$Cloud-$Scenario-$stamp"
New-Item -ItemType Directory -Path $capturePath -ErrorAction Stop | Out-Null
$capturePath = (Resolve-Path -LiteralPath $capturePath).Path
$label = "$Trial-$State"
"Capture started UTC: $([DateTime]::UtcNow.ToString('o'))" | Set-Content (Join-Path $capturePath 'capture.txt')
"Trial: $Trial; State: $State; Cloud: $Cloud; Scenario: $Scenario" | Add-Content (Join-Path $capturePath 'capture.txt')
try {
    if ($Cloud -eq 'AWS') {
        $instance = Tf-Output 'aws_instance_id'
        $bucket = Tf-Output 'aws_data_bucket'
        $region = Tf-Output 'aws_region'
        # The command runs INSIDE EC2 and obtains that VM's role credentials.
        # The local operator submits SSM work; its credentials are not copied to the VM.
        # python3 -u: unbuffered output, so rows already written survive a timeout or interruption.
        $parameters = @{commands=@("python3 -u /opt/capstone/aws_probe.py $bucket $Scenario $label"); executionTimeout=@('120')} | ConvertTo-Json -Compress
        $parameterPath = Join-Path $capturePath 'ssm-parameters.json'
        [IO.File]::WriteAllText($parameterPath,$parameters,(New-Object Text.UTF8Encoding($false)))
        $commandId = & aws ssm send-command --region $region --instance-ids $instance --document-name AWS-RunShellScript --timeout-seconds 30 --parameters "file://$parameterPath" --query 'Command.CommandId' --output text 2> (Join-Path $capturePath 'submit.stderr.txt')
        if ($LASTEXITCODE -ne 0) { throw "SSM submission failed; see $capturePath" }
        "CommandId: $commandId" | Add-Content (Join-Path $capturePath 'capture.txt')
        foreach ($attempt in 1..6) { & aws ssm wait command-executed --region $region --command-id $commandId --instance-id $instance 2>> (Join-Path $capturePath 'wait.stderr.txt'); if ($LASTEXITCODE -eq 0) { break } }
        $waitCode=$LASTEXITCODE
        "Waiter exit code: $waitCode" | Add-Content (Join-Path $capturePath 'capture.txt')
        $raw = & aws ssm get-command-invocation --region $region --command-id $commandId --instance-id $instance --output json 2> (Join-Path $capturePath 'fetch.stderr.txt')
        if ($LASTEXITCODE -ne 0) { throw "SSM result retrieval failed; see $capturePath" }
        $raw | Set-Content (Join-Path $capturePath 'invocation.json')
        $result = ($raw | Out-String) | ConvertFrom-Json
        $result.StandardOutputContent | Set-Content (Join-Path $capturePath 'stdout.csv')
        $result.StandardErrorContent | Set-Content (Join-Path $capturePath 'probe.stderr.txt')
        "Status: $($result.Status); ResponseCode: $($result.ResponseCode)" | Add-Content (Join-Path $capturePath 'capture.txt')
        if ($result.Status -ne 'Success' -or $result.ResponseCode -ne 0) { throw "Probe did not complete successfully. Preserve output and investigate: $capturePath" }
        $rowProblem = Get-ProbeRowProblem ([string]$result.StandardOutputContent)
        if ($rowProblem) { throw "Probe output is incomplete ($rowProblem). Preserve output and investigate: $capturePath" }
    } else {
        $group = Tf-Output 'azure_resource_group'
        $vm = Tf-Output 'azure_vm_name'
        $account = Tf-Output 'azure_storage_account'
        # Inside Azure, the Python probe obtains a managed-identity token itself.
        # Retain the full response: CLI success alone is not remote probe success.
        $raw = & az vm run-command invoke --resource-group $group --name $vm --command-id RunShellScript --scripts "python3 -u /opt/capstone/azure_probe.py $account $Scenario $label" --output json 2> (Join-Path $capturePath 'invoke.stderr.txt')
        $commandExit=$LASTEXITCODE
        $raw | Set-Content (Join-Path $capturePath 'invocation.json')
        "Azure CLI exit code: $commandExit" | Add-Content (Join-Path $capturePath 'capture.txt')
        if ($commandExit -ne 0) { throw "Azure Run Command failed; see $capturePath" }
        $result = ($raw | Out-String) | ConvertFrom-Json
        $message = @($result.value | ForEach-Object { $_.message }) -join "`n"
        $message | Set-Content (Join-Path $capturePath 'stdout-and-stderr.txt')
        "Run Command status codes: $(@($result.value | ForEach-Object { $_.code }) -join '; ')" | Add-Content (Join-Path $capturePath 'capture.txt')
        # Run Command does not return the script's exit code. Split its combined
        # message into the same two files the AWS path produces, then check rows.
        $sections = [regex]::Match($message, '(?s)\[stdout\]\r?\n(.*?)\r?\n?\[stderr\]\r?\n?(.*)$')
        if (-not $sections.Success) { throw "Azure Run Command output has no [stdout]/[stderr] sections. Preserve output and investigate: $capturePath" }
        $sections.Groups[1].Value | Set-Content (Join-Path $capturePath 'stdout.csv')
        $sections.Groups[2].Value | Set-Content (Join-Path $capturePath 'probe.stderr.txt')
        $rowProblem = Get-ProbeRowProblem $sections.Groups[1].Value
        if ($rowProblem) { throw "Probe output is incomplete ($rowProblem). Preserve output and investigate: $capturePath" }
        Write-Output 'Inspect Azure execution status AND embedded stdout/stderr; CLI success alone is not a passed probe.'
    }
} catch {
    'Capture helper failed; inspect retained diagnostics before recording any result.' | Add-Content (Join-Path $capturePath 'capture.txt')
    throw
} finally {
    "Capture ended UTC: $([DateTime]::UtcNow.ToString('o'))" | Add-Content (Join-Path $capturePath 'capture.txt')
    # Hash the files already captured. Review three actual case rows and execution
    # status before copying observations into working_results.csv; never infer a pass.
    $capturedFiles = @(Get-ChildItem -LiteralPath $capturePath -File | Where-Object { $_.Name -ne 'hashes.csv' })
    $capturedFiles | Get-FileHash -Algorithm SHA256 | Select-Object Hash,Path | Export-Csv (Join-Path $capturePath 'hashes.csv')
    Write-Output "Captured: $capturePath"
}
Write-Output 'Check exactly three case rows and expected identities. Enter results only after review; this helper does not update the frozen plan or declare a test passed.'
