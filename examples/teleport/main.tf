# A self-hosted Teleport server for clusters built by this module to join.
#
# Its own configuration and state, separate from any cluster's: one Teleport
# server serves every cluster, and it has to outlive them. Apply this first,
# then pass its proxy_addr output to each cluster's `teleport.proxy_addr`.

terraform {
  required_version = ">= 1.9"

  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.65" }
  }

  # The server outlives every cluster, so its state shouldn't live on a laptop.
  # A backend block can't take variables: put bucket, key and region in a
  # backend.hcl beside this file (gitignored) and run
  # `tofu init -backend-config=backend.hcl`.
  backend "s3" {}
}

variable "region" {
  type    = string
  default = "us-east-2"
}

variable "aws_profile" {
  type    = string
  default = null
}

variable "domain" {
  type        = string
  description = "The proxy's DNS name, and the Teleport cluster's name. It can never change."
}

variable "acme_email" {
  type        = string
  description = "Contact address for the Let's Encrypt account."
}

variable "availability_zone" {
  type        = string
  default     = null
  description = "Pin the server's zone, so a new zone in the region cannot move the subnet and replace the server."
}

variable "route53_zone_id" {
  type        = string
  default     = null
  description = "Hosted zone to create the proxy's records in. Leave null to create them yourself from the public_ip output."
}

provider "aws" {
  region  = var.region
  profile = var.aws_profile
}

module "teleport" {
  source = "../../modules/teleport"

  domain          = var.domain
  acme_email      = var.acme_email
  route53_zone_id = var.route53_zone_id

  availability_zone = var.availability_zone
}

output "proxy_addr" {
  value = module.teleport.proxy_addr
}

output "public_ip" {
  value = module.teleport.public_ip
}

output "instance_id" {
  value = module.teleport.instance_id
}
