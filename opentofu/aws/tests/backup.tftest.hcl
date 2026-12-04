# Opt-in node-keys backup (node_keys_backup): nothing exists until it is
# enabled, and when it is the bucket and its key hold the line the README
# promises: writers add, readers read, nobody deletes.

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
    condition = alltrue([
      length(aws_s3_bucket.node_keys) == 0,
      length(aws_s3_bucket_policy.node_keys) == 0,
      length(aws_s3_bucket_versioning.node_keys) == 0,
      length(aws_s3_bucket_object_lock_configuration.node_keys) == 0,
      length(aws_s3_bucket_server_side_encryption_configuration.node_keys) == 0,
      length(aws_s3_bucket_public_access_block.node_keys) == 0,
      length(aws_s3_bucket_ownership_controls.node_keys) == 0,
      length(aws_kms_key.node_keys) == 0,
    ])
    error_message = "With node_keys_backup disabled, the default, no bucket, policy or key may exist."
  }

  assert {
    condition     = output.node_keys_backup == null
    error_message = "The node_keys_backup output must be null while disabled."
  }
}

run "enabled" {
  command = plan

  variables {
    node_keys_backup = {
      enabled        = true
      writers        = ["arn:aws:iam::123456789012:role/key-archiver"]
      readers        = ["arn:aws:iam::123456789012:role/key-restorer", "arn:aws:iam::123456789012:user/auditor"]
      retention_days = 30
    }
  }

  assert {
    condition     = output.node_keys_backup == { location = "s3://telcoin-node-keys-0123456789", key = "arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000000" }
    error_message = "The output must name the bucket as s3://<bucket> and the key's ARN."
  }

  assert {
    condition     = aws_s3_bucket.node_keys[0].object_lock_enabled && aws_s3_bucket_versioning.node_keys[0].versioning_configuration[0].status == "Enabled"
    error_message = "The bucket must be versioned with Object Lock on."
  }

  assert {
    condition     = aws_s3_bucket_object_lock_configuration.node_keys[0].rule[0].default_retention[0].mode == "GOVERNANCE" && aws_s3_bucket_object_lock_configuration.node_keys[0].rule[0].default_retention[0].days == 30
    error_message = "The default retention must be GOVERNANCE for retention_days."
  }

  assert {
    condition     = one(aws_s3_bucket_server_side_encryption_configuration.node_keys[0].rule).apply_server_side_encryption_by_default[0].sse_algorithm == "aws:kms" && one(aws_s3_bucket_server_side_encryption_configuration.node_keys[0].rule).apply_server_side_encryption_by_default[0].kms_master_key_id == "arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000000"
    error_message = "Objects must be encrypted with the bucket's own KMS key."
  }

  assert {
    condition     = aws_kms_key.node_keys[0].enable_key_rotation
    error_message = "The bucket's key must rotate."
  }

  assert {
    condition     = aws_s3_bucket_public_access_block.node_keys[0].block_public_acls && aws_s3_bucket_public_access_block.node_keys[0].block_public_policy && aws_s3_bucket_public_access_block.node_keys[0].ignore_public_acls && aws_s3_bucket_public_access_block.node_keys[0].restrict_public_buckets
    error_message = "All four public access blocks must be on."
  }

  assert {
    condition     = aws_s3_bucket_ownership_controls.node_keys[0].rule[0].object_ownership == "BucketOwnerEnforced"
    error_message = "Bucket owner enforced: no object ACLs."
  }

  assert {
    condition     = jsondecode(aws_s3_bucket_policy.node_keys[0].policy).Statement[0].Sid == "DenyInsecureTransport" && jsondecode(aws_s3_bucket_policy.node_keys[0].policy).Statement[0].Condition.Bool["aws:SecureTransport"] == "false"
    error_message = "The first statement must deny every request that does not use TLS."
  }

  assert {
    condition = (
      { for s in jsondecode(aws_s3_bucket_policy.node_keys[0].policy).Statement : s.Sid => s }["DenyDeleteAndLockBypass"].Effect == "Deny" &&
      { for s in jsondecode(aws_s3_bucket_policy.node_keys[0].policy).Statement : s.Sid => s }["DenyDeleteAndLockBypass"].Principal == "*" &&
      toset({ for s in jsondecode(aws_s3_bucket_policy.node_keys[0].policy).Statement : s.Sid => s }["DenyDeleteAndLockBypass"].Action) == toset(["s3:DeleteObject", "s3:DeleteObjectVersion", "s3:BypassGovernanceRetention"])
    )
    error_message = "Deleting an object or version and bypassing the lock must be denied to every principal."
  }

  assert {
    condition = (
      { for s in jsondecode(aws_s3_bucket_policy.node_keys[0].policy).Statement : s.Sid => s }["WritersAddObjects"].Action == "s3:PutObject" &&
      { for s in jsondecode(aws_s3_bucket_policy.node_keys[0].policy).Statement : s.Sid => s }["WritersAddObjects"].Principal.AWS == ["arn:aws:iam::123456789012:role/key-archiver"]
    )
    error_message = "Writers must get s3:PutObject and nothing else."
  }

  assert {
    condition = (
      toset({ for s in jsondecode(aws_s3_bucket_policy.node_keys[0].policy).Statement : s.Sid => s }["ReadersReadObjects"].Principal.AWS) == toset(["arn:aws:iam::123456789012:role/key-restorer", "arn:aws:iam::123456789012:user/auditor"]) &&
      toset({ for s in jsondecode(aws_s3_bucket_policy.node_keys[0].policy).Statement : s.Sid => s }["ReadersReadObjects"].Action) == toset(["s3:GetObject", "s3:GetObjectVersion"]) &&
      toset({ for s in jsondecode(aws_s3_bucket_policy.node_keys[0].policy).Statement : s.Sid => s }["ReadersListBucket"].Action) == toset(["s3:ListBucket", "s3:ListBucketVersions", "s3:GetBucketLocation"])
    )
    error_message = "Readers must get Get and List and nothing that writes."
  }

  # Only the account itself and the named writers and readers: no other
  # principal, and none of the hosts' role, appears in either policy.
  assert {
    condition = toset(flatten([
      for s in concat(jsondecode(aws_s3_bucket_policy.node_keys[0].policy).Statement, jsondecode(aws_kms_key.node_keys[0].policy).Statement) :
      try(flatten([s.Principal.AWS]), ["*"])
      ])) == toset([
      "*",
      "arn:aws:iam::123456789012:root",
      "arn:aws:iam::123456789012:role/key-archiver",
      "arn:aws:iam::123456789012:role/key-restorer",
      "arn:aws:iam::123456789012:user/auditor",
    ])
    error_message = "No principal beyond the account, the writers and the readers may appear in the bucket or key policy."
  }

  assert {
    condition = (
      { for s in jsondecode(aws_kms_key.node_keys[0].policy).Statement : s.Sid => s }["WritersGenerateDataKeysThroughS3"].Action == "kms:GenerateDataKey" &&
      { for s in jsondecode(aws_kms_key.node_keys[0].policy).Statement : s.Sid => s }["ReadersDecryptThroughS3"].Action == "kms:Decrypt" &&
      { for s in jsondecode(aws_kms_key.node_keys[0].policy).Statement : s.Sid => s }["ReadersDecryptThroughS3"].Condition.StringEquals["kms:ViaService"] == "s3.us-east-1.amazonaws.com"
    )
    error_message = "Writers may only generate data keys and readers only decrypt, both through S3."
  }

  assert {
    condition     = aws_iam_role_policy_attachment.ssm.policy_arn == "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore" && length(aws_dlm_lifecycle_policy.data) == 0
    error_message = "Enabling the backup must change neither the hosts' role nor the snapshots."
  }
}

run "no_writer" {
  command = plan
  variables {
    node_keys_backup = {
      enabled        = true
      writers        = []
      readers        = ["arn:aws:iam::123456789012:role/key-restorer"]
      retention_days = 30
    }
  }
  expect_failures = [var.node_keys_backup]
}

run "no_reader" {
  command = plan
  variables {
    node_keys_backup = {
      enabled        = true
      writers        = ["arn:aws:iam::123456789012:role/key-archiver"]
      readers        = []
      retention_days = 30
    }
  }
  expect_failures = [var.node_keys_backup]
}

run "principal_in_both_lists" {
  command = plan
  variables {
    node_keys_backup = {
      enabled        = true
      writers        = ["arn:aws:iam::123456789012:role/key-archiver", "arn:aws:iam::123456789012:role/both"]
      readers        = ["arn:aws:iam::123456789012:role/both"]
      retention_days = 30
    }
  }
  expect_failures = [var.node_keys_backup]
}

run "principal_not_an_arn" {
  command = plan
  variables {
    node_keys_backup = {
      enabled        = true
      writers        = ["key-archiver"]
      readers        = ["arn:aws:iam::123456789012:role/key-restorer"]
      retention_days = 30
    }
  }
  expect_failures = [var.node_keys_backup]
}

run "retention_zero" {
  command = plan
  variables {
    node_keys_backup = {
      enabled        = true
      writers        = ["arn:aws:iam::123456789012:role/key-archiver"]
      readers        = ["arn:aws:iam::123456789012:role/key-restorer"]
      retention_days = 0
    }
  }
  expect_failures = [var.node_keys_backup]
}

run "retention_fraction" {
  command = plan
  variables {
    node_keys_backup = {
      enabled        = true
      writers        = ["arn:aws:iam::123456789012:role/key-archiver"]
      readers        = ["arn:aws:iam::123456789012:role/key-restorer"]
      retention_days = 1.5
    }
  }
  expect_failures = [var.node_keys_backup]
}
