# CONTROLLED BEFORE STATE: grant Azure Contributor on container reference.
# AWS stays secure. Probe with -Cloud Azure -Scenario write -State before.
# Contributor also allows read/delete; measure only the registered reference PUT.
# From lab/: terraform plan -var-file=states/azure-unnecessary-write.tfvars -out=before.tfplan
# Review/apply, capture three cases, then use states/secure.tfvars for the after.
enable_faults = true
aws_fault     = "none"
azure_fault   = "unnecessary_write"
