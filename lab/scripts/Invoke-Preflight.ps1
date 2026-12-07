<#
.SYNOPSIS
Checks the local tools, private input file, formatting, validation, and probe tests.
.DESCRIPTION
Run from lab/ before deploying. No cloud login, live plan, apply, or destroy is run.
Terraform test performs plan-only checks with both cloud providers mocked.
Success proves local readiness only; review live account permissions and the plan.
.PARAMETER InitializeProviders
Initializes locked providers with backend access disabled. Downloads may occur;
the supplied .terraform.lock.hcl is read-only during this step.
.PARAMETER PythonCommand
Python executable name or full path to use for the existing offline unittest suite.
.PARAMETER TerraformCommand
Terraform executable name or full path. The offline test suite uses CLI 1.17.2.
.PARAMETER OfflineOnly
Checks source, mocked Terraform plans, and capture integrity without requiring
AWS CLI, Azure CLI or private terraform.tfvars. Provider downloads may occur.
.EXAMPLE
.\scripts\Invoke-Preflight.ps1 -InitializeProviders
.EXAMPLE
.\scripts\Invoke-Preflight.ps1 -PythonCommand 'python'
.EXAMPLE
.\scripts\Invoke-Preflight.ps1 -OfflineOnly -InitializeProviders -TerraformCommand '.\.tools\terraform-1.17.2\terraform.exe'
.NOTES
Fill terraform.tfvars privately first. Read ../Terraform Beginner Guide.txt.
Get-Help .\scripts\Invoke-Preflight.ps1 -Full shows these instructions.
#>
#Requires -Version 7.2
# PowerShell 7.2 or later (pwsh) is required, matching the capture helper and its tests.
[CmdletBinding()]
param(
    [switch]$InitializeProviders,
    [string]$PythonCommand = 'python',
    [string]$TerraformCommand = 'terraform',
    [switch]$OfflineOnly
)
$ErrorActionPreference = 'Stop'
# Resolve lab/ from the helper's location so checks target the intended files.
$labPath = Split-Path -Parent $PSScriptRoot
$failures = [System.Collections.Generic.List[string]]::new()
function Check-Native {
    param([string]$Program, [string[]]$Arguments, [string]$Label)
    & $Program @Arguments
    if ($LASTEXITCODE -ne 0) { $failures.Add($Label) }
}
Write-Output 'CloudStrike local preflight: mock plans only; no live plan, apply, destroy or cloud login is performed.'
Push-Location $labPath
try {
    $requiredTools = @($TerraformCommand, $PythonCommand)
    if (-not $OfflineOnly) { $requiredTools += @('aws', 'az') }
    foreach ($tool in $requiredTools) {
        if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) { $failures.Add("Missing executable: $tool") }
    }
    if (Get-Command $PythonCommand -ErrorAction SilentlyContinue) {
        Check-Native $PythonCommand @('-m','unittest','discover','-s','tests','-v') 'Offline probe tests failed'
    }
    if (-not (Test-Path -LiteralPath '.terraform.lock.hcl')) { $failures.Add('Provider lock file missing') }
    # The example is not auto-loaded by Terraform; the private copy supplies
    # account/image inputs. Only readiness messages are printed, not its contents.
    if ($OfflineOnly) {
        Write-Output 'Offline mode: cloud CLIs and private inputs are not required.'
    } elseif (-not (Test-Path -LiteralPath 'terraform.tfvars')) {
        $failures.Add('Copy and fill terraform.tfvars.example; terraform.tfvars is missing')
    } else {
        $inputText = Get-Content -LiteralPath 'terraform.tfvars' -Raw
        if ($inputText -match '(?i)REPLACE|00000000-0000-0000-0000-000000000000') {
            $failures.Add('terraform.tfvars still contains placeholders')
        }
        # Do not print variable content, identifiers or key material.
    }
    if (Get-Command $TerraformCommand -ErrorAction SilentlyContinue) {
        Check-Native $TerraformCommand @('version') 'Terraform version check failed'
        Check-Native $TerraformCommand @('fmt','-check','-recursive') 'Terraform formatting check failed'
        # backend=false supports local validation without configuring remote state.
        # It does not authenticate, deploy, or validate remote cloud services.
        if ($InitializeProviders) {
            Check-Native $TerraformCommand @('init','-backend=false','-lockfile=readonly','-input=false') 'Provider initialization failed'
        }
        Check-Native $TerraformCommand @('validate','-no-color') 'Terraform validation failed; initialization may be required'
        # Terraform's filter uses native path separators on Windows.
        $mockTestFile = Join-Path 'tests' 'scope.tftest.hcl'
        if (Test-Path -LiteralPath $mockTestFile) {
            Check-Native $TerraformCommand @('test',"-filter=$mockTestFile",'-no-color') 'Mocked Terraform tests failed'
        } else { $failures.Add('Mocked Terraform test file missing') }
    }
    try { & (Join-Path $labPath 'tests/Test-ProbeCapture.ps1') }
    catch { $failures.Add("Offline capture-integrity tests failed: $($_.Exception.Message)") }
} finally { Pop-Location }
if ($failures.Count -gt 0) {
    Write-Output 'PREFLIGHT NOT READY'
    $failures | ForEach-Object { Write-Output "- $_" }
    exit 1
}
Write-Output 'LOCAL PREFLIGHT PASSED. Account permissions, image availability, budget and cloud plan still require verification.'
exit 0
