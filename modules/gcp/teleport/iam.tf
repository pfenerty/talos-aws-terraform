# The VM's identity. Teleport reaches Firestore and Cloud Storage through the
# metadata server's credentials for it, so no key file exists anywhere.
resource "google_service_account" "this" {
  project      = var.project_id
  account_id   = var.name
  display_name = "Teleport auth and proxy"
}

# Firestore permissions are project-level: there is no per-database binding
# for the (default) database. datastore.user reads and writes documents, and
# indexAdmin lets Teleport create the composite indexes it needs.
resource "google_project_iam_member" "firestore" {
  for_each = toset(["roles/datastore.user", "roles/datastore.indexAdmin"])

  project = var.project_id
  role    = each.value
  member  = google_service_account.this.member
}

# Only this bucket. legacyBucketReader adds storage.buckets.get, which
# Teleport checks at startup.
resource "google_storage_bucket_iam_member" "sessions" {
  for_each = toset(["roles/storage.objectAdmin", "roles/storage.legacyBucketReader"])

  bucket = google_storage_bucket.sessions.name
  role   = each.value
  member = google_service_account.this.member
}

resource "google_project_iam_member" "observability" {
  for_each = toset(["roles/logging.logWriter", "roles/monitoring.metricWriter"])

  project = var.project_id
  role    = each.value
  member  = google_service_account.this.member
}
