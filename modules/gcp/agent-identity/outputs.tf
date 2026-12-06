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
