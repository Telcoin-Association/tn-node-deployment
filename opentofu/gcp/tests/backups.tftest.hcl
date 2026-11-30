# node_keys_backup and data_disk_snapshots: nothing by default, and the
# shape of what each builds.

mock_provider "google" {

  override_data {
    target = data.google_compute_image.ubuntu
    values = { self_link = "https://www.googleapis.com/compute/v1/projects/ubuntu-os-cloud/global/images/ubuntu-2604-lts-amd64-v20261101" }
  }

  override_data {
    target = data.google_compute_machine_types.validator
    values = { machine_types = [{ name = "c3-standard-8", guest_cpus = 8, memory_mb = 32768 }] }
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

run "disabled_by_default" {
  command = plan

  assert {
    condition = (
      length(google_storage_bucket.node_keys) == 0 && length(google_kms_key_ring.node_keys) == 0 &&
      length(google_kms_crypto_key.node_keys) == 0 && length(google_kms_crypto_key_iam_member.gcs_agent) == 0 &&
      length(google_storage_bucket_iam_member.node_keys_writer) == 0 && length(google_storage_bucket_iam_member.node_keys_reader) == 0 &&
      length(data.google_storage_project_service_account.gcs) == 0
    )
    error_message = "node_keys_backup off creates no bucket, key or grant."
  }

  assert {
    condition = (
      length(google_compute_resource_policy.data_daily) == 0 && length(google_compute_resource_policy.data_monthly) == 0 &&
      length(google_compute_disk_resource_policy_attachment.data_daily) == 0 && length(google_compute_disk_resource_policy_attachment.data_monthly) == 0
    )
    error_message = "data_disk_snapshots off creates no schedule."
  }

  assert {
    condition     = output.node_keys_backup == null && output.data_disk_snapshots == null
    error_message = "Both outputs are null when the features are off."
  }
}

run "node_keys_backup_on" {
  command = plan

  variables {
    node_keys_backup = {
      enabled        = true
      writers        = ["user:uploader@example.org"]
      readers        = ["group:readers@example.org", "user:auditor@example.org"]
      retention_days = 30
    }
  }

  assert {
    condition = (
      google_storage_bucket.node_keys[0].name == "tn-test-project-telcoin-node-keys" &&
      google_storage_bucket.node_keys[0].uniform_bucket_level_access == true &&
      google_storage_bucket.node_keys[0].public_access_prevention == "enforced" &&
      google_storage_bucket.node_keys[0].versioning[0].enabled == true &&
      google_storage_bucket.node_keys[0].retention_policy[0].retention_period == 30 * 86400 &&
      google_storage_bucket.node_keys[0].retention_policy[0].is_locked == false &&
      google_storage_bucket.node_keys[0].force_destroy == false
    )
    error_message = "The bucket is versioned, uniform, never public, and keeps objects for retention_days without a locked policy."
  }

  assert {
    condition = (
      google_storage_bucket.node_keys[0].encryption[0].default_kms_key_name == google_kms_crypto_key.node_keys[0].id &&
      google_kms_crypto_key.node_keys[0].key_ring == google_kms_key_ring.node_keys[0].id &&
      google_kms_crypto_key.node_keys[0].purpose == "ENCRYPT_DECRYPT" &&
      google_kms_crypto_key_iam_member.gcs_agent[0].role == "roles/cloudkms.cryptoKeyEncrypterDecrypter" &&
      google_kms_crypto_key_iam_member.gcs_agent[0].crypto_key_id == google_kms_crypto_key.node_keys[0].id
    )
    error_message = "The bucket's default key is the one made here, and the Cloud Storage service agent may use it."
  }

  assert {
    condition = (
      toset(keys(google_storage_bucket_iam_member.node_keys_writer)) == toset(["user:uploader@example.org"]) &&
      alltrue([for m in google_storage_bucket_iam_member.node_keys_writer : m.role == "roles/storage.objectCreator"]) &&
      toset(keys(google_storage_bucket_iam_member.node_keys_reader)) == toset(["group:readers@example.org", "user:auditor@example.org"]) &&
      alltrue([for m in google_storage_bucket_iam_member.node_keys_reader : m.role == "roles/storage.objectViewer"])
    )
    error_message = "Writers get objectCreator and readers objectViewer, on the bucket alone."
  }

  assert {
    condition     = output.node_keys_backup == { location = "gs://tn-test-project-telcoin-node-keys", key = google_kms_crypto_key.node_keys[0].id }
    error_message = "The output names the bucket and the key."
  }

  assert {
    condition     = output.data_disk_snapshots == null
    error_message = "node_keys_backup does not turn on snapshots."
  }
}

run "snapshots_on" {
  command = plan

  variables {
    data_disk_snapshots = { enabled = true, daily_retention = 7, monthly_retention = 6 }
  }

  assert {
    condition = (
      length(google_compute_resource_policy.data_daily) == 1 &&
      one(google_compute_resource_policy.data_daily[0].snapshot_schedule_policy).schedule[0].daily_schedule[0].days_in_cycle == 1 &&
      one(google_compute_resource_policy.data_daily[0].snapshot_schedule_policy).retention_policy[0].max_retention_days == 7
    )
    error_message = "A daily schedule keeps daily_retention days."
  }

  assert {
    condition = (
      length(google_compute_resource_policy.data_monthly) == 1 &&
      one(google_compute_resource_policy.data_monthly[0].snapshot_schedule_policy).schedule[0].monthly_schedule[0].months_in_cycle == 1 &&
      one(google_compute_resource_policy.data_monthly[0].snapshot_schedule_policy).retention_policy[0].max_retention_days == 6 * 31
    )
    error_message = "A monthly schedule keeps monthly_retention months of 31 days."
  }

  assert {
    condition = (
      google_compute_disk_resource_policy_attachment.data_daily[0].disk == "telcoin-validator-data" &&
      google_compute_disk_resource_policy_attachment.data_monthly[0].disk == "telcoin-validator-data" &&
      google_compute_disk_resource_policy_attachment.data_daily[0].zone == "us-central1-a"
    )
    error_message = "Both schedules are attached to the validator's data disk."
  }

  assert {
    condition     = output.data_disk_snapshots == { policy = google_compute_resource_policy.data_daily[0].id } && output.node_keys_backup == null
    error_message = "The output names the daily policy, and only snapshots are on."
  }
}

run "snapshots_without_monthly" {
  command = plan

  variables {
    data_disk_snapshots = { enabled = true, daily_retention = 14, monthly_retention = 0 }
  }

  assert {
    condition = (
      length(google_compute_resource_policy.data_daily) == 1 && length(google_compute_resource_policy.data_monthly) == 0 &&
      length(google_compute_disk_resource_policy_attachment.data_daily) == 1 && length(google_compute_disk_resource_policy_attachment.data_monthly) == 0
    )
    error_message = "monthly_retention 0 builds the daily schedule only."
  }
}
