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

  # The Teleport cluster's name. It can never change once the cluster starts:
  # it's in every certificate the cluster issues, and it's the SPIFFE trust
  # domain of every workload identity.
  teleport_cluster_name = "teleport.pfenerty.dev"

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

  # DNS is on Cloudflare:
  # DNS-only (grey cloud) A records for this name and *.<name> point at the
  # teleport_public_ip output.
  domain     = local.teleport_cluster_name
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
  agent_identity      = module.agent_identity
  labels              = local.labels

  # Your git on the box: commits signed with your Mac's GitHub key (GLaDOS),
  # through the agent Rex forwards. Register it on GitHub as a signing key.
  dev_git = {
    name        = "Patrick Fenerty"
    email       = "patrick@fenerty.me"
    signing_key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMhE52ErCLPzPxXB/HSo8NjwR92Mm/vu52KZE0b4yHD9"
  }

  # The agents' GitHub App (its key is in agent-github-app-key).
  agent_github_app = {
    client_id     = "Iv23liNP45MkyEnQbdgI"
    default_owner = "pfenerty"
  }
}

# The coding agents' own Google Cloud identity, with no key: Teleport vouches
# for the agent user on the workspace (a JWT from tbot), and Google trusts
# Teleport. Grant agents access through this service account.
module "agent_identity" {
  source = "./modules/gcp/agent-identity"

  project_id            = local.project_id
  teleport_cluster_name = module.teleport.cluster_name
}

# The GitHub App key moved from the agent's secrets to the VM's (root only).
moved {
  from = module.agent_identity.google_secret_manager_secret.agent["agent-github-app-key"]
  to   = module.workspace.google_secret_manager_secret.github_app_key[0]
}
