# CONTROLLED BEFORE STATE: grant the AWS workload other/* GetObject access.
# Azure stays secure. Probe with -Cloud AWS -Scenario read -State before.
# From lab/: terraform plan -var-file=states/aws-excess-read.tfvars -out=before.tfplan
# Review/apply, capture three cases, then use states/secure.tfvars for the after.
enable_faults = true
aws_fault     = "excess_read"
azure_fault   = "none"
