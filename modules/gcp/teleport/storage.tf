# Firestore in Native mode holds cluster state and the audit log, as two
# collections. A project has one (default) database, and Teleport's Firestore
# backend uses it. Teleport creates the composite indexes it needs on first
# start, which is why its role includes index administration.
resource "google_firestore_database" "this" {
  project     = var.project_id
  name        = "(default)"
  location_id = var.region
  type        = "FIRESTORE_NATIVE"

  point_in_time_recovery_enablement = "POINT_IN_TIME_RECOVERY_ENABLED"
  delete_protection_state           = var.deletion_protection ? "DELETE_PROTECTION_ENABLED" : "DELETE_PROTECTION_DISABLED"
  deletion_policy                   = "DELETE"
}

resource "google_storage_bucket" "sessions" {
  project  = var.project_id
  name     = local.sessions_bucket
  location = var.region
  labels   = var.labels

  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"

  # Refuses to be destroyed while it holds recordings, unless protection is off.
  force_destroy = !var.deletion_protection

  versioning {
    enabled = true
  }

  lifecycle_rule {
    condition {
      num_newer_versions = 3
      with_state         = "ARCHIVED"
    }
    action {
      type = "Delete"
    }
  }
}
