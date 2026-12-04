# The two opt-in backups: off by default (no resources, null outputs), and what
# each builds when on.

mock_provider "azurerm" {
  # azurerm parses these IDs at plan, so the mocks must look like Resource
  # Manager IDs.
  mock_resource "azurerm_subnet" {
    defaults = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/telcoin-rg/providers/Microsoft.Network/virtualNetworks/telcoin-vnet/subnets/telcoin-hosts" }
  }
  mock_resource "azurerm_network_security_group" {
    defaults = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/telcoin-rg/providers/Microsoft.Network/networkSecurityGroups/telcoin-hosts-nsg" }
  }
  mock_resource "azurerm_public_ip" {
    defaults = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/telcoin-rg/providers/Microsoft.Network/publicIPAddresses/telcoin-ip" }
  }
  mock_resource "azurerm_network_interface" {
    defaults = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/telcoin-rg/providers/Microsoft.Network/networkInterfaces/telcoin-nic" }
  }
}

# Azure Bastion takes only a subnet named AzureBastionSubnet.
override_resource {
  target = azurerm_subnet.bastion
  values = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/telcoin-rg/providers/Microsoft.Network/virtualNetworks/telcoin-vnet/subnets/AzureBastionSubnet" }
}

override_resource {
  target = azurerm_public_ip.validator
  values = { ip_address = "203.0.113.10", id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/telcoin-rg/providers/Microsoft.Network/publicIPAddresses/telcoin-validator-ip" }
}

override_resource {
  target = azurerm_public_ip.gateway
  values = { ip_address = "203.0.113.20", id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/telcoin-rg/providers/Microsoft.Network/publicIPAddresses/telcoin-gateway-ip" }
}

override_resource {
  target = azurerm_resource_group.this
  values = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/telcoin-rg" }
}

override_resource {
  target = azurerm_managed_disk.data
  values = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/telcoin-rg/providers/Microsoft.Compute/disks/telcoin-validator-data" }
}

override_resource {
  target = azurerm_linux_virtual_machine.validator
  values = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/telcoin-rg/providers/Microsoft.Compute/virtualMachines/telcoin-validator" }
}

override_resource {
  target = azurerm_storage_account.node_keys
  values = { primary_blob_endpoint = "https://telcoinkeys123456.blob.core.windows.net/", id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/telcoin-rg/providers/Microsoft.Storage/storageAccounts/telcoinkeys123456" }
}

# The role assignments and the immutability policy take the container's
# Resource Manager ID as their scope.
override_resource {
  target = azurerm_storage_container.node_keys
  values = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/telcoin-rg/providers/Microsoft.Storage/storageAccounts/telcoinkeys123456/blobServices/default/containers/node-keys" }
}

override_resource {
  target = azurerm_resource_group.snapshots
  values = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/telcoin-snapshots" }
}

override_resource {
  target = azurerm_data_protection_backup_vault.data
  values = {
    id       = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/telcoin-rg/providers/Microsoft.DataProtection/backupVaults/telcoin-disk-backup"
    identity = { principal_id = "11111111-1111-1111-1111-111111111111", tenant_id = "22222222-2222-2222-2222-222222222222" }
  }
}

override_resource {
  target = azurerm_data_protection_backup_policy_disk.data
  values = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/telcoin-rg/providers/Microsoft.DataProtection/backupVaults/telcoin-disk-backup/backupPolicies/telcoin-data-daily" }
}

variables {
  admin_ssh_public_key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBERERERERERERERERERERERERERERERERERERERERER operator@example"
  admin_ssh_cidrs      = ["198.51.100.7/32"]
}

run "disabled_by_default" {
  command = plan

  assert {
    condition = (
      length(azurerm_storage_account.node_keys) == 0 &&
      length(azurerm_storage_container.node_keys) == 0 &&
      length(azurerm_storage_container_immutability_policy.node_keys) == 0 &&
      length(azurerm_role_definition.node_keys_writer) == 0 &&
      length(azurerm_role_assignment.node_keys_writer) == 0 &&
      length(azurerm_role_assignment.node_keys_reader) == 0
    )
    error_message = "With node_keys_backup off nothing of it exists."
  }

  assert {
    condition = (
      length(azurerm_resource_group.snapshots) == 0 &&
      length(azurerm_data_protection_backup_vault.data) == 0 &&
      length(azurerm_data_protection_backup_policy_disk.data) == 0 &&
      length(azurerm_data_protection_backup_instance_disk.data) == 0 &&
      length(azurerm_role_assignment.snapshots_disk_reader) == 0 &&
      length(azurerm_role_assignment.snapshots_rg_contributor) == 0
    )
    error_message = "With data_disk_snapshots off nothing of it exists."
  }

  assert {
    condition     = output.node_keys_backup == null && output.data_disk_snapshots == null
    error_message = "Both backup outputs are null while off."
  }
}

run "keys_backup_enabled" {
  command = plan

  variables {
    node_keys_backup = {
      enabled        = true
      writers        = ["00000000-0000-0000-0000-000000000001", "00000000-0000-0000-0000-000000000002"]
      readers        = ["00000000-0000-0000-0000-000000000003"]
      retention_days = 90
    }
  }

  assert {
    condition = (
      length(azurerm_storage_account.node_keys) == 1 &&
      azurerm_storage_account.node_keys[0].min_tls_version == "TLS1_2" &&
      !azurerm_storage_account.node_keys[0].allow_nested_items_to_be_public &&
      !azurerm_storage_account.node_keys[0].shared_access_key_enabled &&
      azurerm_storage_account.node_keys[0].https_traffic_only_enabled &&
      azurerm_storage_account.node_keys[0].blob_properties[0].versioning_enabled
    )
    error_message = "The account takes TLS 1.2 or later, no public blobs, no shared key, and versions its blobs."
  }

  assert {
    condition = (
      length(azurerm_storage_account.node_keys[0].name) >= 3 && length(azurerm_storage_account.node_keys[0].name) <= 24 &&
      can(regex("^[a-z0-9]+$", azurerm_storage_account.node_keys[0].name))
    )
    error_message = "The storage account name must be 3 to 24 lowercase letters and digits."
  }

  assert {
    condition = (
      azurerm_storage_container.node_keys[0].name == "node-keys" &&
      azurerm_storage_container.node_keys[0].container_access_type == "private" &&
      azurerm_storage_container_immutability_policy.node_keys[0].immutability_period_in_days == 90
    )
    error_message = "The container is private and holds a time-based retention policy of retention_days."
  }

  assert {
    condition = (
      length(azurerm_role_assignment.node_keys_writer) == 2 &&
      length(azurerm_role_assignment.node_keys_reader) == 1 &&
      azurerm_role_assignment.node_keys_reader["00000000-0000-0000-0000-000000000003"].role_definition_name == "Storage Blob Data Reader"
    )
    error_message = "Each writer and each reader gets one assignment, readers as Storage Blob Data Reader."
  }

  assert {
    condition = (
      toset(azurerm_role_definition.node_keys_writer[0].permissions[0].data_actions) == toset([
        "Microsoft.Storage/storageAccounts/blobServices/containers/blobs/write",
        "Microsoft.Storage/storageAccounts/blobServices/containers/blobs/add/action",
      ]) &&
      length(azurerm_role_definition.node_keys_writer[0].permissions[0].actions) == 0 &&
      length(coalesce(azurerm_role_definition.node_keys_writer[0].permissions[0].not_data_actions, [])) == 0
    )
    error_message = "The writers' role creates blobs and nothing else: no read, no delete."
  }

  assert {
    condition     = output.node_keys_backup == { location = "https://telcoinkeys123456.blob.core.windows.net/node-keys", key = null } && output.data_disk_snapshots == null
    error_message = "The output is the container's URL and a null key (Microsoft-managed encryption)."
  }

  assert {
    condition     = length(azurerm_linux_virtual_machine.validator.identity) == 0
    error_message = "The node VM gets no identity, so no storage permission."
  }
}

run "snapshots_enabled" {
  command = plan

  variables {
    data_disk_snapshots = { enabled = true, daily_retention = 7, monthly_retention = 0 }
  }

  assert {
    condition = (
      length(azurerm_data_protection_backup_vault.data) == 1 &&
      azurerm_data_protection_backup_vault.data[0].identity[0].type == "SystemAssigned" &&
      azurerm_data_protection_backup_policy_disk.data[0].default_retention_duration == "P7D" &&
      azurerm_data_protection_backup_policy_disk.data[0].backup_repeating_time_intervals == tolist(["R/2024-01-01T02:00:00+00:00/P1D"])
    )
    error_message = "The vault has a system-assigned identity, and its policy snapshots daily and keeps daily_retention days."
  }

  assert {
    condition = (
      azurerm_role_assignment.snapshots_disk_reader[0].role_definition_name == "Disk Backup Reader" &&
      azurerm_role_assignment.snapshots_disk_reader[0].scope == azurerm_managed_disk.data.id &&
      azurerm_role_assignment.snapshots_rg_contributor[0].role_definition_name == "Disk Snapshot Contributor" &&
      azurerm_role_assignment.snapshots_rg_contributor[0].scope == azurerm_resource_group.snapshots[0].id
    )
    error_message = "The vault reads the data disk and manages snapshots in the snapshot resource group, nothing wider."
  }

  assert {
    condition     = azurerm_data_protection_backup_instance_disk.data[0].disk_id == azurerm_managed_disk.data.id && azurerm_data_protection_backup_instance_disk.data[0].snapshot_resource_group_name == "telcoin-snapshots-rg"
    error_message = "The backup instance protects the data disk and snapshots into the snapshot resource group."
  }

  assert {
    condition     = output.data_disk_snapshots != null && output.node_keys_backup == null && length(azurerm_linux_virtual_machine.validator.identity) == 0
    error_message = "The output names the policy; the node VM carries no identity."
  }
}
