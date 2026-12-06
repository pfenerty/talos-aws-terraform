# Stage one of a cluster whose APIs are private: its network, and the runner
# that applies the cluster from inside that network. Applied from your own
# machine, because nothing in it needs the cluster.
#
#   terraform init && terraform apply
#   terraform output -raw runner_env > ../cluster/.runner.env
#
# then build and push the runner image (modules/runner/README.md) before the
# cluster stage. This stage's state stays local here; move it into the
# runner's bucket afterwards with a backend block and `terraform init
# -migrate-state` if more than one person will change it.

terraform {
  required_version = ">= 1.9"

  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.65" }
  }
}

variable "project_name" {
  type        = string
  description = "The cluster's project_name. The network is tagged for a cluster of this name."
}

variable "region" {
  type    = string
  default = "us-east-2"
}

variable "aws_profile" {
  type    = string
  default = null
}

variable "availability_zones" {
  type        = list(string)
  default     = ["us-east-2a", "us-east-2b", "us-east-2c"]
  description = "Pinned, so the subnet layout never moves under the cluster."
}

variable "vpc_cidr" {
  type        = string
  default     = "10.40.0.0/16"
  description = "Distinct per cluster, so the VPC can later be peered with the Teleport server's or another cluster's."
}

provider "aws" {
  region  = var.region
  profile = var.aws_profile
}

module "network" {
  source = "../../../modules/network"

  name               = var.project_name
  availability_zones = var.availability_zones
  vpc_cidr           = var.vpc_cidr
}

module "runner" {
  source = "../../../modules/runner"

  name       = "${var.project_name}-runner"
  vpc_id     = module.network.vpc_id
  subnet_ids = module.network.subnet_ids

  # Building a cluster creates VPCs, IAM roles, instances and load balancers.
  # Anyone who can start a task or push an image acts with this; see "Who
  # holds the runner's role" in modules/runner/README.md before narrowing or
  # granting it.
  task_role_policy_arns = ["arn:aws:iam::aws:policy/AdministratorAccess"]
}

# For the cluster stage's `network` argument.
output "network" {
  value = {
    vpc_id     = module.network.vpc_id
    subnet_ids = module.network.subnet_ids
  }
}

output "runner_env" {
  value = module.runner.runner_env
}

# docker build --platform linux/amd64 -t "$(terraform output -raw image)" modules/runner/image
output "image" {
  value = module.runner.image
}

output "bucket" {
  value = module.runner.bucket
}
