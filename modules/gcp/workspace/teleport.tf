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

# The agent user's Teleport identity: a bot. tbot on the VM joins as it with
# the same GCP join method as the node (the VM's Google identity, which the
# agent user itself can't reach), and gets short-lived JWT-SVIDs for one
# workload identity, which Google exchanges for the agent's service account.
# The role grants that and nothing else: no logins, no nodes, no clusters.
#   tofu output -raw workspace_teleport_agent_resources | tctl create -f
locals {
  agent_name       = "${var.name}-agent"
  agent_token_name = "${var.name}-agent-gcp"

  teleport_agent_resources = join("---\n", [
    yamlencode({
      kind    = "role"
      version = "v7"
      metadata = {
        name        = local.agent_name
        description = "Coding agents on ${var.name}: their workload identity only"
      }
      spec = {
        allow = {
          workload_identity_labels = { workload = local.agent_name }
          rules = [{
            resources = ["workload_identity"]
            verbs     = ["list", "read"]
          }]
        }
      }
    }),
    yamlencode({
      kind     = "bot"
      version  = "v1"
      metadata = { name = local.agent_name }
      spec     = { roles = [local.agent_name] }
    }),
    yamlencode({
      kind    = "workload_identity"
      version = "v1"
      metadata = {
        name   = local.agent_name
        labels = { workload = local.agent_name }
      }
      spec = {
        spiffe = { id = var.agent_identity.spiffe_path }
      }
    }),
    yamlencode({
      kind     = "token"
      version  = "v2"
      metadata = { name = local.agent_token_name }
      spec = {
        roles       = ["Bot"]
        bot_name    = local.agent_name
        join_method = "gcp"
        gcp = {
          allow = [{
            project_ids      = [var.project_id]
            locations        = [local.zone]
            service_accounts = [google_service_account.this.email]
          }]
        }
      }
    }),
  ])
}
