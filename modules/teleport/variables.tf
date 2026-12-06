variable "name" {
  type        = string
  default     = "teleport"
  description = "Prefix for every AWS resource this module creates. Renaming it replaces them all, the DynamoDB tables and the session recording bucket included."

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{0,30}[a-z0-9]$", var.name))
    error_message = "name must be 2-32 lowercase alphanumerics and hyphens, starting with a letter: it prefixes an S3 bucket name."
  }
}

variable "domain" {
  type        = string
  description = "The Teleport proxy's public DNS name, for example `teleport.example.com`. It is also the Teleport cluster's name, which can never change once the cluster has started: it is baked into every certificate the cluster issues. A cluster's `teleport.proxy_addr` is this name on port 443."

  validation {
    condition     = can(regex("^([a-z0-9]([a-z0-9-]*[a-z0-9])?\\.)+[a-z]{2,}$", var.domain))
    error_message = "domain must be a lowercase DNS name, for example \"teleport.example.com\"."
  }
}

variable "acme_email" {
  type        = string
  description = "Contact address for the Let's Encrypt account Teleport obtains its TLS certificate with."

  validation {
    condition     = can(regex("^[^@\\s]+@[^@\\s]+$", var.acme_email))
    error_message = "acme_email must be an email address."
  }
}

variable "route53_zone_id" {
  type        = string
  default     = null
  description = "Route 53 hosted zone to create `domain` and `*.domain` in, pointing at the server's Elastic IP. Leave null to create the records elsewhere, from the public_ip output. Teleport cannot get a certificate until `domain` resolves to the server."
}

# renovate: datasource=github-releases depName=gravitational/teleport extractVersion=^v(?<version>.+)$
variable "teleport_version" {
  type        = string
  default     = "18.11.15"
  description = "Teleport version to install, from Teleport's signed package repository. Keep it at or above the agent chart version in the Flux repository: an agent may be one major version behind the auth service, never ahead. Changing it replaces the instance, which keeps every piece of cluster state, because that lives in DynamoDB and S3."

  validation {
    condition     = can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+$", var.teleport_version))
    error_message = "teleport_version must be a bare version such as \"18.11.15\", without a leading v."
  }
}

variable "instance_type" {
  type        = string
  default     = "t3.small"
  description = "Instance type. Teleport wants 2 GiB of memory for a small cluster. Must match architecture."
}

variable "architecture" {
  type        = string
  default     = "amd64"
  description = "CPU architecture of instance_type: amd64 or arm64."

  validation {
    condition     = contains(["amd64", "arm64"], var.architecture)
    error_message = "architecture must be amd64 or arm64."
  }
}

variable "root_volume_size" {
  type        = number
  default     = 20
  description = "Root volume size in GiB. Nothing durable is kept on it."
}

variable "vpc_cidr" {
  type        = string
  default     = "10.250.0.0/24"
  description = "CIDR of the server's own VPC. Nothing peers with it: clusters reach the proxy over the internet, the same way users do, so it only has to be valid."

  validation {
    condition     = can(cidrnetmask(var.vpc_cidr))
    error_message = "vpc_cidr must be a valid IPv4 CIDR block."
  }
}

variable "availability_zone" {
  type        = string
  default     = null
  description = "Availability Zone for the server. Defaults to the region's first available zone; pin it so a new zone appearing cannot move the subnet."
}

variable "allowed_cidrs" {
  type        = list(string)
  default     = ["0.0.0.0/0"]
  description = "CIDRs allowed to reach the proxy on port 443. Every cluster's agent dials in from its nodes' public addresses, and every user's tsh connects from wherever they are, so the default is the internet. Narrowing it also blocks Let's Encrypt's TLS-ALPN-01 validation, and with it certificate renewal."

  validation {
    condition     = length(var.allowed_cidrs) > 0 && alltrue([for c in var.allowed_cidrs : can(cidrnetmask(c))])
    error_message = "allowed_cidrs must be a non-empty list of IPv4 CIDR blocks."
  }
}

variable "retention_period" {
  type        = string
  default     = "365d"
  description = "How long Teleport keeps audit events in DynamoDB, as a duration such as `365d`. Session recordings in S3 are not expired by this."

  validation {
    condition     = can(regex("^[0-9]+(h|d)$", var.retention_period))
    error_message = "retention_period must be a duration in hours or days, for example \"365d\"."
  }
}

variable "deletion_protection" {
  type        = bool
  default     = true
  description = "Protect the DynamoDB tables from deletion and keep the session recording bucket from being destroyed while it holds objects. They hold the cluster's certificate authorities, users and audit trail. Set to false, and apply, before destroying the module."
}

variable "tags" {
  type        = map(string)
  default     = {}
  description = "Tags applied to every resource this module creates."
}
