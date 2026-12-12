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

# The agents' GitHub App private key (var.agent_github_app). Only the VM's own
# identity reads it, which on the VM means root: the agent user is firewalled
# off the metadata server, so it can't act as this service account. Root's
# devbox-github-mint signs with the key and hands agent installation tokens.
# The value is added by hand (gcloud secrets versions add), never through
# Terraform.
resource "google_secret_manager_secret" "github_app_key" {
  count = var.agent_github_app == null ? 0 : 1

  project   = var.project_id
  secret_id = "agent-github-app-key"
  labels    = { purpose = "devbox-agent" }
  annotations = {
    description = "Private key (PEM) of the GitHub App agents push with. Read only by the devbox VM (root), which mints 1-hour installation tokens for the agent user"
  }

  replication {
    auto {}
  }
}

resource "google_secret_manager_secret_iam_member" "github_app_key" {
  count = var.agent_github_app == null ? 0 : 1

  project   = var.project_id
  secret_id = google_secret_manager_secret.github_app_key[0].secret_id
  role      = "roles/secretmanager.secretAccessor"
  member    = google_service_account.this.member
}
