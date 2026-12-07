#!/usr/bin/env bash
# Bash version of scripts/Invoke-ProbeCapture.ps1: same steps, same evidence file names.
#
# Runs one deployed workload probe and preserves its remote responses as evidence.
# Uses Terraform outputs to target EC2 through SSM or the Azure VM through Run Command.
# Each invocation requests three registered cases. PUT cases can write synthetic
# objects/create versions; this is not a read-only cloud operation. This helper does
# not change permissions, apply Terraform, or mark a trial passed.
#
# Both clouds produce stdout.csv (the three case rows) and probe.stderr.txt (the probe's
# JSON detail lines with the provider's raw response for every case). The helper stops
# with an error, after saving and hashing everything, unless stdout.csv holds the header
# and exactly three rows labelled ALLOW or DENY. That check is structural only: it never
# compares outcomes with the expected results.
#
# Usage, from lab/:
#   bash scripts/Invoke-ProbeCapture.sh --cloud AWS --scenario read --trial T1 \
#        --state before --evidence-dir ~/PrivateLabEvidence/CloudStrike
#   bash scripts/Invoke-ProbeCapture.sh --cloud Azure --scenario write --trial PILOT \
#        --state secure --evidence-dir ~/PrivateLabEvidence/CloudStrike
#
#   --cloud         AWS or Azure. Select the cloud matching the scenario file you applied.
#   --scenario      read for excess-read cases, or write for unnecessary-write cases.
#   --trial         T1, T2 or T3 for measured trials; PILOT for separate formative checks.
#   --state         before, after or secure. An evidence LABEL, not a permission change
#                   or check. Confirm the applied policy/role and readiness yourself.
#   --evidence-dir  Private local export location outside cloud resources scheduled for
#                   destruction. Keep originals private; redact submission copies.
#
# Requires bash 4+, terraform, Python 3 (JSON and timestamps only), sha256sum or shasum,
# and the aws or az CLI. Set PYTHON or TERRAFORM to choose a specific executable.
#
# The Task 2 proposal names this Bash helper as the capture tool. A PowerShell version,
# Invoke-ProbeCapture.ps1, writes the same files. Record the helper used in the design
# freeze (record 01) and use one helper consistently within a pair.

set -u
set -o pipefail

usage() {
    echo 'usage: Invoke-ProbeCapture.sh --cloud AWS|Azure --scenario read|write' >&2
    echo '       --trial T1|T2|T3|PILOT --state before|after|secure --evidence-dir DIR' >&2
}
die_usage() { echo "error: $1" >&2; usage; exit 2; }

cloud='' scenario='' trial='' state='' evidence_dir=''
while [ $# -gt 0 ]; do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --cloud|--scenario|--trial|--state|--evidence-dir)
            [ $# -ge 2 ] || die_usage "$1 needs a value"
            case "$1" in
                --cloud) cloud="$2" ;;
                --scenario) scenario="$2" ;;
                --trial) trial="$2" ;;
                --state) state="$2" ;;
                --evidence-dir) evidence_dir="$2" ;;
            esac
            shift 2 ;;
        *) die_usage "unknown argument: $1" ;;
    esac
done
case "$cloud" in AWS|Azure) ;; *) die_usage '--cloud must be AWS or Azure' ;; esac
case "$scenario" in read|write) ;; *) die_usage '--scenario must be read or write' ;; esac
case "$trial" in T1|T2|T3|PILOT) ;; *) die_usage '--trial must be T1, T2, T3 or PILOT' ;; esac
case "$state" in before|after|secure) ;; *) die_usage '--state must be before, after or secure' ;; esac
[ -n "$evidence_dir" ] || die_usage '--evidence-dir is required'

lab_path="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
terraform_cmd="${TERRAFORM:-terraform}"

py=''
candidates=()
[ -n "${PYTHON-}" ] && candidates+=("$PYTHON")
candidates+=(python3 python)
for candidate in "${candidates[@]}"; do
    if command -v "$candidate" >/dev/null 2>&1 &&
       "$candidate" -c 'import sys; sys.exit(0 if sys.version_info[0] == 3 else 1)' >/dev/null 2>&1; then
        py="$candidate"; break
    fi
done
[ -n "$py" ] || { echo 'error: Python 3 is required (set PYTHON)' >&2; exit 2; }

# Git Bash on Windows starts native programs: give them a path they understand.
native_path() {
    if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s\n' "$1"; fi
}
# Run Python and drop the carriage returns a Windows interpreter adds to each line.
pyrun() { "$py" "$@" | tr -d '\r'; }
utc_now() { pyrun -c 'import datetime; print(datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%f") + "Z")'; }
utc_stamp() { pyrun -c 'import datetime; print(datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%dT%H%M%S%f")[:-3] + "Z")'; }
sha256_of() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum < "$1" | awk '{print $1}'
    else shasum -a 256 < "$1" | awk '{print $1}'; fi
}
fail() { echo "error: $1" >&2; exit 1; }

# These are outputs from the last applied state, not from an unapplied plan.
tf_output() {
    local value
    value="$("$terraform_cmd" "-chdir=$(native_path "$lab_path")" output -raw "$1")" ||
        { echo "error: Terraform output failed: $1" >&2; return 1; }
    printf '%s' "${value//$'\r'/}"
}

# Structural check only: it never compares outcomes with the expected results.
probe_row_problem() {
    pyrun - "$(native_path "$1")" <<'PY'
import csv, io, sys
text = open(sys.argv[1], encoding="utf-8", errors="replace", newline="").read()
lines = [line for line in text.splitlines() if line.strip()]
if len(lines) != 4 or not lines[0].startswith("utc_time,"):
    print(f"expected the CSV header and three case rows, found {len(lines)} non-empty lines")
else:
    rows = list(csv.DictReader(io.StringIO("\n".join(lines))))
    unusable = [row for row in rows if row.get("outcome") not in ("ALLOW", "DENY")]
    if unusable:
        print(f"{len(unusable)} case row(s) are ERROR or unlabelled")
PY
}

# Completion timestamp and hashes are written on every exit path, including errors.
capture_path=''
finish() {
    local status=$? file
    if [ -n "$capture_path" ] && [ -d "$capture_path" ]; then
        if [ "$status" -ne 0 ]; then
            echo 'Capture helper failed; inspect retained diagnostics before recording any result.' >> "$capture_path/capture.txt"
        fi
        echo "Capture ended UTC: $(utc_now)" >> "$capture_path/capture.txt"
        # Hash the files already captured. Review three actual case rows and execution
        # status before copying observations into working_results.csv; never infer a pass.
        {
            printf '"Hash","Path"\n'
            for file in "$capture_path"/*; do
                [ -f "$file" ] || continue
                [ "$(basename "$file")" = hashes.csv ] && continue
                printf '"%s","%s"\n' "$(sha256_of "$file" | tr 'a-f' 'A-F')" "$file"
            done
        } > "$capture_path/hashes.csv"
        echo "Captured: $capture_path"
    fi
    exit "$status"
}
trap finish EXIT

# A unique UTC capture folder retains retries without overwriting prior attempts.
stamp="$(utc_stamp)" || fail 'could not read the UTC clock through Python'
mkdir -p "$evidence_dir" || fail "cannot create the evidence directory: $evidence_dir"
new_folder="$evidence_dir/$trial-$state-$cloud-$scenario-$stamp"
mkdir "$new_folder" || fail "cannot create the capture folder: $new_folder"
capture_path="$(cd "$new_folder" && pwd)"
label="$trial-$state"
echo "Capture started UTC: $(utc_now)" > "$capture_path/capture.txt"
echo "Trial: $trial; State: $state; Cloud: $cloud; Scenario: $scenario" >> "$capture_path/capture.txt"

if [ "$cloud" = AWS ]; then
    instance="$(tf_output aws_instance_id)" || exit 1
    bucket="$(tf_output aws_data_bucket)" || exit 1
    region="$(tf_output aws_region)" || exit 1
    # The command runs INSIDE EC2 and obtains that VM's role credentials.
    # The local operator submits SSM work; its credentials are not copied to the VM.
    # python3 -u: unbuffered output, so rows already written survive a timeout or interruption.
    parameter_path="$capture_path/ssm-parameters.json"
    "$py" -c 'import json, sys
print(json.dumps({"commands": ["python3 -u /opt/capstone/aws_probe.py " + " ".join(sys.argv[1:4])], "executionTimeout": ["120"]}, separators=(",", ":")), end="")' \
        "$bucket" "$scenario" "$label" > "$parameter_path" || fail 'could not write the SSM parameters file'
    command_id="$(aws ssm send-command --region "$region" --instance-ids "$instance" \
        --document-name AWS-RunShellScript --timeout-seconds 30 \
        --parameters "file://$(native_path "$parameter_path")" \
        --query 'Command.CommandId' --output text 2> "$capture_path/submit.stderr.txt")" ||
        fail "SSM submission failed; see $capture_path"
    command_id="${command_id//$'\r'/}"
    echo "CommandId: $command_id" >> "$capture_path/capture.txt"
    # A waiter can report failure while the remote attempt still has results worth
    # keeping, so its exit code is recorded and the result is fetched regardless.
    wait_code=1
    for attempt in 1 2 3 4 5 6; do
        aws ssm wait command-executed --region "$region" --command-id "$command_id" \
            --instance-id "$instance" 2>> "$capture_path/wait.stderr.txt"
        wait_code=$?
        [ "$wait_code" -eq 0 ] && break
    done
    echo "Waiter exit code: $wait_code" >> "$capture_path/capture.txt"
    raw="$(aws ssm get-command-invocation --region "$region" --command-id "$command_id" \
        --instance-id "$instance" --output json 2> "$capture_path/fetch.stderr.txt")" ||
        fail "SSM result retrieval failed; see $capture_path"
    printf '%s\n' "$raw" > "$capture_path/invocation.json"
    result="$(pyrun - "$(native_path "$capture_path/invocation.json")" "$(native_path "$capture_path")" <<'PY'
import json, os, sys
data = json.load(open(sys.argv[1], encoding="utf-8-sig"))
for name, key in (("stdout.csv", "StandardOutputContent"), ("probe.stderr.txt", "StandardErrorContent")):
    with open(os.path.join(sys.argv[2], name), "w", encoding="utf-8", newline="") as handle:
        handle.write(data.get(key) or "")
print(f"{data.get('Status')};{data.get('ResponseCode')}")
PY
)" || fail "SSM result is not readable JSON. Preserve output and investigate: $capture_path"
    remote_status="${result%%;*}"
    response_code="${result##*;}"
    echo "Status: $remote_status; ResponseCode: $response_code" >> "$capture_path/capture.txt"
    if [ "$remote_status" != Success ] || [ "$response_code" != 0 ]; then
        fail "Probe did not complete successfully. Preserve output and investigate: $capture_path"
    fi
    row_problem="$(probe_row_problem "$capture_path/stdout.csv")" || fail "could not check stdout.csv: $capture_path"
    [ -z "$row_problem" ] || fail "Probe output is incomplete ($row_problem). Preserve output and investigate: $capture_path"
else
    group="$(tf_output azure_resource_group)" || exit 1
    vm="$(tf_output azure_vm_name)" || exit 1
    account="$(tf_output azure_storage_account)" || exit 1
    # Inside Azure, the Python probe obtains a managed-identity token itself.
    # Retain the full response: CLI success alone is not remote probe success.
    # The two MSYS settings stop Git Bash rewriting the remote /opt path in --scripts.
    raw="$(MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*' az vm run-command invoke \
        --resource-group "$group" --name "$vm" --command-id RunShellScript \
        --scripts "python3 -u /opt/capstone/azure_probe.py $account $scenario $label" \
        --output json 2> "$capture_path/invoke.stderr.txt")"
    command_exit=$?
    printf '%s\n' "$raw" > "$capture_path/invocation.json"
    echo "Azure CLI exit code: $command_exit" >> "$capture_path/capture.txt"
    [ "$command_exit" -eq 0 ] || fail "Azure Run Command failed; see $capture_path"
    # Run Command does not return the script's exit code. Split its combined
    # message into the same two files the AWS path produces, then check rows.
    codes="$(pyrun - "$(native_path "$capture_path/invocation.json")" "$(native_path "$capture_path")" <<'PY'
import json, os, re, sys
data = json.load(open(sys.argv[1], encoding="utf-8-sig"))
values = data.get("value") or []
message = "\n".join(str(value.get("message", "")) for value in values)
with open(os.path.join(sys.argv[2], "stdout-and-stderr.txt"), "w", encoding="utf-8", newline="") as handle:
    handle.write(message)
print("; ".join(str(value.get("code", "")) for value in values))
sections = re.search(r"(?s)\[stdout\]\r?\n(.*?)\r?\n?\[stderr\]\r?\n?(.*)$", message)
if not sections:
    sys.exit(3)
for name, text in (("stdout.csv", sections.group(1)), ("probe.stderr.txt", sections.group(2))):
    with open(os.path.join(sys.argv[2], name), "w", encoding="utf-8", newline="") as handle:
        handle.write(text)
PY
)"
    split_exit=$?
    echo "Run Command status codes: $codes" >> "$capture_path/capture.txt"
    if [ "$split_exit" -eq 3 ]; then
        fail "Azure Run Command output has no [stdout]/[stderr] sections. Preserve output and investigate: $capture_path"
    elif [ "$split_exit" -ne 0 ]; then
        fail "Azure Run Command output is not readable JSON. Preserve output and investigate: $capture_path"
    fi
    row_problem="$(probe_row_problem "$capture_path/stdout.csv")" || fail "could not check stdout.csv: $capture_path"
    [ -z "$row_problem" ] || fail "Probe output is incomplete ($row_problem). Preserve output and investigate: $capture_path"
    echo 'Inspect Azure execution status AND embedded stdout/stderr; CLI success alone is not a passed probe.'
fi
echo 'Check exactly three case rows and expected identities. Enter results only after review; this helper does not update the frozen plan or declare a test passed.'
