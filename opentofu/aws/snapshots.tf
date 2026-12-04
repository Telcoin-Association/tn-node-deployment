# Opt-in (data_disk_snapshots): Data Lifecycle Manager snapshots the data
# volume, found by a tag that only this volume carries. A snapshot is a copy
# of the node keys, kept in this account and encrypted with the volume's key.
locals {
  snapshots_on = var.data_disk_snapshots.enabled

  # The prefix keeps two deployments in one account from snapshotting each
  # other's volume.
  snapshot_tag = { DataDiskSnapshots = var.name_prefix }
}

resource "aws_iam_role" "dlm" {
  count = local.snapshots_on ? 1 : 0

  name_prefix = "${var.name_prefix}-dlm-"
  description = "Data Lifecycle Manager of ${var.name_prefix}: snapshots of the validator data volume"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "dlm.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "dlm" {
  count = local.snapshots_on ? 1 : 0

  name = "snapshots"
  role = aws_iam_role.dlm[0].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat(
      [
        {
          Effect   = "Allow"
          Action   = ["ec2:CreateSnapshot", "ec2:CreateSnapshots"]
          Resource = ["arn:${data.aws_partition.current.partition}:ec2:${var.region}:*:volume/*", "arn:${data.aws_partition.current.partition}:ec2:${var.region}::snapshot/*"]
        },
        {
          Effect   = "Allow"
          Action   = ["ec2:DeleteSnapshot", "ec2:CreateTags", "ec2:DeleteTags"]
          Resource = "arn:${data.aws_partition.current.partition}:ec2:${var.region}::snapshot/*"
        },
        {
          Effect   = "Allow"
          Action   = ["ec2:DescribeInstances", "ec2:DescribeVolumes", "ec2:DescribeSnapshots"]
          Resource = "*"
        },
      ],
      # A key of the operator's own is not the account's to use by default.
      # Filtered rather than chosen by a conditional, whose two results would
      # be tuples of different shapes.
      [for s in [
        {
          Effect   = "Allow"
          Action   = ["kms:DescribeKey", "kms:Decrypt", "kms:GenerateDataKeyWithoutPlaintext", "kms:ReEncrypt*"]
          Resource = var.disk_kms_key
        },
        {
          Effect    = "Allow"
          Action    = "kms:CreateGrant"
          Resource  = var.disk_kms_key
          Condition = { Bool = { "kms:GrantIsForAWSResource" = "true" } }
        },
      ] : s if var.disk_kms_key != ""],
    )
  })
}

resource "aws_dlm_lifecycle_policy" "data" {
  count = local.snapshots_on ? 1 : 0

  description        = "Snapshots of the ${var.name_prefix} validator data volume"
  execution_role_arn = aws_iam_role.dlm[0].arn
  state              = "ENABLED"

  policy_details {
    resource_types = ["VOLUME"]
    target_tags    = local.snapshot_tag

    schedule {
      name        = "daily"
      copy_tags   = true
      tags_to_add = { SnapshotSchedule = "daily" }

      create_rule {
        interval      = 24
        interval_unit = "HOURS"
        times         = ["03:00"]
      }

      retain_rule {
        count = var.data_disk_snapshots.daily_retention
      }
    }

    dynamic "schedule" {
      for_each = var.data_disk_snapshots.monthly_retention > 0 ? [var.data_disk_snapshots.monthly_retention] : []

      content {
        name        = "monthly"
        copy_tags   = true
        tags_to_add = { SnapshotSchedule = "monthly" }

        create_rule {
          cron_expression = "cron(0 3 1 * ? *)"
        }

        retain_rule {
          count = schedule.value
        }
      }
    }
  }
}
