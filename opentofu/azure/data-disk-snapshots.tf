# Opt-in (data_disk_snapshots): Azure Backup for disks takes an incremental
# snapshot of the validator's data disk every day and keeps it daily_retention
# days. The snapshots go to a resource group of their own, which holds nothing
# else, so the vault's role there reaches nothing else. The node VM gets no
# permission and no identity.
#
# Azure Disk Backup keeps no monthly tier here (see the variable's refusal).
# The subscription needs the Microsoft.DataProtection resource provider
# registered.

resource "azurerm_resource_group" "snapshots" {
  count = var.data_disk_snapshots.enabled ? 1 : 0

  name     = "${var.name_prefix}-snapshots-rg"
  location = var.location
  tags     = local.tags
}

resource "azurerm_data_protection_backup_vault" "data" {
  count = var.data_disk_snapshots.enabled ? 1 : 0

  name                = "${var.name_prefix}-disk-backup"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
  datastore_type      = "VaultStore"
  redundancy          = "LocallyRedundant"
  tags                = local.tags

  identity {
    type = "SystemAssigned"
  }
}

resource "azurerm_data_protection_backup_policy_disk" "data" {
  count = var.data_disk_snapshots.enabled ? 1 : 0

  name                            = "${var.name_prefix}-data-daily"
  vault_id                        = azurerm_data_protection_backup_vault.data[0].id
  backup_repeating_time_intervals = ["R/2024-01-01T02:00:00+00:00/P1D"]
  default_retention_duration      = "P${var.data_disk_snapshots.daily_retention}D"
}

# The two roles Azure Disk Backup documents for the vault's identity: read the
# source disk, and create and delete snapshots in the snapshot resource group.
resource "azurerm_role_assignment" "snapshots_disk_reader" {
  count = var.data_disk_snapshots.enabled ? 1 : 0

  scope                = azurerm_managed_disk.data.id
  role_definition_name = "Disk Backup Reader"
  principal_id         = azurerm_data_protection_backup_vault.data[0].identity[0].principal_id
}

resource "azurerm_role_assignment" "snapshots_rg_contributor" {
  count = var.data_disk_snapshots.enabled ? 1 : 0

  scope                = azurerm_resource_group.snapshots[0].id
  role_definition_name = "Disk Snapshot Contributor"
  principal_id         = azurerm_data_protection_backup_vault.data[0].identity[0].principal_id
}

resource "azurerm_data_protection_backup_instance_disk" "data" {
  count = var.data_disk_snapshots.enabled ? 1 : 0

  name                         = "${local.vm_name.validator}-data"
  location                     = azurerm_resource_group.this.location
  vault_id                     = azurerm_data_protection_backup_vault.data[0].id
  disk_id                      = azurerm_managed_disk.data.id
  snapshot_resource_group_name = azurerm_resource_group.snapshots[0].name
  backup_policy_id             = azurerm_data_protection_backup_policy_disk.data[0].id

  depends_on = [azurerm_role_assignment.snapshots_disk_reader, azurerm_role_assignment.snapshots_rg_contributor]
}
