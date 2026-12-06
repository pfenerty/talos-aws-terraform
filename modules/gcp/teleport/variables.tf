variable "project_id" {
  type        = string
  description = "Google Cloud project to build in. Its (default) Firestore database becomes Teleport's backend, so give Teleport a project that doesn't already use Firestore."
}

variable "region" {
  type        = string
  default     = "us-central1"
  description = "Region for the subnet, static address, Firestore database and recordings bucket."
}

variable "zone" {
  type        = string
  default     = null
  description = "Zone for the VM. Defaults to <region>-a. Pin it, so the VM never moves on an unrelated change."
}

variable "name" {
  type        = string
  default     = "teleport"
  description = "Name of every resource this module creates, and the prefix of the Firestore collections. Renaming it replaces them all, and the collections then start empty."
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.name))
    error_message = "name must be 6-30 lowercase alphanumerics and hyphens, starting with a letter: it is also a service account ID."
  }
}

variable "domain" {
  type        = string
  description = "The Teleport proxy's public DNS name, for example `teleport.example.com`. It is also the Teleport cluster's name, which can never change once the cluster has started: it is baked into every certificate the cluster issues."
  validation {
    condition     = can(regex("^([a-z0-9]([a-z0-9-]*[a-z0-9])?\\.)+[a-z]{2,}$", var.domain))
    error_message = "domain must be a lowercase DNS name, for example \"teleport.example.com\"."
  }
}

variable "acme_email" {
  type        = string
  description = "Contact address for the Let's Encrypt account Teleport gets its TLS certificate with."
  validation {
    condition     = can(regex("^[^@\\s]+@[^@\\s]+$", var.acme_email))
    error_message = "acme_email must be an email address."
  }
}

# renovate: datasource=github-releases depName=gravitational/teleport extractVersion=^v(?<version>.+)$
variable "teleport_version" {
  type        = string
  default     = "18.11.15"
  description = "Teleport version to install, from Teleport's signed apt repository. Agents may be one major version behind the auth service, never ahead. Changing it replaces the VM, which keeps all cluster state: that lives in Firestore and Cloud Storage."
  validation {
    condition     = can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+$", var.teleport_version))
    error_message = "teleport_version must be a bare version such as \"18.11.15\", without a leading v."
  }
}

variable "machine_type" {
  type        = string
  default     = "e2-small"
  description = "Machine type. Teleport wants 2 GiB of memory for a small cluster, which e2-small has."
}

variable "image" {
  type        = string
  default     = "debian-cloud/debian-12"
  description = "Boot image or image family. Read once, at creation: later releases are ignored until the VM is replaced deliberately."
}

variable "boot_disk_size" {
  type        = number
  default     = 20
  description = "Boot disk size in GiB. Nothing durable is kept on it."
}

variable "subnet_cidr" {
  type        = string
  default     = "10.250.0.0/24"
  description = "CIDR of the server's own subnet. Nothing peers with its network, so it only has to be valid, and distinct from any network it might ever be routed to."
  validation {
    condition     = can(cidrnetmask(var.subnet_cidr))
    error_message = "subnet_cidr must be a valid IPv4 CIDR block."
  }
}

variable "allowed_cidrs" {
  type        = list(string)
  default     = ["0.0.0.0/0"]
  description = "CIDRs allowed to reach the proxy on 443. Agents dial in from wherever they run and users from wherever they are, so the default is the internet. Narrowing it also blocks Let's Encrypt's TLS-ALPN-01 validation, and with it certificate renewal."
  validation {
    condition     = length(var.allowed_cidrs) > 0 && alltrue([for c in var.allowed_cidrs : can(cidrnetmask(c))])
    error_message = "allowed_cidrs must be a non-empty list of IPv4 CIDR blocks."
  }
}

variable "deletion_protection" {
  type        = bool
  default     = true
  description = "Protect the Firestore database from deletion, and keep the recordings bucket from being destroyed while it holds objects. Together they are the cluster's identity and audit trail. Set to false, and apply, before destroying the module."
}

variable "labels" {
  type        = map(string)
  default     = {}
  description = "Labels applied to every resource here that takes them."
}
