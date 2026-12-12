output "service_account_email" {
  description = "The agent's service account. Grant it what agents may do."
  value       = google_service_account.agent.email
}

output "service_account_member" {
  description = "The agent's service account as an IAM member."
  value       = google_service_account.agent.member
}

output "spiffe_path" {
  description = "Path of the agent's SPIFFE ID."
  value       = var.spiffe_path
}

output "spiffe_id" {
  description = "The agent's full SPIFFE ID."
  value       = local.spiffe_id
}

output "jwt_audience" {
  description = "The audience tbot must request for the agent's JWT."
  value       = "https://iam.googleapis.com/${local.provider_name}"
}

output "jwt_path" {
  description = "Where tbot must write the JWT."
  value       = var.jwt_path
}

output "credential_config" {
  description = "The agent's Google credential configuration (JSON). Not a secret."
  value       = local.credential_config
}

output "secret_ids" {
  description = "Secrets the agent can read. Each needs its value added by hand."
  value       = { for k, s in google_secret_manager_secret.agent : k => s.secret_id }
}

output "anthropic_api_key_secret" {
  description = "The secret holding the agents' Claude API key, or null if it isn't one of var.secrets."
  value       = try(google_secret_manager_secret.agent["agent-anthropic-api-key"].secret_id, null)
}

output "claude_oauth_token_secret" {
  description = "The secret holding a `claude setup-token` token for agents, or null if it isn't one of var.secrets."
  value       = try(google_secret_manager_secret.agent["agent-claude-oauth-token"].secret_id, null)
}

output "github_app_key_secret" {
  description = "The secret holding the agents' GitHub App private key, or null if it isn't one of var.secrets."
  value       = try(google_secret_manager_secret.agent["agent-github-app-key"].secret_id, null)
}
