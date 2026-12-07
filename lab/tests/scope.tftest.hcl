# Plan-only source checks, NOT measured cloud trials. Run with Terraform 1.17.2.
# Both provider names are mocked, so these runs need no cloud login or resources.
# https://developer.hashicorp.com/terraform/language/tests/mocking
mock_provider "aws" {
  override_during = plan
  mock_resource "aws_s3_bucket" {
    defaults = { arn = "arn:aws:s3:::mock-capstone-data" }
  }
}

mock_provider "azurerm" {
  override_during = plan
  mock_resource "azurerm_storage_account" {
    defaults = {
      id = "/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/rg-capstone-storage-lab/providers/Microsoft.Storage/storageAccounts/mockcapstone"
    }
  }
}

# Deliberately synthetic inputs; never copy these values into deployment tfvars.
variables {
  aws_account_id             = "111111111111"
  aws_ami_id                 = "ami-0123456789abcdef0"
  aws_availability_zone_id   = "use1-az1"
  azure_image_version        = "22.04.202610010"
  azure_subscription_id      = "11111111-1111-1111-1111-111111111111"
  aws_bucket_name            = "mock-capstone-data"
  azure_storage_account_name = "mockcapstone"
  # Public test key only; its generated private key was immediately discarded.
  azure_admin_ssh_public_key = "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQC2T0WbIwUjcR9+bx2/QcDvdlQAczppGy3hQk7a6OAzGJyAhE9RQbpfh3u+6QKV27/fwSKifFIF5S7dIYvSR9seA34Ic0ViccmUgunno9h84yfqsa/Ke0XL9yDUz0vHslyAKpoVqNsagEKApcVT0+pzpLZr/poO4Xp4PEE6VZX1OmF4nq9fLqrKiIZDms4JXIp5NdAOaUjp2Gn+ACX3XdgZWAyMfbLpmS6U+CpwsWmFzOLechxbeHxFOGz8IJblC5qlCoYCI/vSxjm87K8SuHiEiT/g71/U11bAsATIwDLSG9lrs6gdj2QbO5H8DXvP9XMkRjWv7t2UynMof/DA+eNv mock-test-only"
}

run "secure_defaults" {
  command = plan
  assert {
    condition     = length(aws_iam_role_policy.fault) == 0 && length(azurerm_role_assignment.fault) == 0
    error_message = "Secure defaults must create no intentional fault grants."
  }
  assert {
    condition = (
      length(jsondecode(aws_iam_role_policy.required_access.policy).Statement) == 2 &&
      jsondecode(aws_iam_role_policy.required_access.policy).Statement[0].Action == ["s3:GetObject"] &&
      toset(jsondecode(aws_iam_role_policy.required_access.policy).Statement[0].Resource) == toset(["arn:aws:s3:::mock-capstone-data/own/*", "arn:aws:s3:::mock-capstone-data/reference/*"]) &&
      jsondecode(aws_iam_role_policy.required_access.policy).Statement[1].Action == ["s3:PutObject"] &&
      jsondecode(aws_iam_role_policy.required_access.policy).Statement[1].Resource == ["arn:aws:s3:::mock-capstone-data/output/*"]
    )
    error_message = "Required AWS grants must preserve only registered read/write scopes."
  }
  assert {
    condition = (
      toset(keys(azurerm_role_assignment.required_read)) == toset(["own", "reference"]) &&
      alltrue([for name, grant in azurerm_role_assignment.required_read : grant.role_definition_name == "Storage Blob Data Reader" && endswith(grant.scope, "/containers/${name}")]) &&
      azurerm_role_assignment.required_write.role_definition_name == "Storage Blob Data Contributor" &&
      endswith(azurerm_role_assignment.required_write.scope, "/containers/output")
    )
    error_message = "Required Azure grants must remain container-scoped."
  }
  assert {
    condition = (
      aws_instance.workload.metadata_options[0].http_tokens == "required" &&
      aws_instance.workload.root_block_device[0].encrypted &&
      toset(keys(aws_s3_bucket_public_access_block.lab)) == toset(["data", "audit"]) &&
      alltrue([for block in aws_s3_bucket_public_access_block.lab : block.block_public_acls && block.block_public_policy && block.ignore_public_acls && block.restrict_public_buckets]) &&
      !azurerm_storage_account.lab.shared_access_key_enabled &&
      !azurerm_storage_account.lab.allow_nested_items_to_be_public &&
      azurerm_linux_virtual_machine.workload.identity[0].type == "SystemAssigned"
    )
    error_message = "The lab must retain workload-identity and storage safeguards."
  }
  assert {
    condition = (
      aws_s3_object.fixture["reference/guide.txt"].content == "SYNTHETIC read-only reference\n" &&
      azurerm_storage_blob.fixture["reference"].source_content == "SYNTHETIC read-only reference\n" &&
      azurerm_storage_blob.fixture["reference"].content_md5 == md5("SYNTHETIC read-only reference\n") &&
      aws_subnet.lab.availability_zone_id == "use1-az1"
    )
    error_message = "Reference fixtures must keep the probe bytes and pinned MD5; the subnet must use the frozen AZ ID."
  }
  # Network boundary as declared in the source: no inbound allowance on either VM network.
  assert {
    condition = (
      length(aws_security_group.lab.ingress) == 0 &&
      length(aws_security_group.lab.egress) == 1 &&
      alltrue([for rule in aws_security_group.lab.egress : rule.protocol == "tcp" && rule.from_port == 443 && rule.to_port == 443]) &&
      length(azurerm_network_security_group.lab.security_rule) == 1 &&
      alltrue([for rule in azurerm_network_security_group.lab.security_rule : rule.direction == "Inbound" && rule.access == "Deny" && rule.protocol == "*" && rule.source_address_prefix == "*" && rule.destination_port_range == "*"]) &&
      azurerm_storage_account.lab.https_traffic_only_enabled &&
      azurerm_storage_account.lab.min_tls_version == "TLS1_2"
    )
    error_message = "Neither VM network may gain an inbound allowance; AWS egress stays TCP 443 only and Blob storage stays HTTPS-only."
  }
  # Fixture versioning and the audit sources the evidence exports depend on.
  assert {
    condition = (
      aws_s3_bucket_versioning.data.versioning_configuration[0].status == "Enabled" &&
      azurerm_storage_account.lab.blob_properties[0].versioning_enabled &&
      aws_cloudtrail.lab.enable_log_file_validation &&
      aws_cloudtrail.lab.event_selector[0].read_write_type == "All" &&
      aws_cloudtrail.lab.event_selector[0].data_resource[0].type == "AWS::S3::Object" &&
      aws_cloudtrail.lab.event_selector[0].data_resource[0].values == tolist(["arn:aws:s3:::mock-capstone-data/"]) &&
      endswith(azurerm_monitor_diagnostic_setting.blob.target_resource_id, "/blobServices/default") &&
      toset([for log in azurerm_monitor_diagnostic_setting.blob.enabled_log : log.category]) == toset(["StorageRead", "StorageWrite", "StorageDelete"])
    )
    error_message = "Fixture versioning, S3 object data events and the three Blob log categories must stay configured."
  }
}

run "aws_excess_read" {
  command = plan
  variables {
    enable_faults = true
    aws_fault     = "excess_read"
  }
  assert {
    condition = (
      length(aws_iam_role_policy.fault) == 1 && length(azurerm_role_assignment.fault) == 0 &&
      jsondecode(aws_iam_role_policy.fault[0].policy).Statement[0].Action == ["s3:GetObject"] &&
      jsondecode(aws_iam_role_policy.fault[0].policy).Statement[0].Resource == ["arn:aws:s3:::mock-capstone-data/other/*"]
    )
    error_message = "AWS read fault must grant only the intended other-prefix read."
  }
}

run "aws_unnecessary_write" {
  command = plan
  variables {
    enable_faults = true
    aws_fault     = "unnecessary_write"
  }
  assert {
    condition = (
      length(aws_iam_role_policy.fault) == 1 && length(azurerm_role_assignment.fault) == 0 &&
      jsondecode(aws_iam_role_policy.fault[0].policy).Statement[0].Action == ["s3:PutObject"] &&
      jsondecode(aws_iam_role_policy.fault[0].policy).Statement[0].Resource == ["arn:aws:s3:::mock-capstone-data/reference/*"]
    )
    error_message = "AWS write fault must grant only the intended reference-prefix write."
  }
}

run "azure_excess_read" {
  command = plan
  variables {
    enable_faults = true
    azure_fault   = "excess_read"
  }
  assert {
    condition = (
      length(aws_iam_role_policy.fault) == 0 && length(azurerm_role_assignment.fault) == 1 &&
      azurerm_role_assignment.fault[0].role_definition_name == "Storage Blob Data Reader" &&
      endswith(azurerm_role_assignment.fault[0].scope, "/containers/other")
    )
    error_message = "Azure read fault must remain Reader on the other container."
  }
}

run "azure_unnecessary_write" {
  command = plan
  variables {
    enable_faults = true
    azure_fault   = "unnecessary_write"
  }
  assert {
    condition = (
      length(aws_iam_role_policy.fault) == 0 && length(azurerm_role_assignment.fault) == 1 &&
      azurerm_role_assignment.fault[0].role_definition_name == "Storage Blob Data Contributor" &&
      endswith(azurerm_role_assignment.fault[0].scope, "/containers/reference")
    )
    error_message = "Azure write fault must remain Contributor on the reference container."
  }
}

run "reject_simultaneous_cloud_faults" {
  command = plan
  variables {
    enable_faults = true
    aws_fault     = "excess_read"
    azure_fault   = "excess_read"
  }
  expect_failures = [terraform_data.fault_guard]
}

run "reject_fault_without_opt_in" {
  command = plan
  variables { aws_fault = "unnecessary_write" }
  expect_failures = [terraform_data.fault_guard]
}

run "reject_empty_fault_opt_in" {
  command = plan
  variables { enable_faults = true }
  expect_failures = [terraform_data.fault_guard]
}
