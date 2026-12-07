# SECURE / AFTER STATE: no optional fault policy or assignment in either cloud.
# Required workload access remains. This file is an input override, not tfstate.
# From lab/: terraform plan -var-file=states/secure.tfvars -out=secure.tfplan
# Review the plan, then apply the saved file; verify enforcement before probing.
enable_faults = false
aws_fault     = "none"
azure_fault   = "none"
