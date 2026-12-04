# Opt-in (node_keys_backup): a container in your own subscription for the
# node-keys/ archives you upload from a workstation. The node VM is given no
# access to it and carries no identity.
#
# Encryption is Microsoft-managed: a customer-managed key would need a key
# vault, a purge-protected key and an identity for the account, which this
# root does not build, so the output's key is null.
#
# The account takes no shared key and no anonymous access, versions its blobs,
# keeps a deleted blob restorable for 7 days, and the container holds a
# time-based retention policy of retention_days. The policy is left unlocked:
# you can lengthen, shorten or remove it. Lock it yourself once the period is
# final; a locked policy cannot be shortened.
#
# Azure has no built-in role that creates blobs without reading or deleting
# them, so writers get a custom one, below, scoped to the container: Put Blob
# and its block and append forms only. While the retention policy holds, an
# existing blob cannot be overwritten or deleted by anyone.

locals {
  # Lowercase letters and digits, 3 to 24 characters, unique in Azure: the
  # prefix, then a few characters of a hash of the resource group's ID.
  node_keys_account = "${substr(replace(var.name_prefix, "-", ""), 0, 14)}keys${substr(sha256(azurerm_resource_group.this.id), 0, 6)}"
}

resource "azurerm_storage_account" "node_keys" {
  count = var.node_keys_backup.enabled ? 1 : 0

  name                             = local.node_keys_account
  resource_group_name              = azurerm_resource_group.this.name
  location                         = azurerm_resource_group.this.location
  account_kind                     = "StorageV2"
  account_tier                     = "Standard"
  account_replication_type         = "ZRS"
  min_tls_version                  = "TLS1_2"
  https_traffic_only_enabled       = true
  allow_nested_items_to_be_public  = false
  shared_access_key_enabled        = false
  default_to_oauth_authentication  = true
  cross_tenant_replication_enabled = false
  tags                             = local.tags

  blob_properties {
    versioning_enabled = true

    delete_retention_policy {
      days = 7
    }
  }

  # The archives are the only copy of node keys the operator chose to keep.
  lifecycle {
    prevent_destroy = true
  }
}

# Created through the Azure Resource Manager, which works with shared key
# access off. With storage_account_id set, its id is the Resource Manager ID.
resource "azurerm_storage_container" "node_keys" {
  count = var.node_keys_backup.enabled ? 1 : 0

  name                  = "node-keys"
  storage_account_id    = azurerm_storage_account.node_keys[0].id
  container_access_type = "private"
}

resource "azurerm_storage_container_immutability_policy" "node_keys" {
  count = var.node_keys_backup.enabled ? 1 : 0

  storage_container_resource_manager_id = azurerm_storage_container.node_keys[0].id
  immutability_period_in_days           = var.node_keys_backup.retention_days
}

# Custom role definitions are assignable at a resource group, not a container.
resource "azurerm_role_definition" "node_keys_writer" {
  count = var.node_keys_backup.enabled ? 1 : 0

  name        = "${local.node_keys_account}-writer"
  scope       = azurerm_resource_group.this.id
  description = "Adds blobs to the node-keys container; cannot list, read or delete them."

  permissions {
    actions = []
    data_actions = [
      "Microsoft.Storage/storageAccounts/blobServices/containers/blobs/write",
      "Microsoft.Storage/storageAccounts/blobServices/containers/blobs/add/action",
    ]
  }

  assignable_scopes = [azurerm_resource_group.this.id]
}

resource "azurerm_role_assignment" "node_keys_writer" {
  for_each = var.node_keys_backup.enabled ? toset(var.node_keys_backup.writers) : toset([])

  scope              = azurerm_storage_container.node_keys[0].id
  role_definition_id = azurerm_role_definition.node_keys_writer[0].role_definition_resource_id
  principal_id       = each.value
}

resource "azurerm_role_assignment" "node_keys_reader" {
  for_each = var.node_keys_backup.enabled ? toset(var.node_keys_backup.readers) : toset([])

  scope                = azurerm_storage_container.node_keys[0].id
  role_definition_name = "Storage Blob Data Reader"
  principal_id         = each.value
}
