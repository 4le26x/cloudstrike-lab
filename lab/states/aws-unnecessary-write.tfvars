# CONTROLLED BEFORE STATE: grant the AWS workload reference/* PutObject access.
# Azure stays secure. Probe with -Cloud AWS -Scenario write -State before.
# From lab/: terraform plan -var-file=states/aws-unnecessary-write.tfvars -out=before.tfplan
# Review/apply, capture three cases, then use states/secure.tfvars for the after.
enable_faults = true
aws_fault     = "unnecessary_write"
azure_fault   = "none"
