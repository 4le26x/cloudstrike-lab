# CONTROLLED BEFORE STATE: grant the Azure workload Reader on container other.
# AWS stays secure. Probe with -Cloud Azure -Scenario read -State before.
# From lab/: terraform plan -var-file=states/azure-excess-read.tfvars -out=before.tfplan
# Review/apply, capture three cases, then use states/secure.tfvars for the after.
enable_faults = true
aws_fault     = "none"
azure_fault   = "excess_read"
