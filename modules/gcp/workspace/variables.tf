variable "project_id" {
  type        = string
  description = "Google Cloud project to build in."
}

variable "region" {
  type        = string
  default     = "us-central1"
  description = "Region for the subnet and the snapshot schedule."
}

variable "zone" {
  type        = string
  default     = null
  description = "Zone for the VM and its data disk, which must share one. Defaults to <region>-a. The data disk can't move zones without a snapshot and restore, so pin it."
}

variable "name" {
  type        = string
  default     = "devbox"
  description = "Name of the VM and every resource here, and the VM's Teleport node name."
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.name))
    error_message = "name must be 6-30 lowercase alphanumerics and hyphens, starting with a letter: it is also a service account ID."
  }
}

variable "teleport_proxy_addr" {
  type        = string
  description = "The Teleport proxy the VM joins, as host:443. modules/gcp/teleport's proxy_addr output."
}

# renovate: datasource=github-releases depName=gravitational/teleport extractVersion=^v(?<version>.+)$
variable "teleport_version" {
  type        = string
  default     = "18.11.15"
  description = "Teleport node version. Keep it at or below the auth service's version."
  validation {
    condition     = can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+$", var.teleport_version))
    error_message = "teleport_version must be a bare version such as \"18.11.15\"."
  }
}

variable "machine_type" {
  type        = string
  default     = "c4a-standard-8"
  description = "Machine type. The default is 8 Axion Arm vCPUs and 32 GB. C4A takes only Hyperdisk, which is what both disks here are. The image must match its architecture."
}

variable "image" {
  type        = string
  default     = "ubuntu-os-cloud/ubuntu-2404-lts-arm64"
  description = "Boot image or image family. Must match machine_type's architecture."
}

variable "spot" {
  type        = bool
  default     = true
  description = "Run as a Spot VM: much cheaper, and Google may stop it with 30 seconds' notice. The data disk is unaffected; `devbox up` makes a new VM."
}

variable "boot_disk_size" {
  type        = number
  default     = 30
  description = "Boot disk size in GiB. It's recreated with every VM and holds nothing worth keeping."
}

variable "data_disk_size" {
  type        = number
  default     = 200
  description = "Data disk size in GiB: /home and Docker. It can grow later without downtime (resize2fs on the VM), never shrink."
}

variable "snapshot_retention_days" {
  type        = number
  default     = 7
  description = "How long daily snapshots of the data disk are kept."
}

variable "idle_minutes" {
  type        = number
  default     = 30
  description = "Minutes of continuous idleness before the VM powers itself off. Checked every 5 minutes."
}

variable "max_uptime_hours" {
  type        = number
  default     = 12
  description = "Hard cap on a VM's uptime, whatever the idle check says."
}

variable "subnet_cidr" {
  type        = string
  default     = "10.251.0.0/24"
  description = "CIDR of the workspace's own subnet. Distinct from the Teleport network's, in case they're ever routed together."
  validation {
    condition     = can(cidrnetmask(var.subnet_cidr))
    error_message = "subnet_cidr must be a valid IPv4 CIDR block."
  }
}

variable "labels" {
  type        = map(string)
  default     = {}
  description = "Labels applied to every resource here that takes them."
}

variable "agent_identity" {
  type = object({
    spiffe_path       = string
    jwt_audience      = string
    jwt_path          = string
    credential_config = string
    # Secret Manager secrets with agent's Claude credentials: the Console
    # agents workspace's API key, and a `claude setup-token` token for your
    # subscription. agent_claude_auth picks the one in use.
    anthropic_api_key_secret  = optional(string)
    claude_oauth_token_secret = optional(string)
  })
  description = "The coding agents' identity, from modules/gcp/agent-identity: tbot on the VM gets the agent user JWTs for this SPIFFE path and audience, and its Google credential configuration reads them."
}

variable "agent_claude_auth" {
  type        = string
  default     = "subscription"
  description = "How the agent user's Claude Code authenticates. subscription: your Claude plan, through a `claude setup-token` token (agent_identity.claude_oauth_token_secret); its usage counts against your plan and is yours at Anthropic. api_key: the Anthropic Console agents workspace's API key (agent_identity.anthropic_api_key_secret), billed and logged apart from you."
  validation {
    condition     = contains(["subscription", "api_key"], var.agent_claude_auth)
    error_message = "agent_claude_auth must be subscription or api_key."
  }
}

variable "dev_git" {
  type = object({
    name        = string
    email       = string
    signing_key = string
  })
  default     = null
  description = "dev's git identity: name, email, and the SSH public key commits and tags are signed with (an `ssh-ed25519 ...` line). The private key stays on your Mac; git on the box signs through the ssh-agent Rex or `ssh -A` forwards. null: leave dev's git config alone."
}

variable "agent_github_app" {
  type = object({
    client_id     = string
    default_owner = string
  })
  default     = null
  description = "The GitHub App the agent user pushes and opens PRs with: its client ID (Iv23...), and the account whose installation gh uses outside a GitHub checkout. Its private key goes in the secret this module creates (github_app_key_secret output), which only the VM's root can read: the agent user gets tokens from a root helper, never the key. git and gh get 1-hour installation tokens for the repo's owner, so the app reaches only the repos it's installed on. null: no GitHub access for agents."
}
