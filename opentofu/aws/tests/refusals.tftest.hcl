# Inputs that would build a host the network cannot use, or open more than the
# design allows, are refused at plan time, before anything exists.

# The AWS API's answers, fixed. They sit in this file rather than a mock data
# file because a mock provider's source and override_during are Terraform's
# own; override_resource values are known while planning in both tools.
mock_provider "aws" {
  mock_data "aws_partition" {
    defaults = {
      partition = "aws"
    }
  }

  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "123456789012"
    }
  }

  mock_data "aws_ssm_parameter" {
    defaults = {
      insecure_value = "ami-0123456789abcdef0"
    }
  }

  # An image registered for NitroTPM; the TPM refusals override it.
  mock_data "aws_ami" {
    defaults = {
      tpm_support = "v2.0"
    }
  }

  mock_data "aws_ec2_instance_type" {
    defaults = {
      default_cores           = 8
      memory_size             = 65536
      supported_architectures = ["x86_64"]
      ebs_nvme_support        = "required"
      nitro_tpm_support       = "supported"
    }
  }

  # us-east-1a offers every type the tests use; us-east-1b only the gateway's.
  mock_data "aws_ec2_instance_type_offerings" {
    defaults = {
      locations      = ["us-east-1b", "us-east-1a", "us-east-1a", "us-east-1a"]
      instance_types = ["m7i.large", "m7i.large", "m7i.2xlarge", "m7i.4xlarge"]
    }
  }

  override_resource {
    target = aws_ebs_volume.data
    values = {
      id = "vol-0123456789abcdef0"
    }
  }

  override_resource {
    target = aws_eip.validator
    values = {
      public_ip     = "203.0.113.10"
      allocation_id = "eipalloc-0validator"
    }
  }

  override_resource {
    target = aws_eip.gateway
    values = {
      public_ip     = "203.0.113.20"
      allocation_id = "eipalloc-0gateway"
    }
  }

  override_resource {
    target = aws_instance.validator
    values = {
      id = "i-0a1b2c3d4e5f60001"
    }
  }

  override_resource {
    target = aws_instance.gateway
    values = {
      id = "i-0a1b2c3d4e5f60002"
    }
  }

  override_resource {
    target = aws_security_group.validator
    values = {
      id = "sg-0validator"
    }
  }

  override_resource {
    target = aws_security_group.gateway
    values = {
      id = "sg-0gateway"
    }
  }

  override_resource {
    target = aws_subnet.main
    values = {
      id = "subnet-0main"
    }
  }

  override_resource {
    target = aws_network_interface.validator
    values = {
      id = "eni-0validator"
    }
  }

  override_resource {
    target = aws_network_interface.gateway
    values = {
      id = "eni-0gateway"
    }
  }

  override_resource {
    target = aws_iam_role.host
    values = {
      name = "telcoin-host-20261126000000000000000001"
    }
  }

  override_resource {
    target = aws_iam_instance_profile.host
    values = {
      name = "telcoin-host-20261126000000000000000002"
    }
  }

  override_resource {
    target = aws_s3_bucket.node_keys
    values = {
      bucket = "telcoin-node-keys-0123456789"
      arn    = "arn:aws:s3:::telcoin-node-keys-0123456789"
    }
  }

  override_resource {
    target = aws_kms_key.node_keys
    values = {
      arn = "arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000000"
    }
  }

  override_resource {
    target = aws_iam_role.dlm
    values = {
      arn = "arn:aws:iam::123456789012:role/telcoin-dlm-20261126000000000000000003"
    }
  }

  override_resource {
    target = aws_dlm_lifecycle_policy.data
    values = {
      id = "policy-0123456789abcdef0"
    }
  }
}

variables {
  region            = "us-east-1"
  availability_zone = "us-east-1a"
}

run "accepted_baseline" {
  command = plan
}

run "bad_network" {
  command = plan
  variables {
    network = "devnet"
  }
  expect_failures = [var.network]
}

run "name_prefix_like_a_group_id" {
  command = plan
  variables {
    name_prefix = "sg-node"
  }
  expect_failures = [var.name_prefix]
}

run "public_subnet" {
  command = plan
  variables {
    subnet_cidr = "198.51.100.0/24"
  }
  expect_failures = [var.subnet_cidr]
}

run "public_vpc" {
  command = plan
  variables {
    vpc_cidr = "198.51.0.0/16"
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

run "admin_cidr_with_host_bits" {
  command = plan
  variables {
    admin_ssh_cidrs = ["198.51.100.7/24"]
  }
  expect_failures = [var.admin_ssh_cidrs]
}

run "admin_cidr_ipv6" {
  command = plan
  variables {
    admin_ssh_cidrs = ["2001:db8::/32"]
  }
  expect_failures = [var.admin_ssh_cidrs]
}

run "admin_cidr_not_a_cidr" {
  command = plan
  variables {
    admin_ssh_cidrs = ["198.51.100.7"]
  }
  expect_failures = [var.admin_ssh_cidrs]
}

run "domain_without_gateway" {
  command = plan
  variables {
    gateway_enabled = false
    rpc_domain      = "rpc.example.org"
  }
  expect_failures = [var.rpc_domain]
}

run "zone_of_another_region" {
  command = plan
  variables {
    availability_zone = "eu-west-1a"
  }
  expect_failures = [var.availability_zone]
}

run "zone_lacking_the_validator_type" {
  command = plan
  variables {
    availability_zone = "us-east-1b"
  }
  expect_failures = [aws_subnet.main]
}

run "zone_lacking_the_gateway_type" {
  command = plan

  override_data {
    target = data.aws_ec2_instance_type_offerings.zone
    values = {
      locations      = ["us-east-1a", "us-east-1b"]
      instance_types = ["m7i.2xlarge", "m7i.large"]
    }
  }

  expect_failures = [aws_subnet.main]
}

run "zone_is_the_region" {
  command = plan
  variables {
    availability_zone = "us-east-1"
  }
  expect_failures = [var.availability_zone]
}

run "mainnet_disk_below_floor" {
  command = plan
  variables {
    network           = "mainnet"
    data_disk_size_gb = 1000
  }
  expect_failures = [var.data_disk_size_gb]
}

run "iops_below_floor" {
  command = plan
  variables {
    data_disk_iops = 10000
  }
  expect_failures = [var.data_disk_iops]
}

run "throughput_over_gp3" {
  command = plan
  variables {
    data_disk_throughput = 2500
  }
  expect_failures = [var.data_disk_throughput]
}

run "kms_alias" {
  command = plan
  variables {
    disk_kms_key = "arn:aws:kms:us-east-1:111122223333:alias/aws/ebs"
  }
  expect_failures = [var.disk_kms_key]
}

run "missing_hubs_file" {
  command = plan
  variables {
    trusted_nodes_file = "tests/fixtures/absent.yaml"
  }
  expect_failures = [var.trusted_nodes_file]
}

run "mainnet_four_cores" {
  command = plan
  variables {
    network                 = "mainnet"
    validator_instance_type = "m7i.2xlarge"
  }

  override_data {
    target = data.aws_ec2_instance_type.validator
    values = {
      default_cores           = 4
      memory_size             = 32768
      supported_architectures = ["x86_64"]
      ebs_nvme_support        = "required"
      nitro_tpm_support       = "supported"
    }
  }

  expect_failures = [aws_instance.validator]
}

# The floor is the node scripts' own: 8 cores and 32 GiB.
run "mainnet_under_32_gib" {
  command = plan
  variables {
    network = "mainnet"
  }

  override_data {
    target = data.aws_ec2_instance_type.validator
    values = {
      default_cores           = 8
      memory_size             = 31744
      supported_architectures = ["x86_64"]
      ebs_nvme_support        = "required"
      nitro_tpm_support       = "supported"
    }
  }

  expect_failures = [aws_instance.validator]
}

run "mainnet_32_gib" {
  command = plan
  variables {
    network = "mainnet"
  }

  override_data {
    target = data.aws_ec2_instance_type.validator
    values = {
      default_cores           = 8
      memory_size             = 32768
      supported_architectures = ["x86_64"]
      ebs_nvme_support        = "required"
      nitro_tpm_support       = "supported"
    }
  }

  assert {
    condition     = aws_instance.validator.instance_type == "m7i.4xlarge"
    error_message = "A mainnet type at the floor, 8 cores and 32 GiB, is accepted."
  }
}

run "testnet_four_cores" {
  command = plan

  override_data {
    target = data.aws_ec2_instance_type.validator
    values = {
      default_cores           = 4
      memory_size             = 32768
      supported_architectures = ["x86_64"]
      ebs_nvme_support        = "required"
      nitro_tpm_support       = "unsupported"
    }
  }

  assert {
    condition     = aws_instance.validator.instance_type == "m7i.2xlarge"
    error_message = "Testnet takes 4 cores and no TPM."
  }
}

run "mainnet_image_without_tpm" {
  command = plan
  variables {
    network = "mainnet"
  }

  override_data {
    target = data.aws_ami.host
    values = {
      tpm_support = ""
    }
  }

  expect_failures = [aws_instance.validator]
}

run "mainnet_type_without_tpm" {
  command = plan
  variables {
    network = "mainnet"
  }

  override_data {
    target = data.aws_ec2_instance_type.validator
    values = {
      default_cores           = 8
      memory_size             = 65536
      supported_architectures = ["x86_64"]
      ebs_nvme_support        = "required"
      nitro_tpm_support       = "unsupported"
    }
  }

  expect_failures = [aws_instance.validator]
}

# allow_no_tpm is the other route: the host keeps the credential encrypted
# with its own key, and key generation is told so.
run "mainnet_without_tpm_allowed" {
  command = plan
  variables {
    network      = "mainnet"
    allow_no_tpm = true
  }

  override_data {
    target = data.aws_ami.host
    values = {
      tpm_support = ""
    }
  }

  assert {
    condition     = strcontains(output.next_steps, "--allow-no-tpm")
    error_message = "With allow_no_tpm key generation must get --allow-no-tpm."
  }
}

run "arm_type" {
  command = plan
  variables {
    validator_instance_type = "m7g.2xlarge"
  }

  override_data {
    target = data.aws_ec2_instance_type_offerings.zone
    values = {
      locations      = ["us-east-1a", "us-east-1a"]
      instance_types = ["m7g.2xlarge", "m7i.large"]
    }
  }

  override_data {
    target = data.aws_ec2_instance_type.validator
    values = {
      default_cores           = 8
      memory_size             = 32768
      supported_architectures = ["arm64"]
      ebs_nvme_support        = "required"
      nitro_tpm_support       = "supported"
    }
  }

  expect_failures = [aws_instance.validator]
}

run "type_without_nvme" {
  command = plan

  override_data {
    target = data.aws_ec2_instance_type.validator
    values = {
      default_cores           = 4
      memory_size             = 32768
      supported_architectures = ["x86_64"]
      ebs_nvme_support        = "unsupported"
      nitro_tpm_support       = "unsupported"
    }
  }

  expect_failures = [aws_instance.validator]
}

# The hubs file is the only part of the user data that grows with input.
run "user_data_over_the_limit" {
  command = plan

  override_module {
    target = module.host_plan
    outputs = {
      validator_user_data            = "#cloud-config\n"
      gateway_user_data              = ""
      validator_env                  = ""
      gateway_env                    = ""
      validator_user_data_gzip_bytes = 16385
      gateway_user_data_gzip_bytes   = 0
      next_steps                     = ""
      tao_handoff                    = { record = "A", name = null, ipv4 = null, note = "" }
    }
  }

  expect_failures = [aws_instance.validator]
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
