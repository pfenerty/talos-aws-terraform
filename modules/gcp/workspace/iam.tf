# The VM's identity. It's what the Teleport GCP join method checks: the proxy
# admits a node only if its Google-signed identity token names this service
# account, this project and this zone. Nothing secret is stored on the VM.
resource "google_service_account" "this" {
  project      = var.project_id
  account_id   = var.name
  display_name = "Cloud dev workspace"
}

resource "google_project_iam_member" "observability" {
  for_each = toset(["roles/logging.logWriter", "roles/monitoring.metricWriter"])

  project = var.project_id
  role    = each.value
  member  = google_service_account.this.member
}
