# START HERE: read "Terraform Beginner Guide.txt", then variables.tf and the
# terraform.tfvars.example file. Run Terraform from this lab directory.
# All top-level .tf files form ONE configuration; do not run aws.tf or azure.tf.
# Source: https://developer.hashicorp.com/terraform/language/files

terraform {
  # The CLI must satisfy this constraint. Keep .terraform.lock.hcl to reuse
  # the selected provider versions/checksums; avoid init -upgrade during trials.
  # Pinned to the tested 1.17 patch series; the mocked tests were last run on 1.17.2.
  required_version = "~> 1.17.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    azurerm = {
      source  = "hashicorp/azurerm"
      version = ">= 4.64.0, < 5.0.0"
    }
  }
}

provider "aws" {
  # Uses the operator's existing AWS CLI/environment credentials to provision.
  # This operator identity is different from the EC2 role used by the probes.
  # allowed_account_ids stops a plan made with credentials for any other account.
  # Source: https://registry.terraform.io/providers/hashicorp/aws/6.71.0/docs (argument reference)
  region              = var.aws_region
  allowed_account_ids = [var.aws_account_id]
}

provider "azurerm" {
  # Provision into your dedicated subscription using the operator login.
  # Entra data authentication is required because Shared Key is disabled below.
  # The operator needs Blob data access separately from resource-management rights.
  subscription_id     = var.azure_subscription_id
  storage_use_azuread = true
  features {
    # Destroy purges the Log Analytics workspace instead of soft-deleting it.
    # A soft-deleted workspace keeps its name reserved for 14 days and is
    # recovered WITH its old logs when the same name is created again, so the
    # next session's rebuild would not start from an empty audit destination.
    # EXPORT StorageBlobLogs evidence BEFORE destroy: a purge cannot be undone.
    # Source: https://learn.microsoft.com/en-us/azure/azure-monitor/logs/delete-workspace
    log_analytics_workspace {
      permanently_delete_on_destroy = true
    }
  }
}

# A scenario file overrides only these three switches. The guard accepts either
# false/none/none or true with exactly one cloud selecting a fault.
# It rejects mixed-cloud baselines; keep all cases/fixtures unchanged within pairs.
# Source: https://developer.hashicorp.com/terraform/language/meta-arguments/lifecycle#precondition
resource "terraform_data" "fault_guard" {
  input = [var.enable_faults, var.aws_fault, var.azure_fault]
  lifecycle {
    precondition {
      condition = (
        (!var.enable_faults && var.aws_fault == "none" && var.azure_fault == "none") ||
        (var.enable_faults && ((var.aws_fault != "none") != (var.azure_fault != "none")))
      )
      error_message = "Use no faults, or opt in to exactly one AWS or Azure fault at a time."
    }
  }
}
