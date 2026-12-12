variable "project_id" {
  type        = string
  description = "Google Cloud project for the pool and the service account."
}

variable "name" {
  type        = string
  default     = "devbox-agent"
  description = "The agent's service account ID."
}

variable "teleport_cluster_name" {
  type        = string
  description = "The Teleport cluster's name: the JWT issuer's host and the SPIFFE trust domain."
}

variable "spiffe_path" {
  type        = string
  default     = "/devbox/agent"
  description = "Path of the agent's SPIFFE ID, as the Teleport workload_identity resource sets it."
  validation {
    condition     = startswith(var.spiffe_path, "/")
    error_message = "spiffe_path must start with /."
  }
}

variable "pool_id" {
  type        = string
  default     = "teleport"
  description = "ID of the workload identity pool and its provider. A deleted ID can't be reused for 30 days."
}

variable "jwt_path" {
  type        = string
  default     = "/run/devbox-agent/creds/jwt_svid"
  description = "Where tbot writes the JWT on the workload, for the credential configuration."
}

variable "secrets" {
  type = map(string)
  default = {
    agent-anthropic-api-key  = "Claude API key from the Anthropic Console's agents workspace, for Claude Code as the agent user"
    agent-claude-oauth-token = "Claude Code token for the user's subscription (claude setup-token), for Claude Code as the agent user"
    agent-github-app-key     = "Private key (PEM) of the GitHub App agents push with; the devbox trades it for 1-hour installation tokens"
  }
  description = "Secrets the agent may read, by ID, with what each holds. Only the containers are created; add each value with gcloud."
}
