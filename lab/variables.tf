# EDIT VALUES in your private terraform.tfvars, not in these variable definitions.
# Copy terraform.tfvars.example once; never paste access tokens or private keys.
# states/*.tfvars are explicit -var-file overrides, not separate Terraform states.
# Source: https://developer.hashicorp.com/terraform/language/values/variables

# Keep the region fixed after freezing the AMI and starting measured trials.
variable "aws_region" {
  type    = string
  default = "us-east-1"
}

# Image discovery, calculator inputs, and resource deployment must use this region.
variable "azure_location" {
  type    = string
  default = "eastus"
}

# Resolve an exact AL2023 x86_64 AMI in aws_region before the pilot; do not use
# a floating alias during comparisons or change the image inside a measured pair.
variable "aws_ami_id" {
  type        = string
  description = "Exact Amazon Linux 2023 x86_64 AMI ID in aws_region, frozen before paired trials."
  validation {
    condition     = can(regex("^ami-([0-9a-f]{8}|[0-9a-f]{17})$", var.aws_ami_id))
    error_message = "Provide the regional AL2023 AMI ID, not a latest-image alias."
  }
}

# Lab subnet zone: an Availability Zone ID (for example use1-az1) in aws_region
# that offers t3.micro. Resolve it before the pilot and freeze it with the AMI.
variable "aws_availability_zone_id" {
  type        = string
  description = "Availability Zone ID in aws_region that offers t3.micro, frozen before paired trials."
  validation {
    condition     = can(regex("^[a-z0-9]+-az[0-9]+$", var.aws_availability_zone_id))
    error_message = "Provide an Availability Zone ID such as use1-az1 that offers t3.micro, not a zone name."
  }
}

# Select an exact version for the publisher/offer/SKU fixed in azure.tf.
# Reuse it for the pilot and every trial deployment; "latest" is not accepted.
variable "azure_image_version" {
  type        = string
  description = "Exact Canonical Ubuntu 22_04-lts-gen2 image version, frozen before paired trials."
  validation {
    condition     = can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+$", var.azure_image_version))
    error_message = "Use an exact three-part image version; latest is not reproducible."
  }
}

# The dedicated AWS lab account. The provider refuses to plan or apply when the
# operator credentials belong to any other account. An account ID is not a secret,
# but keep it in your private terraform.tfvars with the other identifiers.
variable "aws_account_id" {
  type        = string
  description = "12-digit ID of the dedicated AWS lab account."
  validation {
    condition     = can(regex("^[0-9]{12}$", var.aws_account_id))
    error_message = "Provide the 12-digit AWS account ID of the dedicated lab account."
  }
}

# Your operator login and az account selection must point to this lab subscription.
variable "azure_subscription_id" {
  type        = string
  description = "Dedicated lab subscription ID."
}

# Choose a globally unique name; Terraform adds "-audit" for the second bucket.
variable "aws_bucket_name" {
  type        = string
  description = "Globally unique S3 bucket name, at most 56 characters to leave room for the audit suffix."
  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{1,54}[a-z0-9]$", var.aws_bucket_name)) && length(var.aws_bucket_name) <= 56
    error_message = "Use 3-56 lowercase letters, digits, or hyphens, beginning and ending with a letter or digit."
  }
}

# Use a globally unique lowercase alphanumeric name; no spaces or hyphens.
variable "azure_storage_account_name" {
  type        = string
  description = "Globally unique Azure storage account name."
  validation {
    condition     = can(regex("^[a-z0-9]{3,24}$", var.azure_storage_account_name))
    error_message = "Use 3-24 lowercase letters or digits."
  }
}

# Supply only the PUBLIC key text. Azure needs it for VM creation even though
# this lab blocks inbound SSH and uses Run Command to execute the workload probe.
variable "azure_admin_ssh_public_key" {
  type        = string
  description = "SSH public key required by Azure VM creation; no inbound SSH is opened."
  validation {
    condition     = can(regex("^(ssh-ed25519|ssh-rsa) ", var.azure_admin_ssh_public_key))
    error_message = "Provide an ssh-ed25519 or ssh-rsa public key."
  }
}

# Leave false in the base tfvars. Select the exact scenario filename listed
# in the guide only when taking a controlled before state.
variable "enable_faults" {
  type        = bool
  default     = false
  description = "Explicit opt-in to a scoped storage authorization fault."
}

# excess_read adds other/* GET; unnecessary_write adds reference/* PUT.
# states/secure.tfvars removes the extra grant; required permissions remain.
variable "aws_fault" {
  type    = string
  default = "none"
  validation {
    condition     = contains(["none", "excess_read", "unnecessary_write"], var.aws_fault)
    error_message = "Choose none, excess_read, or unnecessary_write."
  }
}

# excess_read grants Reader on other; unnecessary_write grants Contributor on
# reference. Contributor includes read/delete as well as write at that scope.
# Source: https://learn.microsoft.com/en-us/azure/role-based-access-control/built-in-roles/storage#storage-blob-data-contributor
variable "azure_fault" {
  type    = string
  default = "none"
  validation {
    condition     = contains(["none", "excess_read", "unnecessary_write"], var.azure_fault)
    error_message = "Choose none, excess_read, or unnecessary_write."
  }
}
