# Stage two of a cluster whose APIs are private: the cluster itself, applied
# by the runner from inside its VPC. Nothing here runs on your machine:
#
#   ../../../scripts/remote.sh plan
#   ../../../scripts/remote.sh apply <run-id the plan printed>
#
# with .runner.env written by the runner stage, and backend.hcl naming its
# bucket. remote.sh uploads this directory as it stands, terraform.tfvars
# included, to the runner's bucket; see modules/runner/README.md.
#
# People reach the finished cluster through Teleport, never directly: its
# load balancer is internal and both API rules admit only the VPC.

terraform {
  # use_lockfile in the s3 backend.
  required_version = ">= 1.10"

  backend "s3" {}

  required_providers {
    aws        = { source = "hashicorp/aws", version = "~> 6.65" }
    talos      = { source = "siderolabs/talos", version = "~> 0.12" }
    kubernetes = { source = "hashicorp/kubernetes", version = "~> 3.2" }
    helm       = { source = "hashicorp/helm", version = "~> 3.3" }
    flux       = { source = "fluxcd/flux", version = "~> 1.9" }
  }
}

variable "project_name" {
  type        = string
  description = "Must match the runner stage's: the network is tagged for it."
}

variable "region" {
  type    = string
  default = "us-east-2"
}

variable "network" {
  type = object({
    vpc_id     = string
    subnet_ids = list(string)
  })
  description = "The runner stage's network output."
}

variable "teleport_proxy_addr" {
  type        = string
  description = "The Teleport proxy's host:port, from examples/teleport's proxy_addr output. With private APIs it is the only way in for people."
}

variable "flux" {
  type = object({
    enabled    = bool
    git_url    = string
    git_branch = string
    ssh_key    = string
  })
  sensitive   = true
  description = "Flux bootstrap. The Teleport agent is installed by Flux, so it has to be enabled."
}

# The task role, through the standard credential chain.
provider "aws" {
  region = var.region
}

provider "talos" {}

# As in examples/full. The kubeconfig names the internal load balancer, which
# resolves and answers only inside the VPC: where the runner is.
locals {
  kubeconfig = yamldecode(module.talos_cluster.kubeconfig)
  kube = {
    host                   = local.kubeconfig["clusters"][0]["cluster"]["server"]
    cluster_ca_certificate = base64decode(local.kubeconfig["clusters"][0]["cluster"]["certificate-authority-data"])
    client_certificate     = base64decode(local.kubeconfig["users"][0]["user"]["client-certificate-data"])
    client_key             = base64decode(local.kubeconfig["users"][0]["user"]["client-key-data"])
  }
}

provider "kubernetes" {
  host                   = local.kube.host
  cluster_ca_certificate = local.kube.cluster_ca_certificate
  client_certificate     = local.kube.client_certificate
  client_key             = local.kube.client_key
}

provider "helm" {
  kubernetes = local.kube
}

provider "flux" {
  kubernetes = local.kube

  git = {
    url    = var.flux.git_url
    branch = var.flux.git_branch
    ssh = {
      username    = "git"
      private_key = var.flux.ssh_key
    }
  }
}

module "talos_cluster" {
  source = "../../../modules/talos-cluster"

  project_name = var.project_name
  region       = var.region

  # The runner stage's network: the runner has to exist before the cluster,
  # so the cluster cannot create the VPC it runs in.
  network     = var.network
  private_api = true

  hardening = {
    enabled                      = true
    kubelet_serving_certificates = true
  }

  teleport = {
    enabled    = true
    proxy_addr = var.teleport_proxy_addr
  }

  post_install = {
    flux = var.flux
    extras = {
      ebs       = true
      karpenter = true
    }
  }
}

# After the first apply, on a machine logged in to Teleport as an admin:
#   ../../../scripts/remote.sh run output -raw teleport_provision_token
# and pipe what it prints to `tctl create -f`.
output "teleport_provision_token" {
  value = module.talos_cluster.teleport_provision_token
}

output "cluster_endpoint" {
  value = module.talos_cluster.cluster_endpoint
}

# Break-glass only: these work from inside the VPC, so from
# `remote.sh shell`, not from your machine.
output "kubeconfig" {
  value     = module.talos_cluster.kubeconfig
  sensitive = true
}

output "talosconfig" {
  value     = module.talos_cluster.talosconfig
  sensitive = true
}
