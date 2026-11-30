# The two applies: the first builds the network, both addresses and the
# validator; setting rpc_domain adds the gateway host and leaves the
# validator alone.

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
  validator_address = "0x1111111111111111111111111111111111111111"
}

run "first_apply" {
  command = plan

  assert {
    condition     = length(aws_instance.gateway) == 0 && length(aws_eip_association.gateway) == 0 && !output.gateway_created
    error_message = "With rpc_domain empty there is no gateway instance and no association for its address."
  }

  assert {
    condition     = length(aws_eip.gateway) == 1 && output.validator_public_ip == "203.0.113.10" && output.gateway_public_ip == "203.0.113.20"
    error_message = "Both static public IPs must exist from the first apply."
  }

  assert {
    condition     = aws_network_interface.validator.private_ips == toset(["10.42.1.10"]) && aws_network_interface.gateway[0].private_ips == toset(["10.42.1.20"])
    error_message = "Both fixed private addresses must exist from the first apply: the validator at the subnet's 10th address, the gateway at its 20th."
  }

  assert {
    condition     = aws_eip_association.validator.network_interface_id == aws_network_interface.validator.id && aws_eip_association.validator.allocation_id == "eipalloc-0validator"
    error_message = "The validator's Elastic IP must be associated with its interface."
  }

  assert {
    condition     = aws_instance.validator.primary_network_interface[0].network_interface_id == aws_network_interface.validator.id
    error_message = "The validator must boot on its pre-created interface."
  }

  assert {
    condition     = aws_subnet.main.availability_zone == "us-east-1a" && aws_ebs_volume.data.availability_zone == "us-east-1a" && !aws_subnet.main.map_public_ip_on_launch
    error_message = "The subnet and the data volume must be in the given zone, and the subnet must give no public address."
  }

  assert {
    condition     = aws_instance.validator.instance_type == "m7i.2xlarge"
    error_message = "The testnet validator defaults to m7i.2xlarge."
  }

  assert {
    condition     = aws_instance.validator.user_data_base64 == base64gzip(module.host_plan.validator_user_data)
    error_message = "The validator must boot the host-plan cloud-config, gzipped."
  }

  assert {
    condition = alltrue([for want in [
      "TN_FB_ROLE='validator'\n",
      "TN_FB_CLOUD='aws'\n",
      "TN_FB_LOGIN_USER='ubuntu'\n",
      "TN_FB_DATA_DEVICE='/dev/disk/by-id/nvme-Amazon_Elastic_Block_Store_vol0123456789abcdef0'\n",
      "TN_FB_TRUSTED_NODES=''\n",
    ] : strcontains(module.host_plan.validator_env, want)])
    error_message = "The validator env must name AWS, ubuntu, the data volume's NVMe path, and no hubs file."
  }

  assert {
    condition     = output.session_command.validator == "aws ssm start-session --region us-east-1 --target i-0a1b2c3d4e5f60001" && output.session_command.gateway == null
    error_message = "The validator's session command must name its instance; the gateway has none before it exists."
  }

  assert {
    condition     = output.tao_handoff.ipv4 == "203.0.113.20" && output.tao_handoff.name == null
    error_message = "Before rpc_domain is set the handoff names the gateway's address and no name."
  }
}

run "second_apply" {
  command = plan

  variables {
    rpc_domain = "rpc.example.org"
  }

  assert {
    condition     = length(aws_instance.gateway) == 1 && length(aws_eip_association.gateway) == 1 && output.gateway_created
    error_message = "Setting rpc_domain must create the gateway instance and associate its address."
  }

  assert {
    condition     = output.validator_user_data_sha256 == run.first_apply.validator_user_data_sha256
    error_message = "The validator's user data must be the same with and without rpc_domain."
  }

  assert {
    condition     = aws_eip_association.gateway[0].network_interface_id == aws_network_interface.gateway[0].id && aws_eip_association.gateway[0].allocation_id == "eipalloc-0gateway"
    error_message = "The gateway's Elastic IP must be associated with its interface."
  }

  assert {
    condition     = aws_instance.gateway[0].primary_network_interface[0].network_interface_id == aws_network_interface.gateway[0].id && aws_instance.gateway[0].instance_type == "m7i.large"
    error_message = "The gateway must boot an m7i.large on its pre-created interface."
  }

  assert {
    condition     = aws_instance.gateway[0].user_data_base64 == base64gzip(module.host_plan.gateway_user_data) && aws_instance.gateway[0].user_data_replace_on_change
    error_message = "The gateway must boot the host-plan cloud-config, gzipped, and be replaced when it changes."
  }

  assert {
    condition = alltrue([for want in [
      "TN_FB_ROLE='gateway'\n",
      "TN_FB_UPSTREAM='10.42.1.10'\n",
      "TN_FB_DOMAIN='rpc.example.org'\n",
      "TN_FB_PUBLIC_IP='203.0.113.20'\n",
      "TN_FB_SSH_FROM='10.42.0.0/16'\n",
    ] : strcontains(module.host_plan.gateway_env, want)])
    error_message = "The gateway env must hold TN_FB_UPSTREAM='10.42.1.10', the domain and the gateway's own public address."
  }

  assert {
    condition     = output.session_command.gateway == "aws ssm start-session --region us-east-1 --target i-0a1b2c3d4e5f60002"
    error_message = "Once the gateway exists its session command names its instance."
  }

  assert {
    condition     = output.tao_handoff.name == "rpc.example.org" && output.tao_handoff.ipv4 == "203.0.113.20"
    error_message = "The handoff must name rpc_domain and the gateway's address."
  }
}

run "next_steps_testnet" {
  command = plan

  assert {
    condition = alltrue([for want in [
      "--phase=finalize",
      "--gateway-from 10.42.1.20",
      "--set gateway_upstream=10.42.1.20\n",
      "--admission closed --trusted-nodes /etc/telcoin-first-boot/trusted-nodes.yaml",
      "--external-primary /ip4/203.0.113.10/udp/49590/quic-v1",
      "--listener-primary /ip4/10.42.1.10/udp/49590/quic-v1",
      "open a shell: aws ssm start-session --region us-east-1 --target i-0a1b2c3d4e5f60001",
    ] : strcontains(output.next_steps, want)])
    error_message = "The testnet steps must hold finalize, --gateway-from 10.42.1.20, gateway_upstream=10.42.1.20, Closed admission and this deployment's addresses."
  }

  assert {
    condition     = strcontains(output.next_steps, "\n# 1. Become ubuntu, the user who owns the node scripts, in a bash shell.\n#    Do this first in every new session on the host.\nsudo -iu ubuntu\n") && strcontains(output.next_steps, "Reconnect, run sudo -iu ubuntu, then this step.")
    error_message = "A Session Manager session starts as ssm-user: step 1 must switch to the login user, and the key generation guard must name it."
  }

  assert {
    condition     = join(",", [for m in regexall("\\n# ([0-9]+)\\. ([A-Za-z]+)", output.next_steps) : join(" ", m)]) == "1 Become,2 Generate,3 Turn,4 Write,5 Let,6 After"
    error_message = "The testnet steps are 1 switch user, 2 keys, 3 firewall, 4 finalize, 5 gateway upstream, 6 advertise and check."
  }
}

run "next_steps_mainnet" {
  command = plan

  variables {
    network = "mainnet"
  }

  assert {
    condition     = !strcontains(split("==== At launch ====", output.next_steps)[0], "--phase=finalize") && strcontains(split("==== At launch ====", output.next_steps)[1], "--phase=finalize")
    error_message = "On mainnet finalize may appear only under the At launch heading."
  }

  assert {
    condition     = strcontains(output.next_steps, "--admission closed --trusted-nodes") && strcontains(output.next_steps, "--gateway-from 10.42.1.20")
    error_message = "The mainnet steps must hold Closed admission and the firewall with --gateway-from."
  }

  assert {
    condition     = join(",", [for m in regexall("\\n# ([0-9]+)\\. ([A-Za-z]+)", output.next_steps) : join(" ", m)]) == "1 Become,2 Install,3 Generate,4 Turn,5 Write,6 Let,7 After"
    error_message = "The mainnet steps are 1 switch user, 2 binary, 3 keys, 4 firewall, 5 finalize, 6 gateway upstream, 7 advertise and check."
  }

  assert {
    condition     = aws_instance.validator.instance_type == "m7i.4xlarge"
    error_message = "The mainnet validator defaults to m7i.4xlarge."
  }
}

run "hubs_file" {
  command = plan

  variables {
    trusted_nodes_file = "tests/fixtures/trusted-nodes.yaml"
  }

  assert {
    condition     = strcontains(module.host_plan.validator_env, "TN_FB_TRUSTED_NODES='/etc/telcoin-first-boot/trusted-nodes.yaml'\n")
    error_message = "With trusted_nodes_file the validator env must name the hubs file."
  }

  assert {
    condition     = base64decode(yamldecode(module.host_plan.validator_user_data).write_files[3].content) == file("tests/fixtures/trusted-nodes.yaml")
    error_message = "The hubs file written at first boot must be trusted_nodes_file as given."
  }

  # second_apply's equal hashes mean something only if the hash moves when an
  # input the validator takes does.
  assert {
    condition     = output.validator_user_data_sha256 != run.first_apply.validator_user_data_sha256
    error_message = "A hubs file changes the validator's user data, so its hash must change."
  }
}

run "single_node" {
  command = plan

  variables {
    gateway_enabled = false
  }

  assert {
    condition = alltrue([
      length(aws_instance.gateway) == 0, length(aws_eip.gateway) == 0, length(aws_eip_association.gateway) == 0,
      length(aws_network_interface.gateway) == 0, output.gateway_public_ip == null, output.gateway_private_ip == null,
    ])
    error_message = "gateway_enabled = false must build no gateway resource at all."
  }

  assert {
    condition     = !strcontains(output.next_steps, "--gateway-from") && !strcontains(output.next_steps, "gateway_upstream")
    error_message = "A single node's steps name no gateway."
  }

  assert {
    condition     = join(",", [for m in regexall("\\n# ([0-9]+)\\. ([A-Za-z]+)", output.next_steps) : join(" ", m)]) == "1 Become,2 Generate,3 Turn,4 Write,5 Check"
    error_message = "A single node's steps are 1 switch user, 2 keys, 3 firewall, 4 finalize, 5 check."
  }
}

# The zone is the one given, never the first that offers every type: here
# us-east-1a, which sorts first, offers both types too.
run "zone_given_is_the_zone_used" {
  command = plan

  variables {
    availability_zone = "us-east-1c"
    rpc_domain        = "rpc.example.org"
  }

  override_data {
    target = data.aws_ec2_instance_type_offerings.zone
    values = {
      locations      = ["us-east-1a", "us-east-1a", "us-east-1c", "us-east-1c"]
      instance_types = ["m7i.2xlarge", "m7i.large", "m7i.2xlarge", "m7i.large"]
    }
  }

  assert {
    condition     = aws_subnet.main.availability_zone == "us-east-1c" && aws_ebs_volume.data.availability_zone == "us-east-1c"
    error_message = "The subnet and the data volume must be in the given zone."
  }

  # An instance runs in the zone of its interface's subnet.
  assert {
    condition = alltrue([
      aws_network_interface.validator.subnet_id == aws_subnet.main.id,
      aws_network_interface.gateway[0].subnet_id == aws_subnet.main.id,
      aws_instance.validator.primary_network_interface[0].network_interface_id == aws_network_interface.validator.id,
      aws_instance.gateway[0].primary_network_interface[0].network_interface_id == aws_network_interface.gateway[0].id,
    ])
    error_message = "Both hosts must boot on interfaces in the subnet of the given zone."
  }
}

# The release first boot holds both hosts to reaches both env files and the
# printed steps.
run "min_scripts_release" {
  command = plan

  variables {
    min_scripts_release = "scripts-v2.4.1"
    rpc_domain          = "rpc.example.org"
  }

  assert {
    condition     = strcontains(module.host_plan.validator_env, "TN_FB_MIN_RELEASE='scripts-v2.4.1'\n") && strcontains(module.host_plan.gateway_env, "TN_FB_MIN_RELEASE='scripts-v2.4.1'\n")
    error_message = "min_scripts_release must reach both env files as TN_FB_MIN_RELEASE."
  }

  assert {
    condition     = strcontains(output.next_steps, "node scripts scripts-v2.4.1 or newer")
    error_message = "next_steps must name the release each host needs."
  }

  assert {
    condition     = join(",", [for m in regexall("\\n# ([0-9]+)\\. ([A-Za-z]+)", output.next_steps) : join(" ", m)]) == "1 Become,2 Generate,3 Turn,4 Write,5 Let,6 After"
    error_message = "The testnet steps are 1 switch user, 2 keys, 3 firewall, 4 finalize, 5 gateway upstream, 6 advertise and check."
  }
}
