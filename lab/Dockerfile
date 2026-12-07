# Optional OFFLINE unit-test runner. It is not the AWS/Azure measured workload.
# Official Python multi-platform image digest resolved on 2026-11-03.
FROM docker.io/library/python:3.13-slim-bookworm@sha256:281d39ff02e3b389401586134ff9e6572954687822a58055ec07a60ded4e0b7f
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1
WORKDIR /lab
# Allowlist only probe source/tests; no Terraform state, inputs, evidence or keys.
COPY scripts/aws_probe.py scripts/azure_probe.py ./scripts/
COPY tests/test_aws_probe.py tests/test_azure_probe.py ./tests/
USER 65532:65532
CMD ["python", "-m", "unittest", "discover", "-s", "tests", "-v"]
