#!/usr/bin/env bash
# Bash version of tests/Test-ProbeCapture.ps1, for scripts/Invoke-ProbeCapture.sh.
#
# Offline regression tests: stub programs named terraform, aws and az are placed first
# on PATH for this script only. No real Terraform state, cloud access or measured trial.
# The stubs are real child processes, so their exit codes and stderr output reach the
# helper the way a real CLI's would. RemoteFailure makes the SSM waiter exit 255: the
# helper must still fetch, save and hash the remote result. Every mode also checks that
# the probe is started unbuffered (python3 -u).
#
# Usage, from lab/:  bash tests/Test-ProbeCapture.sh

set -u

lab_path="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
helper="$lab_path/scripts/Invoke-ProbeCapture.sh"
test_root="$(mktemp -d "${TMPDIR:-/tmp}/cloudstrike-capture-test-XXXXXXXX")" || exit 1
stubs="$test_root/stubs"
mkdir "$stubs"

cleanup() {
    # Delete only the unique temporary directory created above.
    case "$(basename "$test_root")" in
        cloudstrike-capture-test-*) rm -rf "$test_root" ;;
        *) echo 'Refusing unexpected capture-test cleanup path' >&2 ;;
    esac
}
trap cleanup EXIT
die() { echo "FAIL: $1" >&2; exit 1; }
sha256_of() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum < "$1" | awk '{print $1}'
    else shasum -a 256 < "$1" | awk '{print $1}'; fi
}

cat > "$stubs/terraform" <<'STUB'
#!/usr/bin/env bash
[ "${CLOUDSTRIKE_TEST_MODE-}" = TerraformFailure ] && exit 1
case "${@: -1}" in
    aws_instance_id) printf 'i-mock' ;;
    aws_data_bucket) printf 'mock-bucket' ;;
    aws_region) printf 'us-east-1' ;;
    azure_resource_group) printf 'rg-mock' ;;
    azure_vm_name) printf 'vm-mock' ;;
    azure_storage_account) printf 'mockstorage' ;;
    *) echo 'Unexpected mocked Terraform output' >&2; exit 97 ;;
esac
STUB

# Shared by the aws and az stubs: a JSON-escaped mock CSV and probe detail line.
cat > "$stubs/mock-lib.sh" <<'STUB'
mode="${CLOUDSTRIKE_TEST_MODE-}"
header='utc_time,trial_id,cloud,scenario,case,operation,resource,identity,outcome'
detail='{\"probe_detail\": {\"case\": \"mock_case\", \"outcome\": \"DENY\"}}'
csv_json() {
    local out="$header\\r\\n" outcome
    for outcome in "$@"; do
        out="${out}2026-01-01T00:00:00+00:00,PILOT-secure,MOCK,read,mock_case,GetObject,mock://resource,mock-identity,$outcome\\r\\n"
    done
    printf '%s' "$out"
}
STUB

cat > "$stubs/aws" <<'STUB'
#!/usr/bin/env bash
. "$(dirname "${BASH_SOURCE[0]}")/mock-lib.sh"
[ "$mode" = AwsWarningOnStderr ] && echo 'mock CLI warning' >&2
case "${2-}" in
    send-command)
        [ "$mode" = SubmissionFailure ] && exit 1
        echo 'mock-command-id' ;;
    wait)
        [ "$mode" = RemoteFailure ] && exit 255
        exit 0 ;;
    get-command-invocation)
        case "$mode" in
            RemoteFailure) printf '{"Status":"Failed","ResponseCode":1,"StandardOutputContent":"%s","StandardErrorContent":"mock transport error"}\n' "$(csv_json DENY ERROR DENY)" ;;
            AwsMissingRow) printf '{"Status":"Success","ResponseCode":0,"StandardOutputContent":"%s","StandardErrorContent":"%s"}\n' "$(csv_json DENY ALLOW)" "$detail" ;;
            *) printf '{"Status":"Success","ResponseCode":0,"StandardOutputContent":"%s","StandardErrorContent":"%s"}\n' "$(csv_json DENY ALLOW DENY)" "$detail" ;;
        esac ;;
    *) echo 'Unexpected mocked AWS operation' >&2; exit 97 ;;
esac
STUB

cat > "$stubs/az" <<'STUB'
#!/usr/bin/env bash
. "$(dirname "${BASH_SOURCE[0]}")/mock-lib.sh"
case "$*" in
    *'python3 -u /opt/capstone/azure_probe.py '*) ;;
    *) echo 'Azure probe must run unbuffered (python3 -u)' >&2; exit 98 ;;
esac
reply() {
    printf '{"value":[{"code":"ProvisioningState/succeeded","message":"Enable succeeded: \\n[stdout]\\n%s\\n[stderr]\\n%s\\n"}]}\n' "$1" "$detail"
}
case "$mode" in
    AzureFailure) echo '{"error":"mock invocation failure"}'; exit 1 ;;
    AzureProbeError) reply "$(csv_json DENY ERROR DENY)" ;;
    AzureNoSections) echo '{"value":[{"code":"ProvisioningState/succeeded","message":"Enable succeeded with no script output"}]}' ;;
    *) echo 'mock CLI warning' >&2; reply "$(csv_json DENY ALLOW DENY)" ;;
esac
STUB
chmod +x "$stubs/terraform" "$stubs/aws" "$stubs/az"

# mode | cloud | whether the helper must stop with an error | files that must exist
cases=(
    'Success|AWS|0|stdout.csv probe.stderr.txt invocation.json'
    'AwsWarningOnStderr|AWS|0|stdout.csv probe.stderr.txt invocation.json'
    'SubmissionFailure|AWS|1|submit.stderr.txt'
    'RemoteFailure|AWS|1|stdout.csv probe.stderr.txt invocation.json'
    'AwsMissingRow|AWS|1|stdout.csv probe.stderr.txt invocation.json'
    'AzureSuccess|Azure|0|stdout.csv probe.stderr.txt invocation.json stdout-and-stderr.txt'
    'AzureProbeError|Azure|1|stdout.csv probe.stderr.txt invocation.json stdout-and-stderr.txt'
    'AzureNoSections|Azure|1|invocation.json stdout-and-stderr.txt'
    'AzureFailure|Azure|1|invocation.json'
    'TerraformFailure|AWS|1|'
)

for entry in "${cases[@]}"; do
    IFS='|' read -r mode cloud must_fail expected_files <<< "$entry"
    case_root="$test_root/$mode"
    PATH="$stubs:$PATH" CLOUDSTRIKE_TEST_MODE="$mode" TERRAFORM=terraform bash "$helper" \
        --cloud "$cloud" --scenario read --trial PILOT --state secure --evidence-dir "$case_root" \
        > "$test_root/$mode.out" 2> "$test_root/$mode.err"
    status=$?
    failed=0
    [ "$status" -ne 0 ] && failed=1
    [ "$failed" = "$must_fail" ] || die "Unexpected completion status: $mode; $(tail -n 1 "$test_root/$mode.err")"

    captures=()
    for candidate in "$case_root"/*/; do [ -d "$candidate" ] && captures+=("${candidate%/}"); done
    [ "${#captures[@]}" -eq 1 ] || die "Expected one retained attempt: $mode"
    folder="${captures[0]}"
    grep -q 'Capture ended UTC:' "$folder/capture.txt" || die "Missing completion timestamp: $mode"
    if [ "$failed" = 1 ]; then
        grep -q 'Capture helper failed' "$folder/capture.txt" || die "Missing failure marker: $mode"
    fi
    if [ "$cloud" = AWS ] && [ "$mode" != TerraformFailure ]; then
        grep -q 'python3 -u /opt/capstone/aws_probe\.py ' "$folder/ssm-parameters.json" ||
            die "AWS probe must run unbuffered (python3 -u): $mode"
    fi
    for name in $expected_files; do
        [ -f "$folder/$name" ] || die "Missing retained file $name: $mode"
    done
    case "$mode" in
        Success|AwsWarningOnStderr|AzureSuccess)
            rows="$(tr -d '\r' < "$folder/stdout.csv" | grep -c -E ',(ALLOW|DENY)$')"
            [ "$rows" -eq 3 ] || die "Expected three retained case rows: $mode"
            grep -q 'probe_detail' "$folder/probe.stderr.txt" || die "Missing probe detail: $mode" ;;
    esac
    if [ "$mode" = AwsWarningOnStderr ]; then
        grep -q 'mock CLI warning' "$folder/fetch.stderr.txt" || die "CLI warning was not retained: $mode"
    fi
    if [ "$mode" = AzureSuccess ]; then
        grep -q 'mock CLI warning' "$folder/invoke.stderr.txt" || die "CLI warning was not retained: $mode"
    fi

    file_count=0
    for file in "$folder"/*; do
        [ -f "$file" ] || continue
        [ "$(basename "$file")" = hashes.csv ] && continue
        file_count=$((file_count + 1))
        expected="\"$(sha256_of "$file" | tr 'a-f' 'A-F')\",\"$file\""
        grep -q -x -F -- "$expected" "$folder/hashes.csv" || die "Invalid capture hash: $mode"
    done
    hash_rows="$(($(wc -l < "$folder/hashes.csv") - 1))"
    [ "$hash_rows" -eq "$file_count" ] || die "Incomplete hashes: $mode"
    echo "PASS: $mode retains expected files, timestamp and verified hashes"
done
echo "Passed ${#cases[@]} offline capture-integrity checks (Bash helper). No cloud operations performed."
