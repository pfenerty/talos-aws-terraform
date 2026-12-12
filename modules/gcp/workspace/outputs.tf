output "teleport_join_token" {
  description = "The Teleport GCP join token resource for this VM, as YAML. Apply it once with `tctl create -f`. Not a secret."
  value       = local.teleport_join_token
}

output "instance_template" {
  description = "The instance template scripts/devbox creates the VM from."
  value       = google_compute_instance_template.this.name
}

output "zone" {
  description = "The VM's zone."
  value       = local.zone
}

output "name" {
  description = "The VM's name and Teleport node name."
  value       = var.name
}

output "data_disk" {
  description = "The persistent data disk."
  value       = google_compute_disk.data.name
}

output "service_account_email" {
  description = "The VM's service account, which the Teleport join token admits."
  value       = google_service_account.this.email
}

output "teleport_agent_resources" {
  description = "The agent's Teleport role, bot, workload identity and bot join token, as YAML. Apply with `tctl create -f`. Not secret."
  value       = local.teleport_agent_resources
}

output "github_app_key_secret" {
  description = "The secret to put the agents' GitHub App private key in, or null without agent_github_app."
  value       = try(google_secret_manager_secret.github_app_key[0].secret_id, null)
}
