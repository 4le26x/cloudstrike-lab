# AZURE DESIGN WALKTHROUGH (provider selected by .terraform.lock.hcl).
# Read network -> managed-identity VM -> storage -> scoped RBAC -> diagnostics.
# Edit inputs in terraform.tfvars; run Terraform from lab/ for BOTH clouds.

# Fixed resource names assume a dedicated lab subscription without name conflicts.
resource "azurerm_resource_group" "lab" {
  name     = "rg-capstone-storage-lab"
  location = var.azure_location
}

resource "azurerm_virtual_network" "lab" {
  name                = "vnet-capstone-storage-lab"
  address_space       = ["10.30.0.0/16"]
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
}

resource "azurerm_subnet" "lab" {
  name                 = "snet-workload"
  resource_group_name  = azurerm_resource_group.lab.name
  virtual_network_name = azurerm_virtual_network.lab.name
  address_prefixes     = ["10.30.1.0/24"]
}

# This explicit inbound deny overrides default VNet/load-balancer allowances.
# No outbound rules are added here; Azure's default outbound rules still apply.
resource "azurerm_network_security_group" "lab" {
  name                = "nsg-capstone-storage-lab"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name

  # Override Azure's default VNet and load-balancer inbound allowances.
  security_rule {
    name                       = "deny-all-inbound"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "*"
    destination_address_prefix = "*"
  }
}

resource "azurerm_subnet_network_security_group_association" "lab" {
  subnet_id                 = azurerm_subnet.lab.id
  network_security_group_id = azurerm_network_security_group.lab.id
}

# Static public IP supports outbound connectivity; provisioned IPs can accrue
# charges even when the VM is deallocated. No inbound SSH rule is opened.
resource "azurerm_public_ip" "lab" {
  name                = "pip-capstone-storage-lab"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
  allocation_method   = "Static"
  sku                 = "Standard"
}

resource "azurerm_network_interface" "lab" {
  name                = "nic-capstone-storage-lab"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
  ip_configuration {
    name                          = "primary"
    subnet_id                     = azurerm_subnet.lab.id
    private_ip_address_allocation = "Dynamic"
    public_ip_address_id          = azurerm_public_ip.lab.id
  }
  depends_on = [azurerm_subnet_network_security_group_association.lab]
}

# The public key is a creation requirement; measurements use Azure Run Command.
# cloud-config installs azure_probe.py. Keep this payload/probe frozen during
# pairs; inspect any VM replacement or bootstrap change before measurements.
# The identity is system-assigned: rebuilding the VM produces a new principal.
resource "azurerm_linux_virtual_machine" "workload" {
  name                            = "vm-capstone-storage-lab"
  resource_group_name             = azurerm_resource_group.lab.name
  location                        = azurerm_resource_group.lab.location
  size                            = "Standard_B2ts_v2"
  admin_username                  = "labadmin"
  disable_password_authentication = true
  network_interface_ids           = [azurerm_network_interface.lab.id]
  custom_data = base64encode(<<-EOT
    #cloud-config
    write_files:
      - path: /opt/capstone/azure_probe.py
        permissions: '0755'
        encoding: b64
        content: ${base64encode(file("${path.module}/scripts/azure_probe.py"))}
    EOT
  )

  admin_ssh_key {
    username   = "labadmin"
    public_key = var.azure_admin_ssh_public_key
  }

  identity {
    type = "SystemAssigned"
  }

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "Standard_LRS"
  }

  source_image_reference {
    publisher = "Canonical"
    offer     = "0001-com-ubuntu-server-jammy"
    sku       = "22_04-lts-gen2"
    version   = var.azure_image_version
  }
}

# Non-anonymous containers, HTTPS, and Entra authorization. Shared Key is off;
# the operator/provider needs Blob data privileges to seed fixtures as well.
# Public HTTPS service endpoints remain enabled; these are not private endpoints.
# Source: https://registry.terraform.io/providers/hashicorp/azurerm/4.81.0/docs/resources/storage_account
resource "azurerm_storage_account" "lab" {
  name                            = var.azure_storage_account_name
  resource_group_name             = azurerm_resource_group.lab.name
  location                        = azurerm_resource_group.lab.location
  account_tier                    = "Standard"
  account_replication_type        = "LRS"
  account_kind                    = "StorageV2"
  min_tls_version                 = "TLS1_2"
  https_traffic_only_enabled      = true
  allow_nested_items_to_be_public = false
  shared_access_key_enabled       = false

  blob_properties {
    versioning_enabled = true
  }
}

# Separate containers allow per-container RBAC instead of account-wide grants.
resource "azurerm_storage_container" "lab" {
  for_each              = toset(["own", "other", "reference", "output"])
  name                  = each.key
  storage_account_id    = azurerm_storage_account.lab.id
  container_access_type = "private"
}

# Fixed seed bytes/names; the output container starts empty (required write adds probe.txt).
resource "azurerm_storage_blob" "fixture" {
  for_each = {
    own       = "SYNTHETIC own-department document\n"
    other     = "SYNTHETIC other-department document\n"
    reference = "SYNTHETIC read-only reference\n"
  }
  name                   = "document.txt"
  storage_account_name   = azurerm_storage_account.lab.name
  storage_container_name = azurerm_storage_container.lab[each.key].name
  type                   = "Block"
  source_content         = each.value
  content_md5            = md5(each.value) # equals the MD5 Azure stores after a same-byte PUT
}

# KEEP these required Reader grants on own/reference when removing a fault.
# principal_id is the VM identity's object ID, not the operator's user ID.
resource "azurerm_role_assignment" "required_read" {
  for_each                         = toset(["own", "reference"])
  scope                            = "${azurerm_storage_account.lab.id}/blobServices/default/containers/${each.key}"
  role_definition_name             = "Storage Blob Data Reader"
  principal_id                     = azurerm_linux_virtual_machine.workload.identity[0].principal_id
  principal_type                   = "ServicePrincipal"
  skip_service_principal_aad_check = true
  depends_on                       = [azurerm_storage_container.lab]
}

# Required output access is container-scoped. Contributor ALSO permits read and
# delete here; do not describe it as an action-level write-only permission.
# Source: https://learn.microsoft.com/en-us/azure/role-based-access-control/built-in-roles/storage#storage-blob-data-contributor
resource "azurerm_role_assignment" "required_write" {
  scope                            = "${azurerm_storage_account.lab.id}/blobServices/default/containers/output"
  role_definition_name             = "Storage Blob Data Contributor"
  principal_id                     = azurerm_linux_virtual_machine.workload.identity[0].principal_id
  principal_type                   = "ServicePrincipal"
  skip_service_principal_aad_check = true
  depends_on                       = [azurerm_storage_container.lab]
}

# BEFORE STATE ONLY: add Reader on other OR Contributor on reference.
# Remediation selects states/secure.tfvars to remove this extra assignment;
# required_read/required_write remain. Wait for observed RBAC readiness before
# probing; removing an assignment is not proof that enforcement has propagated.
# Source: https://registry.terraform.io/providers/hashicorp/azurerm/4.81.0/docs/resources/role_assignment
resource "azurerm_role_assignment" "fault" {
  count                            = var.enable_faults && var.azure_fault != "none" ? 1 : 0
  scope                            = "${azurerm_storage_account.lab.id}/blobServices/default/containers/${var.azure_fault == "excess_read" ? "other" : "reference"}"
  role_definition_name             = var.azure_fault == "excess_read" ? "Storage Blob Data Reader" : "Storage Blob Data Contributor"
  principal_id                     = azurerm_linux_virtual_machine.workload.identity[0].principal_id
  principal_type                   = "ServicePrincipal"
  skip_service_principal_aad_check = true
  depends_on                       = [azurerm_storage_container.lab]
}

# Audit ingestion/retention can generate charges. Export needed records before
# every teardown instead of relying on the workspace as the evidence backup.
resource "azurerm_log_analytics_workspace" "lab" {
  name                = "log-capstone-storage-lab"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
  sku                 = "PerGB2018"
  retention_in_days   = 30
}

# Route Blob read/write/delete resource logs to the StorageBlobLogs table.
# Correlate them with probe UTC/resource/action and saved identity mappings;
# missing logs are an evidence gap, not a successful or denied operation.
resource "azurerm_monitor_diagnostic_setting" "blob" {
  name                       = "blob-data-events"
  target_resource_id         = "${azurerm_storage_account.lab.id}/blobServices/default"
  log_analytics_workspace_id = azurerm_log_analytics_workspace.lab.id

  enabled_log { category = "StorageRead" }
  enabled_log { category = "StorageWrite" }
  enabled_log { category = "StorageDelete" }
}
