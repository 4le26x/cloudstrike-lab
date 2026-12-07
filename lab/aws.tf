# AWS DESIGN WALKTHROUGH (provider selected by .terraform.lock.hcl).
# Read network -> synthetic storage -> workload role -> VM -> audit delivery.
# Edit inputs in terraform.tfvars; select a scenario with one states/*.tfvars.
# Terraform evaluates this file together with azure.tf; both clouds share a state.

# The current operator account ID scopes the CloudTrail destination policy.
data "aws_caller_identity" "current" {}

locals {
  aws_trail_name = "capstone-storage-lab"
  aws_trail_arn  = "arn:aws:cloudtrail:${var.aws_region}:${data.aws_caller_identity.current.account_id}:trail/${local.aws_trail_name}"
}

# Isolated lab VPC; the route and VM public IP give outbound HTTPS only (no NAT, no inbound).
resource "aws_vpc" "lab" {
  cidr_block           = "10.20.0.0/16"
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = { Name = "capstone-storage-lab" }
}

resource "aws_internet_gateway" "lab" {
  vpc_id = aws_vpc.lab.id
}

# Subnet auto-assignment is off; aws_instance.workload explicitly requests its IP.
resource "aws_subnet" "lab" {
  vpc_id                  = aws_vpc.lab.id
  cidr_block              = "10.20.1.0/24"
  availability_zone_id    = var.aws_availability_zone_id
  map_public_ip_on_launch = false
  tags                    = { Name = "capstone-storage-lab" }
}

resource "aws_route_table" "lab" {
  vpc_id = aws_vpc.lab.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.lab.id
  }
}

resource "aws_route_table_association" "lab" {
  subnet_id      = aws_subnet.lab.id
  route_table_id = aws_route_table.lab.id
}

# No ingress rule: use SSM, not inbound SSH. Egress allows any destination on
# TCP 443; it is a port restriction, not an AWS-service-only destination filter.
resource "aws_security_group" "lab" {
  name_prefix = "capstone-storage-lab-"
  description = "No inbound traffic; HTTPS egress for SSM and object storage"
  vpc_id      = aws_vpc.lab.id
  ingress     = [] # explicit: Terraform keeps the group free of inbound rules

  egress {
    description = "HTTPS to AWS service endpoints"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# SYNTHETIC DATA ONLY. force_destroy permits bucket deletion even with objects.
# Export fixture/version evidence before teardown; the audit bucket is also erased.
resource "aws_s3_bucket" "data" {
  bucket        = var.aws_bucket_name
  force_destroy = true
}

resource "aws_s3_bucket" "audit" {
  bucket        = "${var.aws_bucket_name}-audit"
  force_destroy = true
}

# Apply public-access blocking to BOTH buckets. Their HTTPS service endpoints
# remain public endpoints; this configuration does not create private endpoints.
resource "aws_s3_bucket_public_access_block" "lab" {
  for_each                = { data = aws_s3_bucket.data.id, audit = aws_s3_bucket.audit.id }
  bucket                  = each.value
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Encrypt both buckets using S3-managed AES256 server-side encryption.
resource "aws_s3_bucket_server_side_encryption_configuration" "lab" {
  for_each = { data = aws_s3_bucket.data.id, audit = aws_s3_bucket.audit.id }
  bucket   = each.value
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# Retain object versions so a permitted same-byte reference PUT can be traced.
# A matching content hash alone does not show whether a new write was authorized.
resource "aws_s3_bucket_versioning" "data" {
  bucket = aws_s3_bucket.data.id
  versioning_configuration {
    status = "Enabled"
  }
  depends_on = [aws_s3_object.fixture] # seed first: S3 advises a 15-minute wait before writes
}

# Fixed fixture bytes and names are part of the registered experiment.
# Do not change/repair them silently between a scenario's before and after runs.
resource "aws_s3_object" "fixture" {
  for_each = {
    "own/document.txt"       = "SYNTHETIC own-department document\n"
    "other/document.txt"     = "SYNTHETIC other-department document\n"
    "reference/guide.txt"    = "SYNTHETIC read-only reference\n"
    "output/placeholder.txt" = "SYNTHETIC output placeholder\n"
  }
  bucket  = aws_s3_bucket.data.id
  key     = each.key
  content = each.value
}

# EC2 can assume this role. The instance profile below attaches it to the VM;
# probes inside the VM use that role, rather than the operator's credentials.
resource "aws_iam_role" "workload" {
  name = "capstone-storage-lab-workload"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

# Management-channel permission for SSM; the data policy below is separate.
resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.workload.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

# KEEP THIS POLICY during remediation: own/reference GET and output PUT are
# required business access. It does not grant other/* GET or reference/* PUT.
resource "aws_iam_role_policy" "required_access" {
  name = "required-object-access"
  role = aws_iam_role.workload.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject"]
        Resource = ["${aws_s3_bucket.data.arn}/own/*", "${aws_s3_bucket.data.arn}/reference/*"]
      },
      {
        Effect   = "Allow"
        Action   = ["s3:PutObject"]
        Resource = ["${aws_s3_bucket.data.arn}/output/*"]
      }
    ]
  })
}

# BEFORE STATE ONLY: count creates one extra policy for the chosen scenario.
# excess_read -> other/* GET; unnecessary_write -> reference/* PUT.
# Planning states/secure.tfvars should remove this policy without replacing
# the VM, identity, images, or fixtures. Investigate unrelated plan changes.
resource "aws_iam_role_policy" "fault" {
  count = var.enable_faults && var.aws_fault != "none" ? 1 : 0
  name  = "scoped-test-fault"
  role  = aws_iam_role.workload.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = var.aws_fault == "excess_read" ? ["s3:GetObject"] : ["s3:PutObject"]
      Resource = var.aws_fault == "excess_read" ? ["${aws_s3_bucket.data.arn}/other/*"] : ["${aws_s3_bucket.data.arn}/reference/*"]
    }]
  })
}

resource "aws_iam_instance_profile" "workload" {
  name = "capstone-storage-lab-workload"
  role = aws_iam_role.workload.name
}

# Frozen AMI plus t3.micro; public IP supports outbound service access and is
# billable. user_data installs the existing probe without embedding credentials.
# IMPORTANT: changing that embedded probe changes user_data and replaces EC2.
# Freeze probe code before paired trials; comments are intentionally OUTSIDE EOT.
# Source: https://registry.terraform.io/providers/hashicorp/aws/6.71.0/docs/resources/instance#user_data_replace_on_change
resource "aws_instance" "workload" {
  ami                         = var.aws_ami_id
  instance_type               = "t3.micro"
  subnet_id                   = aws_subnet.lab.id
  vpc_security_group_ids      = [aws_security_group.lab.id]
  associate_public_ip_address = true
  iam_instance_profile        = aws_iam_instance_profile.workload.name
  user_data_replace_on_change = true
  user_data                   = <<-EOT
    #!/bin/bash
    mkdir -p /opt/capstone
    printf '%s' '${base64encode(file("${path.module}/scripts/aws_probe.py"))}' | base64 -d > /opt/capstone/aws_probe.py
    chmod 0755 /opt/capstone/aws_probe.py
  EOT
  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
  }
  credit_specification {
    cpu_credits = "standard"
  }
  root_block_device {
    volume_type = "gp3"
    volume_size = 8
    encrypted   = true
  }
  tags       = { Name = "capstone-storage-lab-workload" }
  depends_on = [aws_iam_role_policy_attachment.ssm, aws_internet_gateway.lab] # destroy the public-IP VM before its gateway
}

# CloudTrail can check/write its destination only with the expected trail ARN
# and account-specific prefix. This does not give the workload access to audit data.
data "aws_iam_policy_document" "trail_bucket" {
  statement {
    sid       = "AWSCloudTrailAclCheck"
    actions   = ["s3:GetBucketAcl"]
    resources = [aws_s3_bucket.audit.arn]
    principals {
      type        = "Service"
      identifiers = ["cloudtrail.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceArn"
      values   = [local.aws_trail_arn]
    }
  }
  statement {
    sid       = "AWSCloudTrailWrite"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.audit.arn}/AWSLogs/${data.aws_caller_identity.current.account_id}/*"]
    principals {
      type        = "Service"
      identifiers = ["cloudtrail.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceArn"
      values   = [local.aws_trail_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "s3:x-amz-acl"
      values   = ["bucket-owner-full-control"]
    }
  }
}

resource "aws_s3_bucket_policy" "trail" {
  bucket     = aws_s3_bucket.audit.id
  policy     = data.aws_iam_policy_document.trail_bucket.json
  depends_on = [aws_s3_bucket_public_access_block.lab]
}

# Explicitly select S3 OBJECT DATA events for the data bucket; management-event
# history alone is not evidence of the GET/PUT probes. Export delivered log files.
# Source: https://docs.aws.amazon.com/awscloudtrail/latest/userguide/logging-data-events-with-cloudtrail.html
resource "aws_cloudtrail" "lab" {
  name                          = local.aws_trail_name
  s3_bucket_name                = aws_s3_bucket.audit.id
  include_global_service_events = false
  is_multi_region_trail         = false
  enable_log_file_validation    = true
  depends_on                    = [aws_s3_bucket_policy.trail]

  event_selector {
    read_write_type           = "All"
    include_management_events = true
    data_resource {
      type   = "AWS::S3::Object"
      values = ["${aws_s3_bucket.data.arn}/"]
    }
  }
}
