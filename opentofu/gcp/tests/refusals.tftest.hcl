# Inputs the root refuses at plan, before anything is created.

mock_provider "google" {

  override_data {
    target = data.google_compute_image.ubuntu
    values = { self_link = "https://www.googleapis.com/compute/v1/projects/ubuntu-os-cloud/global/images/ubuntu-2604-lts-amd64-v20261101" }
  }

  # An override gives each machine type every attribute; the root reads only
  # name, guest_cpus and memory_mb.
  override_data {
    target = data.google_compute_machine_types.validator
    values = { machine_types = [{ name = "c3-standard-8", guest_cpus = 8, memory_mb = 32768, accelerators = [], architecture = "", deprecated = [], description = "", is_shared_cpus = false, maximum_persistent_disks = 0, maximum_persistent_disks_size_gb = 0, self_link = "" }] }
  }

  override_resource {
    target = google_compute_address.validator_public
    values = { address = "203.0.113.10" }
  }

  override_resource {
    target = google_compute_address.gateway_public
    values = { address = "203.0.113.20" }
  }
}

variables {
  project = "tn-test-project"
}

run "bad_network" {
  command = plan

  variables {
    network = "devnet"
  }

  expect_failures = [var.network]
}

run "public_subnet" {
  command = plan

  variables {
    vpc_cidr    = "10.42.0.0/16"
    subnet_cidr = "203.0.113.0/24"
  }

  expect_failures = [var.subnet_cidr]
}

run "public_vpc" {
  command = plan

  variables {
    vpc_cidr    = "198.18.0.0/15"
    subnet_cidr = "10.42.1.0/24"
  }

  expect_failures = [var.vpc_cidr]
}

run "subnet_outside_vpc" {
  command = plan

  variables {
    subnet_cidr = "10.43.1.0/24"
  }

  expect_failures = [var.subnet_cidr]
}

run "subnet_too_small" {
  command = plan

  variables {
    subnet_cidr = "10.42.1.0/28"
  }

  expect_failures = [var.subnet_cidr]
}

run "bad_admin_cidr" {
  command = plan

  variables {
    admin_ssh_cidrs = ["198.51.100.7"]
  }

  expect_failures = [var.admin_ssh_cidrs]
}

run "no_access_route" {
  command = plan

  variables {
    enable_iap      = false
    admin_ssh_cidrs = []
  }

  expect_failures = [var.enable_iap]
}

run "bad_admin_member" {
  command = plan

  variables {
    admin_members = ["ops@example.org"]
  }

  expect_failures = [var.admin_members]
}

run "four_cores_on_mainnet" {
  command = plan

  variables {
    network                 = "mainnet"
    validator_instance_type = "c3-standard-8"
  }

  expect_failures = [google_compute_instance.validator]
}

# The floor is the node scripts' own, 8 cores and 32 GiB, in vCPUs here.
run "mainnet_under_32_gib" {
  command = plan

  variables {
    network = "mainnet"
  }

  override_data {
    target = data.google_compute_machine_types.validator
    values = { machine_types = [{ name = "c3d-standard-16", guest_cpus = 16, memory_mb = 31744, accelerators = [], architecture = "", deprecated = [], description = "", is_shared_cpus = false, maximum_persistent_disks = 0, maximum_persistent_disks_size_gb = 0, self_link = "" }] }
  }

  expect_failures = [google_compute_instance.validator]
}

run "mainnet_32_gib" {
  command = plan

  variables {
    network = "mainnet"
  }

  override_data {
    target = data.google_compute_machine_types.validator
    values = { machine_types = [{ name = "c3d-standard-16", guest_cpus = 16, memory_mb = 32768, accelerators = [], architecture = "", deprecated = [], description = "", is_shared_cpus = false, maximum_persistent_disks = 0, maximum_persistent_disks_size_gb = 0, self_link = "" }] }
  }

  assert {
    condition     = google_compute_instance.validator.machine_type == "c3d-standard-16"
    error_message = "A mainnet type at the floor, 8 cores and 32 GiB, is accepted."
  }
}

run "type_not_in_zone" {
  command = plan

  variables {
    validator_instance_type = "c3-standard-9"
  }

  override_data {
    target = data.google_compute_machine_types.validator
    values = { machine_types = [] }
  }

  expect_failures = [google_compute_instance.validator]
}

run "mainnet_disk_below_floor" {
  command = plan

  variables {
    network           = "mainnet"
    data_disk_size_gb = 500
  }

  override_data {
    target = data.google_compute_machine_types.validator
    values = { machine_types = [{ name = "c3d-standard-16", guest_cpus = 16, memory_mb = 65536, accelerators = [], architecture = "", deprecated = [], description = "", is_shared_cpus = false, maximum_persistent_disks = 0, maximum_persistent_disks_size_gb = 0, self_link = "" }] }
  }

  expect_failures = [var.data_disk_size_gb]
}

run "mainnet_iops_below_floor" {
  command = plan

  variables {
    network        = "mainnet"
    data_disk_iops = 15000
  }

  override_data {
    target = data.google_compute_machine_types.validator
    values = { machine_types = [{ name = "c3d-standard-16", guest_cpus = 16, memory_mb = 65536, accelerators = [], architecture = "", deprecated = [], description = "", is_shared_cpus = false, maximum_persistent_disks = 0, maximum_persistent_disks_size_gb = 0, self_link = "" }] }
  }

  expect_failures = [var.data_disk_iops]
}

run "mainnet_throughput_below_floor" {
  command = plan

  variables {
    network              = "mainnet"
    data_disk_throughput = 240
  }

  override_data {
    target = data.google_compute_machine_types.validator
    values = { machine_types = [{ name = "c3d-standard-16", guest_cpus = 16, memory_mb = 65536, accelerators = [], architecture = "", deprecated = [], description = "", is_shared_cpus = false, maximum_persistent_disks = 0, maximum_persistent_disks_size_gb = 0, self_link = "" }] }
  }

  expect_failures = [var.data_disk_throughput]
}

run "iops_over_hyperdisk_limit" {
  command = plan

  variables {
    data_disk_iops = 200000
  }

  expect_failures = [var.data_disk_iops]
}

run "throughput_over_hyperdisk" {
  command = plan

  variables {
    data_disk_throughput = 2500
  }

  expect_failures = [var.data_disk_throughput]
}

run "zone_outside_region" {
  command = plan

  variables {
    region = "us-central1"
    zone   = "europe-west4-a"
  }

  expect_failures = [var.zone]
}

run "missing_hubs_file" {
  command = plan

  variables {
    trusted_nodes_file = "tests/fixtures/no-such-file.yaml"
  }

  expect_failures = [var.trusted_nodes_file]
}

run "domain_without_gateway" {
  command = plan

  variables {
    gateway_enabled = false
    rpc_domain      = "rpc.example.org"
  }

  expect_failures = [var.rpc_domain]
}

run "admin_cidr_ipv6" {
  command = plan

  variables {
    admin_ssh_cidrs = ["2001:db8::/32"]
  }

  expect_failures = [var.admin_ssh_cidrs]
}

run "admin_cidr_with_host_bits" {
  command = plan

  variables {
    admin_ssh_cidrs = ["198.51.100.7/24"]
  }

  expect_failures = [var.admin_ssh_cidrs]
}

run "vpc_with_host_bits" {
  command = plan

  variables {
    vpc_cidr = "10.42.0.5/16"
  }

  expect_failures = [var.vpc_cidr]
}

run "zero_validator_address" {
  command = plan

  variables {
    validator_address = "0x0000000000000000000000000000000000000000"
  }

  expect_failures = [var.validator_address]
}

run "mainnet_release_tag_on_testnet" {
  command = plan

  variables {
    node_release_tag = "v0.18.0"
  }

  expect_failures = [var.node_release_tag]
}

run "testnet_release_tag_on_mainnet" {
  command = plan

  variables {
    network          = "mainnet"
    node_release_tag = "v0.18.0-adiri"
  }

  override_data {
    target = data.google_compute_machine_types.validator
    values = { machine_types = [{ name = "c3d-standard-16", guest_cpus = 16, memory_mb = 65536, accelerators = [], architecture = "", deprecated = [], description = "", is_shared_cpus = false, maximum_persistent_disks = 0, maximum_persistent_disks_size_gb = 0, self_link = "" }] }
  }

  expect_failures = [var.node_release_tag]
}

run "redirect_not_a_url" {
  command = plan

  variables {
    redirect_queries_url = "rpc.example.org"
  }

  expect_failures = [var.redirect_queries_url]
}

run "rate_limit_not_whole" {
  command = plan

  variables {
    gateway_rate_limit_submissions = 1.5
  }

  expect_failures = [var.gateway_rate_limit_submissions]
}

# Hyperdisk Balanced needs at least IOPS/256 MiB/s: 100000 IOPS need 391.
run "throughput_under_iops_share" {
  command = plan

  variables {
    data_disk_iops       = 100000
    data_disk_throughput = 300
  }

  expect_failures = [var.data_disk_throughput]
}

# First boot refuses these, so the plan does: a host built with one stops at
# its env file. host-plan's first_boot_rules.tftest.hcl holds the whole table.
run "admin_cidr_anywhere" {
  command = plan
  variables { admin_ssh_cidrs = ["0.0.0.0/0"] }
  expect_failures = [var.admin_ssh_cidrs]
}

run "admin_cidr_zero_network" {
  command = plan
  variables { admin_ssh_cidrs = ["0.0.0.0/8"] }
  expect_failures = [var.admin_ssh_cidrs]
}

run "admin_cidr_wider_than_8" {
  command = plan
  variables { admin_ssh_cidrs = ["128.0.0.0/1"] }
  expect_failures = [var.admin_ssh_cidrs]
}

run "admin_cidr_prefix_leading_zero" {
  command = plan
  variables { admin_ssh_cidrs = ["10.0.0.0/08"] }
  expect_failures = [var.admin_ssh_cidrs]
}

run "admin_cidr_of_8_taken" {
  command = plan
  variables { admin_ssh_cidrs = ["10.0.0.0/8"] }
}

run "redirect_port_over_65535" {
  command = plan
  variables { redirect_queries_url = "https://rpc.example.org:99999" }
  expect_failures = [var.redirect_queries_url]
}

run "redirect_port_0" {
  command = plan
  variables { redirect_queries_url = "https://rpc.example.org:0/" }
  expect_failures = [var.redirect_queries_url]
}

run "redirect_port_leading_zero" {
  command = plan
  variables { redirect_queries_url = "https://rpc.example.org:08545/" }
  expect_failures = [var.redirect_queries_url]
}

run "redirect_empty_label" {
  command = plan
  variables { redirect_queries_url = "https://rpc..example.org/" }
  expect_failures = [var.redirect_queries_url]
}

run "redirect_label_starting_with_dash" {
  command = plan
  variables { redirect_queries_url = "https://rpc.-x.example.org/" }
  expect_failures = [var.redirect_queries_url]
}

run "redirect_path_with_colon_at_comma" {
  command = plan
  variables { redirect_queries_url = "http://rpc.example.org:8545/v1:a@b,c" }
  expect_failures = [var.redirect_queries_url]
}

run "redirect_path_taken" {
  command = plan
  variables { redirect_queries_url = "http://rpc.example.org:8545/v1/a_b-c.d" }
}

run "min_release_leading_zero" {
  command = plan
  variables { min_scripts_release = "scripts-v2.03.0" }
  expect_failures = [var.min_scripts_release]
}

run "min_release_five_digits" {
  command = plan
  variables { min_scripts_release = "scripts-v10000.0.0" }
  expect_failures = [var.min_scripts_release]
}

run "domain_punycode_tld_taken" {
  command = plan
  variables { rpc_domain = "rpc.example.xn--p1ai" }
}

run "domain_tld_of_digits" {
  command = plan
  variables { rpc_domain = "rpc.example.123" }
  expect_failures = [var.rpc_domain]
}

# --- node_keys_backup and data_disk_snapshots --------------------------------

run "backup_without_writer" {
  command = plan
  variables { node_keys_backup = { enabled = true, writers = [], readers = ["user:a@example.org"], retention_days = 365 } }
  expect_failures = [var.node_keys_backup]
}

run "backup_without_reader" {
  command = plan
  variables { node_keys_backup = { enabled = true, writers = ["user:a@example.org"], readers = [], retention_days = 365 } }
  expect_failures = [var.node_keys_backup]
}

run "backup_member_in_both" {
  command = plan
  variables { node_keys_backup = { enabled = true, writers = ["user:a@example.org", "user:b@example.org"], readers = ["user:b@example.org"], retention_days = 365 } }
  expect_failures = [var.node_keys_backup]
}

run "backup_member_not_iam" {
  command = plan
  variables { node_keys_backup = { enabled = true, writers = ["a@example.org"], readers = ["user:b@example.org"], retention_days = 365 } }
  expect_failures = [var.node_keys_backup]
}

run "backup_zero_retention" {
  command = plan
  variables { node_keys_backup = { enabled = true, writers = ["user:a@example.org"], readers = ["user:b@example.org"], retention_days = 0 } }
  expect_failures = [var.node_keys_backup]
}

run "backup_disabled_is_not_checked" {
  command = plan
  variables { node_keys_backup = { enabled = false, writers = [], readers = [], retention_days = 365 } }
}

run "snapshots_zero_daily" {
  command = plan
  variables { data_disk_snapshots = { enabled = true, daily_retention = 0, monthly_retention = 0 } }
  expect_failures = [var.data_disk_snapshots]
}

run "snapshots_negative_monthly" {
  command = plan
  variables { data_disk_snapshots = { enabled = true, daily_retention = 14, monthly_retention = -1 } }
  expect_failures = [var.data_disk_snapshots]
}

run "snapshots_monthly_tier_refused" {
  command = plan
  variables { data_disk_snapshots = { enabled = true, daily_retention = 14, monthly_retention = 12 } }
  expect_failures = [var.data_disk_snapshots]
}
