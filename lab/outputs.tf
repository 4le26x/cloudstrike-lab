# Read after apply with: terraform output
# Read one simple string with: terraform output -raw aws_instance_id
# The capture helper uses these IDs to target the deployed workload, not your PC.
# Outputs identify configuration/state; they do not prove live access or a test pass.
# Keep identifiers and state private; redact submission copies of evidence.
# Source: https://developer.hashicorp.com/terraform/cli/commands/output

output "aws_region" {
  value = var.aws_region
}

output "aws_instance_id" {
  value = aws_instance.workload.id
}

# Retain these exact inputs in the freeze record and compare them after rebuilding.
output "workload_images" {
  value = {
    aws_ami_id          = var.aws_ami_id
    azure_image_version = var.azure_image_version
  }
}

output "aws_data_bucket" {
  value = aws_s3_bucket.data.id
}

# Export CloudTrail evidence from this bucket BEFORE destroy deletes its objects.
output "aws_audit_bucket" {
  value = aws_s3_bucket.audit.id
}

output "azure_resource_group" {
  value = azurerm_resource_group.lab.name
}

output "azure_vm_name" {
  value = azurerm_linux_virtual_machine.workload.name
}

output "azure_storage_account" {
  value = azurerm_storage_account.lab.name
}

# terraform output active_faults reports the last applied values, not a pending
# plan or a new -var-file choice. Inspect plan, apply, then verify enforcement.
output "active_faults" {
  value = {
    aws   = var.enable_faults ? var.aws_fault : "none"
    azure = var.enable_faults ? var.azure_fault : "none"
  }
}
