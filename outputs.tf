output "teleport_proxy_addr" {
  description = "The Teleport proxy, as tsh and agents take it."
  value       = module.teleport.proxy_addr
}

output "teleport_public_ip" {
  description = "The proxy's static IP. teleport.pfenerty.dev and *.teleport.pfenerty.dev must resolve to it (Cloudflare, DNS-only)."
  value       = module.teleport.public_ip
}

output "teleport_ssh" {
  description = "Host shell for administration, through IAP."
  value       = "gcloud compute ssh ${module.teleport.instance_name} --zone ${module.teleport.zone} --tunnel-through-iap --project ${local.project_id}"
}

output "workspace_teleport_token" {
  description = "The dev workspace's Teleport join token. Apply once: tofu output -raw workspace_teleport_token | tctl create -f"
  value       = module.workspace.teleport_join_token
}

output "workspace_instance_template" {
  description = "The template scripts/devbox creates the dev workspace VM from."
  value       = module.workspace.instance_template
}
