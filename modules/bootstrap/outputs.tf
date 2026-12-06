# Read off the resource rather than off var.flux.enabled: the flux variable
# is sensitive as a whole because it carries the deploy key, and deriving the
# output from it would mark this path sensitive too. The path is the project
# name, not a secret.
output "flux_path" {
  value       = one(flux_bootstrap_git.this[*].path)
  description = "Path inside the Flux bootstrap repository this cluster syncs from."
}

output "teleport_provision_token" {
  value = var.teleport.enabled ? yamlencode({
    kind    = "token"
    version = "v2"
    metadata = {
      name = local.teleport.token_name
    }
    spec = {
      roles       = ["Kube"]
      join_method = "kubernetes"
      kubernetes = {
        type  = "oidc"
        oidc  = { issuer = local.teleport.issuer_url }
        allow = [{ service_account = local.teleport.service_account }]
      }
    }
  }) : null
  description = "Teleport join token for this cluster's Kubernetes agent, as YAML for `tctl create`. Null unless teleport is enabled. It admits only the agent's service account, verified against the cluster's public OIDC issuer, so it carries no secret."
}

output "cluster_healthy" {
  value       = data.talos_cluster_health.this.id
  description = "Set once the cluster has reported healthy. Depend on this to order work after the cluster is usable."
}
