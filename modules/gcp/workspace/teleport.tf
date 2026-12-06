locals {
  join_token_name = "${var.name}-gcp"
}

# Applied to Teleport, not to Google Cloud:
#   tofu output -raw workspace_teleport_token | tctl create -f
# A GCP join token isn't a secret: it names who may join, and the proof is the
# VM's identity token, which Google signs.
locals {
  teleport_join_token = yamlencode({
    kind    = "token"
    version = "v2"
    metadata = {
      name = local.join_token_name
    }
    spec = {
      roles       = ["Node"]
      join_method = "gcp"
      gcp = {
        allow = [{
          project_ids      = [var.project_id]
          locations        = [local.zone]
          service_accounts = [google_service_account.this.email]
        }]
      }
    }
  })
}
