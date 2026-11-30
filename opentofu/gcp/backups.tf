# Two opt-in features, both off by default. The node VM gets no permission on
# either: its service account holds no roles.

# --- node_keys_backup --------------------------------------------------------

# The archives are uploaded from a workstation by the people in writers, who
# can only add objects, and read by the people in readers. Each object is
# encrypted with a key made here. The retention policy is not locked: locking
# one is permanent and is the operator's decision to take later.
resource "google_kms_key_ring" "node_keys" {
  count = var.node_keys_backup.enabled ? 1 : 0

  name     = "${var.name_prefix}-node-keys"
  location = var.region

  lifecycle {
    prevent_destroy = true
  }
}

resource "google_kms_crypto_key" "node_keys" {
  count = var.node_keys_backup.enabled ? 1 : 0

  name            = "node-keys"
  key_ring        = google_kms_key_ring.node_keys[0].id
  purpose         = "ENCRYPT_DECRYPT"
  rotation_period = "7776000s"

  lifecycle {
    prevent_destroy = true
  }
}

# The Cloud Storage service agent of the project encrypts and decrypts the
# objects with that key.
data "google_storage_project_service_account" "gcs" {
  count = var.node_keys_backup.enabled ? 1 : 0
}

resource "google_kms_crypto_key_iam_member" "gcs_agent" {
  count = var.node_keys_backup.enabled ? 1 : 0

  crypto_key_id = google_kms_crypto_key.node_keys[0].id
  role          = "roles/cloudkms.cryptoKeyEncrypterDecrypter"
  member        = "serviceAccount:${data.google_storage_project_service_account.gcs[0].email_address}"
}

resource "google_storage_bucket" "node_keys" {
  count = var.node_keys_backup.enabled ? 1 : 0

  name                        = "${var.project}-${var.name_prefix}-node-keys"
  location                    = var.region
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"

  versioning {
    enabled = true
  }

  retention_policy {
    retention_period = var.node_keys_backup.retention_days * 86400
    is_locked        = false
  }

  encryption {
    default_kms_key_name = google_kms_crypto_key.node_keys[0].id
  }

  # The key must be usable by the agent before the bucket names it.
  depends_on = [google_kms_crypto_key_iam_member.gcs_agent]

  lifecycle {
    prevent_destroy = true
  }
}

resource "google_storage_bucket_iam_member" "node_keys_writer" {
  for_each = var.node_keys_backup.enabled ? toset(var.node_keys_backup.writers) : toset([])

  bucket = google_storage_bucket.node_keys[0].name
  role   = "roles/storage.objectCreator"
  member = each.value
}

resource "google_storage_bucket_iam_member" "node_keys_reader" {
  for_each = var.node_keys_backup.enabled ? toset(var.node_keys_backup.readers) : toset([])

  bucket = google_storage_bucket.node_keys[0].name
  role   = "roles/storage.objectViewer"
  member = each.value
}

# --- data_disk_snapshots -----------------------------------------------------

# Snapshots are incremental. A schedule's snapshots outlive the disk
# (KEEP_AUTO_SNAPSHOTS) until their retention ends.
resource "google_compute_resource_policy" "data_daily" {
  count = var.data_disk_snapshots.enabled ? 1 : 0

  name   = "${var.name_prefix}-validator-data-daily"
  region = var.region

  snapshot_schedule_policy {
    schedule {
      daily_schedule {
        days_in_cycle = 1
        start_time    = "03:00"
      }
    }

    retention_policy {
      max_retention_days    = var.data_disk_snapshots.daily_retention
      on_source_disk_delete = "KEEP_AUTO_SNAPSHOTS"
    }
  }
}

# Months are kept as 31 days each, so a month's snapshot is never dropped early.
resource "google_compute_resource_policy" "data_monthly" {
  count = var.data_disk_snapshots.enabled && var.data_disk_snapshots.monthly_retention > 0 ? 1 : 0

  name   = "${var.name_prefix}-validator-data-monthly"
  region = var.region

  snapshot_schedule_policy {
    schedule {
      monthly_schedule {
        months_in_cycle = 1
        days_in_month   = 1
        start_time      = "04:00"
      }
    }

    retention_policy {
      max_retention_days    = var.data_disk_snapshots.monthly_retention * 31
      on_source_disk_delete = "KEEP_AUTO_SNAPSHOTS"
    }
  }
}

resource "google_compute_disk_resource_policy_attachment" "data_daily" {
  count = var.data_disk_snapshots.enabled ? 1 : 0

  name = google_compute_resource_policy.data_daily[0].name
  disk = google_compute_disk.data.name
  zone = local.zone
}

resource "google_compute_disk_resource_policy_attachment" "data_monthly" {
  count = var.data_disk_snapshots.enabled && var.data_disk_snapshots.monthly_retention > 0 ? 1 : 0

  name = google_compute_resource_policy.data_monthly[0].name
  disk = google_compute_disk.data.name
  zone = local.zone
}
