# The live cloud lab: what is actually running. Everything here is a call to a
# module under ./modules; examples/ shows each module on its own.
#
# The lab is moving from AWS to Google Cloud (2026-12). Teleport and the dev
# workspace come first. The AWS modules stay in the repository until the
# clusters move.
#
# Values that aren't secret are written inline. The rest (the ACME contact,
# the state bucket) come from gitignored terraform.tfvars and backend.hcl.

locals {
  project_id = "pfenerty-cloudlab"
  region     = "us-central1"

  # Pinned, so nothing moves zones on an unrelated change.
  zone = "us-central1-a"

  labels = {
    environment = "cloudlab"
    managed-by  = "opentofu"
    repository  = "cloudlab-iac"
  }
}

provider "google" {
  project = local.project_id
  region  = local.region
}

# Teleport: the single front door to everything else. Clusters and the dev
# workspace dial out to it, and people reach them only through it.
module "teleport" {
  source = "./modules/gcp/teleport"

  project_id = local.project_id
  region     = local.region
  zone       = local.zone

  # The Teleport cluster's name. It can never change once the cluster starts:
  # it's in every certificate the cluster issues. DNS is on Cloudflare:
  # DNS-only (grey cloud) A records for this name and *.<name> point at the
  # teleport_public_ip output.
  domain     = "teleport.pfenerty.dev"
  acme_email = var.acme_email
  labels     = local.labels
}

# The cloud dev workspace: a spot Arm VM created on demand by scripts/devbox,
# reached only through Teleport, with a persistent data disk.
module "workspace" {
  source = "./modules/gcp/workspace"

  project_id          = local.project_id
  region              = local.region
  zone                = local.zone
  teleport_proxy_addr = module.teleport.proxy_addr
  labels              = local.labels
}
