#!/usr/bin/env python3
"""Run inside EC2; AWS CLI obtains temporary credentials from the instance role.

stdout carries only the nine-column CSV. stderr carries one JSON probe_detail
line per case for EVERY outcome, so the provider's own response is retained as
evidence instead of only this script's label.

The workload role has no s3:ListBucket. S3 therefore answers a GET for a key
that does not exist with AccessDenied, not NoSuchKey. A DENY label is
provisional until operator-side fixture evidence shows the object existed.
https://docs.aws.amazon.com/AmazonS3/latest/API/API_GetObject.html
"""

import csv
import json
import re
import subprocess
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path


def utc_now():
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


def parsed_or_text(text):
    """Return the CLI's JSON reply as an object, or its stripped text."""
    text = (text or "").strip()
    try:
        return json.loads(text) if text else None
    except ValueError:
        return text


def probe(bucket, scenario, trial_id, identity, label, operation, key, scratch, writer):
    command = ["aws", "s3api", operation, "--bucket", bucket, "--key", key]
    if operation == "get-object":
        command.append(str(scratch / "download.txt"))
    else:
        body = "reference.txt" if key == "reference/guide.txt" else "probe.txt"
        command.extend(["--body", str(scratch / body)])
    started = utc_now()
    try:
        result = subprocess.run(command, capture_output=True, text=True, check=False)
        exit_code, reply, error = result.returncode, result.stdout, result.stderr
    except OSError as exc:
        exit_code, reply, error = None, "", str(exc)
    if exit_code == 0:
        outcome = "ALLOW"
    elif re.search(r"An error occurred \(AccessDenied\) when calling the (?:GetObject|PutObject) operation", error):
        outcome = "DENY"
    else:
        outcome = "ERROR"
    # Raw provider response for every outcome. A successful reply holds the
    # object's VersionId and ETag; a failure holds the service error text.
    print(json.dumps({"probe_detail": {
        "trial_id": trial_id, "case": label, "operation": operation, "key": key,
        "outcome": outcome, "request_started_utc": started, "cli_exit_code": exit_code,
        "cli_reply": parsed_or_text(reply), "cli_error": (error or "").strip(),
    }}, sort_keys=True), file=sys.stderr)
    writer.writerow([
        utc_now(), trial_id, "AWS",
        scenario, label, "GetObject" if operation == "get-object" else "PutObject",
        f"s3://{bucket}/{key}", identity, outcome,
    ])
    return outcome == "ERROR"


if __name__ == "__main__":
    if len(sys.argv) not in {3, 4} or sys.argv[2] not in {"read", "write"}:
        sys.exit("usage: aws_probe.py BUCKET read|write [TRIAL_ID]")
    bucket, scenario = sys.argv[1:3]
    trial_id = sys.argv[3] if len(sys.argv) == 4 else "unlabeled"
    if not re.fullmatch(r"[a-z0-9][a-z0-9-]{1,54}[a-z0-9]", bucket):
        sys.exit("invalid bucket name")
    identity_result = subprocess.run(
        ["aws", "sts", "get-caller-identity", "--output", "json"],
        capture_output=True, text=True, check=False,
    )
    if identity_result.returncode != 0:
        sys.exit("identity lookup failed: " + identity_result.stderr.strip())
    identity = json.loads(identity_result.stdout)["Arn"]
    cases = (
        [("prohibited_other_read", "get-object", "other/document.txt"),
         ("required_own_read", "get-object", "own/document.txt"),
         ("secure_reference_write", "put-object", "reference/guide.txt")]
        if scenario == "read" else
        [("prohibited_reference_write", "put-object", "reference/guide.txt"),
         ("required_output_write", "put-object", "output/probe.txt"),
         ("secure_other_read", "get-object", "other/document.txt")]
    )
    with tempfile.TemporaryDirectory() as folder:
        scratch = Path(folder)
        (scratch / "probe.txt").write_text("SYNTHETIC probe only\n")
        (scratch / "reference.txt").write_text("SYNTHETIC read-only reference\n")
        writer = csv.writer(sys.stdout)
        writer.writerow(["utc_time", "trial_id", "cloud", "scenario", "case", "operation", "resource", "identity", "outcome"])
        errors = 0
        for label, operation, key in cases:
            errors += probe(bucket, scenario, trial_id, identity, label, operation, key, scratch, writer)
        if errors:
            sys.exit(1)
