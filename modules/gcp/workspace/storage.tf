# Everything worth keeping: /home (checkouts, ~/.claude, credentials),
# Docker's images and volumes, and the Teleport node's identity. The VM formats it on first use and mounts it at /data.
resource "google_compute_disk" "data" {
  project = var.project_id
  name    = "${var.name}-data"
  zone    = local.zone
  type    = "hyperdisk-balanced"
  size    = var.data_disk_size
  labels  = var.labels

  lifecycle {
    prevent_destroy = true
  }
}

resource "google_compute_resource_policy" "snapshots" {
  project = var.project_id
  name    = "${var.name}-daily"
  region  = var.region

  snapshot_schedule_policy {
    schedule {
      daily_schedule {
        days_in_cycle = 1
        start_time    = "08:00"
      }
    }

    retention_policy {
      max_retention_days    = var.snapshot_retention_days
      on_source_disk_delete = "KEEP_AUTO_SNAPSHOTS"
    }

    snapshot_properties {
      labels            = var.labels
      storage_locations = [var.region]
    }
  }
}

resource "google_compute_disk_resource_policy_attachment" "snapshots" {
  project = var.project_id
  name    = google_compute_resource_policy.snapshots.name
  disk    = google_compute_disk.data.name
  zone    = local.zone
}
