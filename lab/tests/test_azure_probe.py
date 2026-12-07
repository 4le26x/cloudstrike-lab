"""Offline checks: request validity and evidence must distinguish deny from error."""

import base64
import csv
import io
import json
import sys
import unittest
import urllib.error
from contextlib import redirect_stderr
from email.message import Message
from email.utils import parsedate_to_datetime
from pathlib import Path
from unittest.mock import MagicMock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import azure_probe


def reply_headers(**values):
    headers = Message()
    for name, value in values.items():
        headers[name.replace("_", "-")] = value
    return headers


class AzureProbeTests(unittest.TestCase):
    def run_probe(self, method="GET", container="other", error=None, response=None):
        output = io.StringIO()
        diagnostics = io.StringIO()
        response = response or MagicMock()
        with patch.object(azure_probe.urllib.request, "urlopen", side_effect=error, return_value=response) as call:
            with redirect_stderr(diagnostics):
                failed = azure_probe.probe(
                    "labstorage123", "read", "T1-before", "identity", "case", method,
                    container, "document.txt", "secret-test-token", csv.writer(output),
                )
        return failed, next(csv.reader(io.StringIO(output.getvalue())))[-1], call, diagnostics.getvalue()

    @staticmethod
    def details(diagnostics):
        return [json.loads(line)["probe_detail"] for line in diagnostics.splitlines() if line.strip()]

    def test_success_has_required_date_header(self):
        failed, outcome, call, _ = self.run_probe()
        self.assertFalse(failed)
        self.assertEqual(outcome, "ALLOW")
        request = call.call_args.args[0]
        self.assertIsNotNone(parsedate_to_datetime(request.get_header("X-ms-date")).tzinfo)

    def test_only_permission_mismatch_is_denial(self):
        cases = ((403, "AuthorizationPermissionMismatch", "DENY"), (403, "AuthenticationFailed", "ERROR"), (403, "AuthorizationFailure", "ERROR"),
                 (403, "", "ERROR"), (404, "BlobNotFound", "ERROR"), (503, "ServerBusy", "ERROR"))
        for status, code, expected in cases:
            with self.subTest(status=status, code=code):
                headers = Message()
                headers["x-ms-error-code"] = code
                error = urllib.error.HTTPError("https://example.invalid", status, "Error", headers, None)
                failed, outcome, _, diagnostics = self.run_probe(error=error)
                self.assertEqual(outcome, expected)
                self.assertEqual(failed, expected == "ERROR")
                self.assertNotIn("secret-test-token", diagnostics)

    def test_network_failure_is_error(self):
        failed, outcome, _, _ = self.run_probe(error=urllib.error.URLError("unreachable"))
        self.assertTrue(failed)
        self.assertEqual(outcome, "ERROR")

    def test_reference_put_preserves_seed_bytes(self):
        _, _, call, _ = self.run_probe(method="PUT", container="reference")
        request = call.call_args.args[0]
        self.assertEqual(request.data, b"SYNTHETIC read-only reference\n")
        self.assertEqual(request.get_header("X-ms-blob-type"), "BlockBlob")
        # Without it urllib sends a form Content-Type that Azure would store on the fixture.
        self.assertEqual(request.get_header("Content-type"), "application/octet-stream")

    def test_transport_timeout_is_error(self):
        for error in (TimeoutError("timed out"), ConnectionResetError("reset")):
            with self.subTest(error=type(error).__name__):
                failed, outcome, _, _ = self.run_probe(error=error)
                self.assertTrue(failed)
                self.assertEqual(outcome, "ERROR")

    def test_denial_keeps_status_code_and_request_ids(self):
        headers = reply_headers(x_ms_error_code="AuthorizationPermissionMismatch", x_ms_request_id="service-request-1")
        error = urllib.error.HTTPError("https://example.invalid", 403, "Forbidden", headers, None)
        _, outcome, call, diagnostics = self.run_probe(error=error)
        detail = self.details(diagnostics)[0]
        self.assertEqual(outcome, "DENY")
        self.assertEqual((detail["outcome"], detail["http_status"], detail["x_ms_error_code"], detail["x_ms_request_id"]),
                         ("DENY", 403, "AuthorizationPermissionMismatch", "service-request-1"))
        sent = call.call_args.args[0].get_header("X-ms-client-request-id")
        self.assertTrue(sent)
        self.assertEqual(detail["x_ms_client_request_id"], sent)
        self.assertNotIn("secret-test-token", diagnostics)

    def test_success_keeps_blob_version(self):
        response = MagicMock()
        response.__enter__.return_value = response
        response.status = 201
        response.headers = reply_headers(x_ms_request_id="service-request-2", x_ms_version_id="2026-11-09T00:00:00.0000000Z")
        _, outcome, _, diagnostics = self.run_probe(method="PUT", container="reference", response=response)
        detail = self.details(diagnostics)[0]
        self.assertEqual(outcome, "ALLOW")
        self.assertEqual((detail["http_status"], detail["x_ms_version_id"]), (201, "2026-11-09T00:00:00.0000000Z"))
        self.assertNotIn("secret-test-token", diagnostics)

    def test_object_id_reads_only_the_oid_claim(self):
        claims = base64.urlsafe_b64encode(json.dumps({"oid": "mock-object-id", "appid": "mock-app"}).encode()).decode().rstrip("=")
        self.assertEqual(azure_probe.object_id(f"header.{claims}.signature"), "mock-object-id")
        for malformed in ("not-a-jwt", "a.b.c", "", None):
            with self.subTest(token=malformed):
                self.assertEqual(azure_probe.object_id(malformed), "unknown")


if __name__ == "__main__":
    unittest.main()
