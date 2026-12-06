variable "name" {
  type        = string
  description = "Name for the network's resources, and the name of the cluster that will run in it: the subnets carry the `kubernetes.io/cluster/<name>` and `karpenter.sh/discovery` tags for it. Use the cluster's project_name."
}

variable "availability_zones" {
  description = "Availability Zones to create subnets in. Null means every zone the region currently reports, which is convenient but means the layout changes if AWS adds a zone; pin it for anything long-lived. It is also billed: the load balancer puts a node, and a chargeable public IPv4 address, in every subnet it spans."
  type        = list(string)
  default     = null
}

variable "vpc_cidr" {
  description = "The IPv4 CIDR block for the VPC. Give every network a distinct one if any two will ever be routed together, by peering, a transit gateway or a VPN: overlapping ranges cannot be."
  type        = string
  default     = "172.31.0.0/16"

  validation {
    condition     = can(cidrnetmask(var.vpc_cidr))
    error_message = "vpc_cidr must be a valid IPv4 CIDR block."
  }
}

variable "cluster_tag_value" {
  type        = string
  default     = "shared"
  description = "Value of the `kubernetes.io/cluster/<name>` tag on the subnets. `owned` when modules/cluster creates the network for itself, `shared` otherwise, which tells the cloud controller manager the subnets are not its to clean up."

  validation {
    condition     = contains(["owned", "shared"], var.cluster_tag_value)
    error_message = "cluster_tag_value must be owned or shared."
  }
}

variable "tags" {
  type        = map(string)
  default     = {}
  description = "Tags applied to every resource."
}
