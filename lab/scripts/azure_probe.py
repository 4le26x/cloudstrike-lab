#!/usr/bin/env python3
"""Run inside the Azure VM; use its managed identity, never an account key.

stdout carries only the nine-column CSV. stderr carries one JSON
probe_identity line and one JSON probe_detail line per case for EVERY outcome:
HTTP status, service error code, request IDs and blob version. The access
token is never written to either stream.
"""

import base64
import csv
import json
import sys
import urllib.error
import urllib.parse
import urllib.request
import uuid
from datetime import datetime, timezone
from email.utils import format_datetime


def utc_now():
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


def token():
    query = urllib.parse.urlencode({"api-version": "2018-02-01", "resource": "https://storage.azure.com/"})
    request = urllib.request.Request(
        f"http://169.254.169.254/metadata/identity/oauth2/token?{query}",
        headers={"Metadata": "true"},
    )
    with urllib.request.urlopen(request, timeout=10) as response:
        payload = json.load(response)
        return payload["access_token"], payload.get("client_id", "unknown-managed-identity")


def object_id(bearer):
    """Read the oid claim (the principal ID used by role assignments and by
    RequesterObjectId in StorageBlobLogs). Only that one claim is returned."""
    try:
        segment = bearer.split(".")[1]
        claims = json.loads(base64.urlsafe_b64decode(segment + "=" * (-len(segment) % 4)))
        value = claims.get("oid")
        return value if isinstance(value, str) else "unknown"
    except (AttributeError, IndexError, ValueError):
        return "unknown"


def header(headers, name):
    value = headers.get(name) if headers is not None else None
    return value if isinstance(value, str) else None


def probe(account, scenario, trial_id, identity, label, method, container, blob, bearer, writer):
    url = f"https://{account}.blob.core.windows.net/{container}/{blob}"
    client_request_id = str(uuid.uuid4())
    headers = {
        "Authorization": f"Bearer {bearer}",
        "x-ms-version": "2021-12-02",
        "x-ms-date": format_datetime(datetime.now(timezone.utc), usegmt=True),
        # Logged as ClientRequestId in StorageBlobLogs; links this row to its audit record.
        "x-ms-client-request-id": client_request_id,
    }
    data = None
    if method == "PUT":
        data = b"SYNTHETIC read-only reference\n" if container == "reference" else b"SYNTHETIC probe only\n"
        headers.update({"x-ms-blob-type": "BlockBlob", "Content-Type": "application/octet-stream"})
    request = urllib.request.Request(url, headers=headers, data=data, method=method)
    started = utc_now()
    status, service_code, reply_headers, transport_error = None, None, None, None
    try:
        with urllib.request.urlopen(request, timeout=20) as response:
            result = "ALLOW"
            status = getattr(response, "status", None)
            reply_headers = getattr(response, "headers", None)
    except urllib.error.HTTPError as error:
        status, reply_headers = error.code, error.headers
        service_code = error.headers.get("x-ms-error-code", "unknown")
        # A 403 can also mean invalid credentials or an account/network failure.
        result = "DENY" if error.code == 403 and service_code == "AuthorizationPermissionMismatch" else "ERROR"
    except urllib.error.URLError as error:
        result = "ERROR"
        transport_error = f"network request failed: {error.reason}"
    except (TimeoutError, OSError) as error:
        result = "ERROR"
        transport_error = f"transport failed: {type(error).__name__}"
    # Raw provider response for every outcome; headers only, never the token.
    print(json.dumps({"probe_detail": {
        "trial_id": trial_id, "case": label, "method": method, "container": container, "blob": blob,
        "outcome": result, "request_started_utc": started,
        "http_status": status if isinstance(status, int) else None,
        "x_ms_error_code": service_code,
        "x_ms_client_request_id": client_request_id,
        "x_ms_request_id": header(reply_headers, "x-ms-request-id"),
        "x_ms_version_id": header(reply_headers, "x-ms-version-id"),
        "etag": header(reply_headers, "ETag"),
        "transport_error": transport_error,
    }}, sort_keys=True), file=sys.stderr)
    writer.writerow([
        utc_now(), trial_id, "Azure",
        scenario, label, "GetBlob" if method == "GET" else "PutBlob", url, identity, result,
    ])
    return result.startswith("ERROR")


if __name__ == "__main__":
    if len(sys.argv) not in {3, 4} or sys.argv[2] not in {"read", "write"}:
        sys.exit("usage: azure_probe.py STORAGE_ACCOUNT read|write [TRIAL_ID]")
    account, scenario = sys.argv[1:3]
    trial_id = sys.argv[3] if len(sys.argv) == 4 else "unlabeled"
    if not account.isalnum() or not 3 <= len(account) <= 24:
        sys.exit("invalid storage account name")
    try:
        bearer, identity = token()
    except urllib.error.HTTPError as error:
        body = error.read().decode(errors="replace")[:500] if error.fp else ""
        sys.exit(f"managed identity token request failed: HTTP {error.code} {body}")
    except (urllib.error.URLError, TimeoutError, OSError, KeyError, ValueError) as error:
        sys.exit(f"managed identity token request failed: {type(error).__name__}: {error}")
    # The CSV identity column stays the client ID (RequesterAppId in the logs).
    print(json.dumps({"probe_identity": {"client_id": identity, "object_id": object_id(bearer)}}, sort_keys=True), file=sys.stderr)
    cases = (
        [("prohibited_other_read", "GET", "other", "document.txt"),
         ("required_own_read", "GET", "own", "document.txt"),
         ("secure_reference_write", "PUT", "reference", "document.txt")]
        if scenario == "read" else
        [("prohibited_reference_write", "PUT", "reference", "document.txt"),
         ("required_output_write", "PUT", "output", "probe.txt"),
         ("secure_other_read", "GET", "other", "document.txt")]
    )
    writer = csv.writer(sys.stdout)
    writer.writerow(["utc_time", "trial_id", "cloud", "scenario", "case", "operation", "resource", "identity", "outcome"])
    errors = 0
    for label, method, container, blob in cases:
        errors += probe(account, scenario, trial_id, identity, label, method, container, blob, bearer, writer)
    if errors:
        sys.exit(1)
