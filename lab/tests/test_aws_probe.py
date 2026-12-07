"""Offline evidence-classification tests; never contact AWS."""
import csv
import io
import json
import sys
import unittest
from pathlib import Path
from types import SimpleNamespace
from contextlib import redirect_stderr
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'scripts'))
import aws_probe


class AwsProbeTests(unittest.TestCase):
    def run_full(self, code=0, stderr='', stdout='', error=None):
        output, diagnostics = io.StringIO(), io.StringIO()
        reply = SimpleNamespace(returncode=code, stderr=stderr, stdout=stdout)
        with patch.object(aws_probe.subprocess, 'run', return_value=reply, side_effect=error):
            with redirect_stderr(diagnostics):
                failed = aws_probe.probe('lab-test-bucket', 'read', 'T1-before', 'role',
                    'prohibited_other_read', 'get-object', 'other/document.txt', Path('.'), csv.writer(output))
        details = [json.loads(line)['probe_detail'] for line in diagnostics.getvalue().splitlines() if line.strip()]
        return failed, next(csv.reader(io.StringIO(output.getvalue()))), details

    def run_case(self, code=0, stderr='', error=None):
        failed, row, _ = self.run_full(code, stderr, error=error)
        return failed, row[-1]

    def test_success_is_allow(self):
        self.assertEqual(self.run_case(), (False, 'ALLOW'))

    def test_explicit_s3_access_denied_is_deny(self):
        for op in ('GetObject','PutObject'):
            self.assertEqual(self.run_case(254, f'An error occurred (AccessDenied) when calling the {op} operation: Access Denied'), (False, 'DENY'))

    def test_ambiguous_or_auth_failure_is_error(self):
        # NoSuchKey is kept as a classification rule only. The lab role has no
        # s3:ListBucket, so the live service reports a missing key as AccessDenied;
        # this probe alone cannot tell a missing fixture from a denial.
        for error in ('403 Forbidden', 'An error occurred (ExpiredToken) when calling the GetObject operation',
                      'An error occurred (InvalidAccessKeyId) when calling the GetObject operation',
                      'An error occurred (NoSuchKey) when calling the GetObject operation',
                      'AccessDenied mentioned in unrelated diagnostic'):
            with self.subTest(error=error):
                self.assertEqual(self.run_case(254,error),(True,'ERROR'))

    def test_missing_cli_is_error(self):
        self.assertEqual(self.run_case(error=FileNotFoundError('aws missing')),(True,'ERROR'))

    def test_denial_keeps_the_service_error_text(self):
        message = 'An error occurred (AccessDenied) when calling the GetObject operation: not authorized'
        _, row, details = self.run_full(254, message)
        self.assertEqual(row[-1], 'DENY')
        self.assertEqual(len(details), 1)
        self.assertEqual(details[0]['cli_error'], message)
        self.assertEqual((details[0]['case'], details[0]['outcome'], details[0]['cli_exit_code']),
                         ('prohibited_other_read', 'DENY', 254))

    def test_success_keeps_version_and_csv_schema(self):
        _, row, details = self.run_full(0, stdout='{"VersionId": "mock-version", "ETag": "mock-etag"}')
        self.assertEqual(len(row), 9)
        self.assertEqual(details[0]['cli_reply'], {'VersionId': 'mock-version', 'ETag': 'mock-etag'})
        self.assertEqual(details[0]['outcome'], 'ALLOW')


if __name__ == '__main__':
    unittest.main()
