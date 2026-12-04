# Opt-in data disk snapshots (data_disk_snapshots): nothing exists until it is
# enabled, and when it is the policy finds the data volume by its tag alone.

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

run "disabled_by_default" {
  command = plan

  assert {
    condition     = length(aws_dlm_lifecycle_policy.data) == 0 && length(aws_iam_role.dlm) == 0 && length(aws_iam_role_policy.dlm) == 0
    error_message = "With data_disk_snapshots disabled, the default, no policy or role may exist."
  }

  assert {
    condition     = output.data_disk_snapshots == null
    error_message = "The data_disk_snapshots output must be null while disabled."
  }

  assert {
    condition     = !contains(keys(aws_ebs_volume.data.tags), "DataDiskSnapshots")
    error_message = "The data volume carries the snapshot tag only when snapshots are enabled."
  }
}

run "enabled_with_defaults" {
  command = plan

  variables {
    data_disk_snapshots = { enabled = true, daily_retention = 14, monthly_retention = 12 }
  }

  assert {
    condition     = output.data_disk_snapshots == { policy = "policy-0123456789abcdef0" }
    error_message = "The output must name the policy."
  }

  assert {
    condition     = aws_dlm_lifecycle_policy.data[0].policy_details[0].target_tags == tomap({ DataDiskSnapshots = "telcoin" }) && aws_ebs_volume.data.tags["DataDiskSnapshots"] == "telcoin"
    error_message = "The policy must target the data volume by the tag the volume carries."
  }

  assert {
    condition     = aws_dlm_lifecycle_policy.data[0].policy_details[0].resource_types == tolist(["VOLUME"])
    error_message = "The policy must snapshot volumes."
  }

  assert {
    condition     = toset([for s in aws_dlm_lifecycle_policy.data[0].policy_details[0].schedule : s.name]) == toset(["daily", "monthly"])
    error_message = "The policy must have a daily and a monthly schedule."
  }

  assert {
    condition     = one([for s in aws_dlm_lifecycle_policy.data[0].policy_details[0].schedule : s.retain_rule[0].count if s.name == "daily"]) == 14 && one([for s in aws_dlm_lifecycle_policy.data[0].policy_details[0].schedule : s.retain_rule[0].count if s.name == "monthly"]) == 12
    error_message = "The schedules must keep 14 daily and 12 monthly snapshots."
  }

  assert {
    condition     = jsondecode(aws_iam_role.dlm[0].assume_role_policy).Statement[0].Principal.Service == "dlm.amazonaws.com"
    error_message = "Only Data Lifecycle Manager may assume the policy's role."
  }

  assert {
    condition     = length(jsondecode(aws_iam_role_policy.dlm[0].policy).Statement) == 3 && !strcontains(aws_iam_role_policy.dlm[0].policy, "kms:")
    error_message = "With no disk_kms_key the role needs no KMS permission."
  }

  assert {
    condition     = length(aws_s3_bucket.node_keys) == 0
    error_message = "Enabling snapshots must not create the key backup."
  }
}

run "enabled_with_own_disk_key" {
  command = plan

  variables {
    disk_kms_key        = "arn:aws:kms:us-east-1:123456789012:key/11111111-1111-1111-1111-111111111111"
    data_disk_snapshots = { enabled = true, daily_retention = 7, monthly_retention = 0 }
  }

  assert {
    condition     = length(jsondecode(aws_iam_role_policy.dlm[0].policy).Statement) == 5 && strcontains(aws_iam_role_policy.dlm[0].policy, "kms:CreateGrant")
    error_message = "With a disk_kms_key of your own the role must be allowed to use that key."
  }
}

run "no_monthly_schedule" {
  command = plan

  variables {
    data_disk_snapshots = { enabled = true, daily_retention = 7, monthly_retention = 0 }
  }

  assert {
    condition     = [for s in aws_dlm_lifecycle_policy.data[0].policy_details[0].schedule : s.name] == ["daily"] && one([for s in aws_dlm_lifecycle_policy.data[0].policy_details[0].schedule : s.retain_rule[0].count]) == 7
    error_message = "monthly_retention = 0 must leave only the daily schedule."
  }
}

run "daily_retention_zero" {
  command = plan
  variables {
    data_disk_snapshots = { enabled = true, daily_retention = 0, monthly_retention = 12 }
  }
  expect_failures = [var.data_disk_snapshots]
}

run "daily_retention_too_long" {
  command = plan
  variables {
    data_disk_snapshots = { enabled = true, daily_retention = 1001, monthly_retention = 12 }
  }
  expect_failures = [var.data_disk_snapshots]
}

run "monthly_retention_negative" {
  command = plan
  variables {
    data_disk_snapshots = { enabled = true, daily_retention = 14, monthly_retention = -1 }
  }
  expect_failures = [var.data_disk_snapshots]
}

run "daily_retention_fraction" {
  command = plan
  variables {
    data_disk_snapshots = { enabled = true, daily_retention = 1.5, monthly_retention = 12 }
  }
  expect_failures = [var.data_disk_snapshots]
}
