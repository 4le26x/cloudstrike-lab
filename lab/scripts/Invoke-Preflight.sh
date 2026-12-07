#!/usr/bin/env bash
# Bash version of scripts/Invoke-Preflight.ps1.
#
# Checks the local tools, private input file, formatting, validation, and probe tests.
# Run before deploying. No cloud login, live plan, apply, or destroy is run. Terraform
# test performs plan-only checks with both cloud providers mocked. Success proves local
# readiness only; review live account permissions and the plan.
#
# Usage, from lab/:
#   bash scripts/Invoke-Preflight.sh --initialize-providers
#   bash scripts/Invoke-Preflight.sh --python python3
#   bash scripts/Invoke-Preflight.sh --offline-only --initialize-providers \
#        --terraform ./.tools/terraform-1.17.2-linux/terraform
#
#   --initialize-providers  Initialize locked providers with backend access disabled.
#                           Downloads may occur; .terraform.lock.hcl stays read-only.
#   --python CMD            Python 3 executable for the offline unittest suite.
#   --terraform CMD         Terraform executable. The offline suite uses CLI 1.17.2.
#   --offline-only          Check source, mocked Terraform plans, and capture integrity
#                           without requiring AWS CLI, Azure CLI or terraform.tfvars.
#
# Differences from the PowerShell version: the capture-integrity step runs
# tests/Test-ProbeCapture.sh (the Bash helper's tests); Python runs with -B so no
# __pycache__ folders are written into lab/; and the Terraform test step requires at
# least one passing run instead of using a file filter, because an unmatched filter runs
# no tests and still exits 0.

set -u

initialize_providers=0
offline_only=0
python_cmd="${PYTHON:-python3}"
terraform_cmd="${TERRAFORM:-terraform}"
while [ $# -gt 0 ]; do
    case "$1" in
        --initialize-providers) initialize_providers=1; shift ;;
        --offline-only) offline_only=1; shift ;;
        --python|--terraform)
            [ $# -ge 2 ] || { echo "error: $1 needs a value" >&2; exit 2; }
            if [ "$1" = --python ]; then python_cmd="$2"; else terraform_cmd="$2"; fi
            shift 2 ;;
        -h|--help)
            echo 'usage: Invoke-Preflight.sh [--initialize-providers] [--python CMD] [--terraform CMD] [--offline-only]'
            exit 0 ;;
        *) echo "error: unknown argument: $1" >&2; exit 2 ;;
    esac
done

lab_path="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
failures=()
check_native() {  # check_native LABEL COMMAND [ARGS...]
    local label="$1"; shift
    "$@" || failures+=("$label")
}

echo 'CloudStrike local preflight: mock plans only; no live plan, apply, destroy or cloud login is performed.'
cd "$lab_path" || exit 1

required_tools=("$terraform_cmd" "$python_cmd")
[ "$offline_only" -eq 1 ] || required_tools+=(aws az)
for tool in "${required_tools[@]}"; do
    command -v "$tool" >/dev/null 2>&1 || failures+=("Missing executable: $tool")
done

if command -v "$python_cmd" >/dev/null 2>&1; then
    check_native 'Offline probe tests failed' "$python_cmd" -B -m unittest discover -s tests -v
fi
[ -f .terraform.lock.hcl ] || failures+=('Provider lock file missing')
if [ "$offline_only" -eq 1 ]; then
    echo 'Offline mode: cloud CLIs and private inputs are not required.'
elif [ ! -f terraform.tfvars ]; then
    failures+=('Copy and fill terraform.tfvars.example; terraform.tfvars is missing')
elif grep -q -i -E 'REPLACE|00000000-0000-0000-0000-000000000000' terraform.tfvars; then
    failures+=('terraform.tfvars still contains placeholders')
fi

if command -v "$terraform_cmd" >/dev/null 2>&1; then
    check_native 'Terraform version check failed' "$terraform_cmd" version
    check_native 'Terraform formatting check failed' "$terraform_cmd" fmt -check -recursive
    if [ "$initialize_providers" -eq 1 ]; then
        check_native 'Provider initialization failed' "$terraform_cmd" init -backend=false -lockfile=readonly -input=false
    fi
    check_native 'Terraform validation failed; initialization may be required' "$terraform_cmd" validate -no-color
    if [ -f tests/scope.tftest.hcl ]; then
        test_output="$("$terraform_cmd" test -no-color 2>&1)"
        test_exit=$?
        printf '%s\n' "$test_output"
        if [ "$test_exit" -ne 0 ] ||
           ! printf '%s\n' "$test_output" | grep -q -E 'Success! [1-9][0-9]* passed, 0 failed'; then
            failures+=('Mocked Terraform tests failed')
        fi
    else
        failures+=('Mocked Terraform test file missing')
    fi
fi

check_native 'Offline capture-integrity tests failed' bash tests/Test-ProbeCapture.sh

if [ "${#failures[@]}" -gt 0 ]; then
    echo 'PREFLIGHT NOT READY'
    for failure in "${failures[@]}"; do echo "- $failure"; done
    exit 1
fi
echo 'LOCAL PREFLIGHT PASSED. Account permissions, image availability, budget and cloud plan still require verification.'
exit 0
