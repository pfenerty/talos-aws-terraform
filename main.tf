# The live cloud lab: what is actually running in the account. Everything here
# is a call to a module under ./modules; examples/ shows each module on its own.
#
# Account-specific values that aren't secret are written inline. The rest
# (the ACME contact, the state bucket) comes from gitignored terraform.tfvars
# and backend.hcl, because this repository is public.

locals {
  region = "us-east-2"

  # Pinned, so a new zone in the region cannot move a subnet and replace what
  # runs in it.
  availability_zone = "us-east-2a"

  tags = {
    Environment = "cloudlab"
    ManagedBy   = "opentofu"
    Repository  = "pfenerty/cloudlab-iac"
  }
}

provider "aws" {
  region  = local.region
  profile = var.aws_profile
}

# Teleport: the single front door to everything else. Clusters and the dev
# workspace dial out to it, and people reach them only through it.
module "teleport" {
  source = "./modules/teleport"

  # The Teleport cluster's name. It can never change: it's in every
  # certificate the cluster issues. DNS is on Cloudflare: DNS-only (grey
  # cloud) A records for this name and *.<name> point at the public_ip output.
  domain            = "teleport.pfenerty.dev"
  acme_email        = var.acme_email
  availability_zone = local.availability_zone
  tags              = local.tags
}
