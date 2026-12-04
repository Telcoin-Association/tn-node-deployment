# Opt-in (node_keys_backup): a bucket in this account for the node-keys/
# archives the operator uploads from a workstation. The hosts' own role gets
# nothing here; the writers and readers are the principals the operator names.
# Writers can add objects and nothing else, readers can read, and nobody can
# delete or shorten a retention: the policy denies it to every principal, so
# removing the bucket means editing its policy first.
locals {
  backup_on = var.node_keys_backup.enabled
}

data "aws_caller_identity" "current" {
  count = local.backup_on ? 1 : 0
}

resource "aws_kms_key" "node_keys" {
  count = local.backup_on ? 1 : 0

  description             = "Node-keys backup of ${var.name_prefix}"
  enable_key_rotation     = true
  deletion_window_in_days = 30

  # The account root keeps the key manageable through IAM. Writers may only
  # generate data keys, readers only decrypt, and both only through S3.
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "AccountAdministration"
        Effect    = "Allow"
        Principal = { AWS = "arn:${data.aws_partition.current.partition}:iam::${data.aws_caller_identity.current[0].account_id}:root" }
        Action    = "kms:*"
        Resource  = "*"
      },
      {
        Sid       = "WritersGenerateDataKeysThroughS3"
        Effect    = "Allow"
        Principal = { AWS = var.node_keys_backup.writers }
        Action    = "kms:GenerateDataKey"
        Resource  = "*"
        Condition = { StringEquals = { "kms:ViaService" = "s3.${var.region}.amazonaws.com" } }
      },
      {
        Sid       = "ReadersDecryptThroughS3"
        Effect    = "Allow"
        Principal = { AWS = var.node_keys_backup.readers }
        Action    = "kms:Decrypt"
        Resource  = "*"
        Condition = { StringEquals = { "kms:ViaService" = "s3.${var.region}.amazonaws.com" } }
      },
    ]
  })

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket" "node_keys" {
  count = local.backup_on ? 1 : 0

  bucket_prefix       = "${var.name_prefix}-node-keys-"
  object_lock_enabled = true

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_ownership_controls" "node_keys" {
  count = local.backup_on ? 1 : 0

  bucket = aws_s3_bucket.node_keys[0].id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_public_access_block" "node_keys" {
  count = local.backup_on ? 1 : 0

  bucket                  = aws_s3_bucket.node_keys[0].id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "node_keys" {
  count = local.backup_on ? 1 : 0

  bucket = aws_s3_bucket.node_keys[0].id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "node_keys" {
  count = local.backup_on ? 1 : 0

  bucket = aws_s3_bucket.node_keys[0].id

  rule {
    bucket_key_enabled = true

    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.node_keys[0].arn
    }
  }
}

# Clears uploads that never completed. No rule expires an archive.
resource "aws_s3_bucket_lifecycle_configuration" "node_keys" {
  count = local.backup_on ? 1 : 0

  bucket = aws_s3_bucket.node_keys[0].id

  rule {
    id     = "abort-incomplete-uploads"
    status = "Enabled"

    filter {}

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

resource "aws_s3_bucket_object_lock_configuration" "node_keys" {
  count = local.backup_on ? 1 : 0

  bucket = aws_s3_bucket.node_keys[0].id

  rule {
    default_retention {
      mode = "GOVERNANCE"
      days = var.node_keys_backup.retention_days
    }
  }

  depends_on = [aws_s3_bucket_versioning.node_keys]
}

resource "aws_s3_bucket_policy" "node_keys" {
  count = local.backup_on ? 1 : 0

  bucket = aws_s3_bucket.node_keys[0].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "DenyInsecureTransport"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:*"
        Resource  = [aws_s3_bucket.node_keys[0].arn, "${aws_s3_bucket.node_keys[0].arn}/*"]
        Condition = { Bool = { "aws:SecureTransport" = "false" } }
      },
      {
        Sid       = "DenyDeleteAndLockBypass"
        Effect    = "Deny"
        Principal = "*"
        Action    = ["s3:DeleteObject", "s3:DeleteObjectVersion", "s3:BypassGovernanceRetention"]
        Resource  = "${aws_s3_bucket.node_keys[0].arn}/*"
      },
      {
        Sid       = "WritersAddObjects"
        Effect    = "Allow"
        Principal = { AWS = var.node_keys_backup.writers }
        Action    = "s3:PutObject"
        Resource  = "${aws_s3_bucket.node_keys[0].arn}/*"
      },
      {
        Sid       = "ReadersReadObjects"
        Effect    = "Allow"
        Principal = { AWS = var.node_keys_backup.readers }
        Action    = ["s3:GetObject", "s3:GetObjectVersion"]
        Resource  = "${aws_s3_bucket.node_keys[0].arn}/*"
      },
      {
        Sid       = "ReadersListBucket"
        Effect    = "Allow"
        Principal = { AWS = var.node_keys_backup.readers }
        Action    = ["s3:ListBucket", "s3:ListBucketVersions", "s3:GetBucketLocation"]
        Resource  = aws_s3_bucket.node_keys[0].arn
      },
    ]
  })

  depends_on = [aws_s3_bucket_public_access_block.node_keys]
}
