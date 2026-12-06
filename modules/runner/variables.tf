variable "name" {
  type        = string
  description = "Name for the runner's resources. One runner serves one VPC, so name it after the cluster, for example `<project_name>-runner`."

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{0,30}[a-z0-9]$", var.name))
    error_message = "name must be 2-32 lowercase alphanumerics and hyphens, starting with a letter: it prefixes an S3 bucket name."
  }
}

variable "vpc_id" {
  type        = string
  description = "VPC the runner's tasks run in: the cluster's own, created first with modules/network."
}

variable "subnet_ids" {
  type        = list(string)
  description = "Subnets tasks launch into. They need a route to the internet and tasks take a public address, because the cluster's VPC has no NAT gateway: the image comes from ECR, providers from the registry, and the cluster from AWS APIs. Nothing reaches a task inbound."

  validation {
    condition     = length(var.subnet_ids) > 0
    error_message = "subnet_ids must name at least one subnet."
  }
}

variable "task_role_policy_arns" {
  type        = list(string)
  description = "Managed policies for the role OpenTofu runs as: what the configurations it applies may do in AWS. Building a cluster creates VPCs, IAM roles and instances, so in practice this is arn:aws:iam::aws:policy/AdministratorAccess or something close to it. Whoever can start a task, or push an image, holds this role; see the README."

  validation {
    condition     = length(var.task_role_policy_arns) > 0
    error_message = "task_role_policy_arns must name at least one policy: without one the runner can apply nothing."
  }
}

variable "image_tag" {
  type        = string
  default     = "1"
  description = "Tag of the runner image in the repository this module creates. Tags are immutable: push a rebuilt image under a new tag and change this to roll the task definition onto it."
}

variable "architecture" {
  type        = string
  default     = "X86_64"
  description = "CPU architecture tasks run on, X86_64 or ARM64. The image must be built for it: --platform linux/amd64 or linux/arm64."

  validation {
    condition     = contains(["X86_64", "ARM64"], var.architecture)
    error_message = "architecture must be X86_64 or ARM64."
  }
}

variable "cpu" {
  type        = number
  default     = 1024
  description = "Task CPU units. 1024 is one vCPU."
}

variable "memory" {
  type        = number
  default     = 4096
  description = "Task memory in MiB. Provider plugins are large: the AWS provider alone can use more than 1 GiB during a plan."
}

variable "log_retention_days" {
  type        = number
  default     = 365
  description = "How long CloudWatch keeps runner logs, which hold every plan and apply: the record of who changed what."
}

variable "run_retention_days" {
  type        = number
  default     = 30
  description = "How long uploaded source bundles and saved plans are kept under runs/ in the bucket. State, under state/, is never expired."
}

variable "tags" {
  type        = map(string)
  default     = {}
  description = "Tags applied to every resource this module creates."
}
