# What each host admits. A security group denies whatever no rule allows, so
# each run checks the whole set of rules, not just that the wanted ones exist.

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

run "first_apply" {
  command = plan

  assert {
    condition = toset([for r in aws_vpc_security_group_ingress_rule.validator : "${r.ip_protocol} ${r.from_port}-${r.to_port} ${r.cidr_ipv4}"]) == toset([
      "udp 49590-49590 0.0.0.0/0",
      "udp 49594-49594 0.0.0.0/0",
      "tcp 8545-8545 10.42.1.20/32",
      "tcp 43174-43174 10.42.1.20/32",
    ])
    error_message = "The validator must admit UDP 49590 and 49594 from anywhere and TCP 8545 and 43174 from the gateway's private address only, and nothing else."
  }

  assert {
    condition = alltrue([for r in concat(values(aws_vpc_security_group_ingress_rule.validator), values(aws_vpc_security_group_ingress_rule.gateway)) :
    r.cidr_ipv6 == null && r.prefix_list_id == null && r.referenced_security_group_id == null])
    error_message = "Every rule's source must be its IPv4 CIDR alone: no IPv6, prefix list or referenced group may widen it."
  }

  assert {
    condition     = length([for r in aws_vpc_security_group_ingress_rule.validator : r if contains([8545, 43174], r.from_port) || contains([8545, 43174], r.to_port)]) == 2
    error_message = "Exactly one rule each may open 8545 and 43174."
  }

  assert {
    condition = toset([for r in aws_vpc_security_group_ingress_rule.gateway : "${r.ip_protocol} ${r.from_port}-${r.to_port} ${r.cidr_ipv4}"]) == toset([
      "tcp 80-80 0.0.0.0/0",
      "tcp 443-443 0.0.0.0/0",
    ])
    error_message = "The gateway must admit TCP 80 and 443 from anywhere, and nothing else."
  }

  assert {
    condition     = length([for r in concat(values(aws_vpc_security_group_ingress_rule.validator), values(aws_vpc_security_group_ingress_rule.gateway)) : r if r.from_port == 22]) == 0
    error_message = "With no admin_ssh_cidrs no host may admit TCP 22."
  }

  assert {
    condition     = aws_vpc_security_group_egress_rule.validator.ip_protocol == "-1" && aws_vpc_security_group_egress_rule.validator.cidr_ipv4 == "0.0.0.0/0" && length(aws_vpc_security_group_egress_rule.gateway) == 1
    error_message = "Both hosts must reach anywhere outbound."
  }

  assert {
    condition     = aws_network_interface.validator.security_groups == toset([aws_security_group.validator.id]) && aws_network_interface.gateway[0].security_groups == toset([aws_security_group.gateway[0].id])
    error_message = "Each interface must sit in its own host's group and no other."
  }
}

# The second apply creates the gateway host and changes no rule.
run "second_apply" {
  command = plan

  variables {
    rpc_domain = "rpc.example.org"
  }

  assert {
    condition = toset([for r in aws_vpc_security_group_ingress_rule.validator : "${r.ip_protocol} ${r.from_port}-${r.to_port} ${r.cidr_ipv4}"]) == toset([
      "udp 49590-49590 0.0.0.0/0",
      "udp 49594-49594 0.0.0.0/0",
      "tcp 8545-8545 10.42.1.20/32",
      "tcp 43174-43174 10.42.1.20/32",
    ])
    error_message = "Setting rpc_domain must not change the validator's rules."
  }

  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.gateway) == 2
    error_message = "Setting rpc_domain must not change the gateway's rules."
  }
}

run "admin_ssh" {
  command = plan

  variables {
    admin_ssh_cidrs = ["198.51.100.7/32", "192.0.2.0/24"]
  }

  assert {
    condition     = toset([for r in aws_vpc_security_group_ingress_rule.validator : r.cidr_ipv4 if r.from_port == 22]) == toset(["198.51.100.7/32", "192.0.2.0/24"])
    error_message = "The validator must admit TCP 22 from exactly the admin_ssh_cidrs."
  }

  assert {
    condition     = toset([for r in aws_vpc_security_group_ingress_rule.gateway : r.cidr_ipv4 if r.from_port == 22]) == toset(["198.51.100.7/32", "192.0.2.0/24"])
    error_message = "The gateway must admit TCP 22 from exactly the admin_ssh_cidrs."
  }

  assert {
    condition     = alltrue([for r in concat(values(aws_vpc_security_group_ingress_rule.validator), values(aws_vpc_security_group_ingress_rule.gateway)) : r.ip_protocol == "tcp" && r.to_port == 22 if r.from_port == 22])
    error_message = "An SSH rule must open TCP 22 alone."
  }

  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.validator) == 6 && length(aws_vpc_security_group_ingress_rule.gateway) == 4
    error_message = "admin_ssh_cidrs may add the SSH rules and nothing else."
  }
}

# A single node: no gateway, so nothing admits the RPC or health port at all.
run "no_gateway" {
  command = plan

  variables {
    gateway_enabled = false
  }

  assert {
    condition = toset([for r in aws_vpc_security_group_ingress_rule.validator : "${r.ip_protocol} ${r.from_port}-${r.to_port} ${r.cidr_ipv4}"]) == toset([
      "udp 49590-49590 0.0.0.0/0",
      "udp 49594-49594 0.0.0.0/0",
    ])
    error_message = "Without a gateway the validator must admit its P2P ports and nothing else."
  }

  assert {
    condition     = length(aws_security_group.gateway) == 0 && length(aws_vpc_security_group_ingress_rule.gateway) == 0 && length(aws_vpc_security_group_egress_rule.gateway) == 0
    error_message = "Without a gateway there is no gateway group and no gateway rule."
  }
}
