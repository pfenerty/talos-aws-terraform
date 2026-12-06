# The cluster's network, created by modules/network unless the caller hands
# one in. Everything else here - the security groups and the API load
# balancer - is the cluster's own either way.
module "network" {
  count  = var.network == null ? 1 : 0
  source = "../../../network"

  name               = var.project_name
  availability_zones = var.availability_zones
  vpc_cidr           = var.vpc_cidr
  cluster_tag_value  = "owned"
  tags               = var.tags
}

# These resources used to be declared here. The moves keep an existing
# cluster's VPC and subnets in place rather than replacing them, and the
# cluster with them.
moved {
  from = aws_vpc.this
  to   = module.network[0].aws_vpc.this
}

moved {
  from = aws_subnet.this
  to   = module.network[0].aws_subnet.this
}

moved {
  from = aws_default_security_group.this
  to   = module.network[0].aws_default_security_group.this
}

moved {
  from = aws_internet_gateway.this
  to   = module.network[0].aws_internet_gateway.this
}

moved {
  from = aws_route.internet_gateway
  to   = module.network[0].aws_route.internet_gateway
}

# A network handed in is read back for the facts the cluster needs: the VPC's
# CIDR, and each subnet's zone and tags.
data "aws_vpc" "given" {
  count = var.network != null ? 1 : 0
  id    = var.network.vpc_id
}

# count over the list rather than for_each over its values: the IDs are not
# known at plan when the network is created in the same configuration, but
# how many there are is.
data "aws_subnet" "given" {
  count = var.network != null ? length(var.network.subnet_ids) : 0
  id    = var.network.subnet_ids[count.index]

  lifecycle {
    # The cloud controller manager finds the cluster's subnets by this tag,
    # and puts load balancers nowhere without it. modules/network sets it.
    postcondition {
      condition     = contains(["owned", "shared"], lookup(self.tags, "kubernetes.io/cluster/${var.project_name}", ""))
      error_message = "Subnet ${self.id} is not tagged kubernetes.io/cluster/${var.project_name} = owned or shared. Create the network with modules/network, or tag the subnets as its README describes."
    }

    postcondition {
      condition     = self.vpc_id == var.network.vpc_id
      error_message = "Subnet ${self.id} is not in VPC ${var.network.vpc_id}."
    }
  }
}

locals {
  vpc_id             = var.network == null ? module.network[0].vpc_id : var.network.vpc_id
  vpc_cidr           = var.network == null ? module.network[0].vpc_cidr : data.aws_vpc.given[0].cidr_block
  subnet_ids         = var.network == null ? module.network[0].subnet_ids : var.network.subnet_ids
  availability_zones = var.network == null ? module.network[0].availability_zones : data.aws_subnet.given[*].availability_zone
}

# Rules live in aws_vpc_security_group_{ingress,egress}_rule rather than in
# inline ingress/egress blocks. The two cannot be mixed on one security group:
# an inline block makes Terraform authoritative for every rule of that type, so
# it revokes whatever the standalone resources added, and the group flaps on
# every apply. This group had one of each.
resource "aws_security_group" "internal" {
  name        = "${var.project_name}-internal"
  description = "Node-to-node traffic for the ${var.project_name} cluster"
  vpc_id      = local.vpc_id

  # Same discovery tag as the subnets: this is the security group Karpenter
  # attaches to the nodes it launches, and it is what lets them reach the
  # control plane.
  tags = merge(var.tags, {
    "karpenter.sh/discovery" = var.project_name
  })
}

resource "aws_vpc_security_group_ingress_rule" "talos_internal" {
  description                  = "All traffic between nodes in this cluster"
  ip_protocol                  = "-1"
  security_group_id            = aws_security_group.internal.id
  referenced_security_group_id = aws_security_group.internal.id
}

# One rule per address family: the standalone rule resources take a single CIDR
# each, where the inline block took a list.
resource "aws_vpc_security_group_egress_rule" "internal_ipv4" {
  description       = "Outbound IPv4, for image pulls and the AWS APIs"
  ip_protocol       = "-1"
  security_group_id = aws_security_group.internal.id
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_egress_rule" "internal_ipv6" {
  description       = "Outbound IPv6, for image pulls and the AWS APIs"
  ip_protocol       = "-1"
  security_group_id = aws_security_group.internal.id
  cidr_ipv6         = "::/0"
}

# No egress rules: control plane nodes carry the internal group as well, and
# that is what grants them outbound access.
resource "aws_security_group" "control_plane" {
  name        = "${var.project_name}-talos-control-plane"
  description = "External API access to the ${var.project_name} control plane"
  vpc_id      = local.vpc_id

  tags = var.tags
}

resource "aws_vpc_security_group_ingress_rule" "kubernetes_api" {
  description       = "Kubernetes API"
  ip_protocol       = "tcp"
  from_port         = 6443
  to_port           = 6443
  security_group_id = aws_security_group.control_plane.id
  cidr_ipv4         = var.private_api ? local.vpc_cidr : var.kubernetes_api_allowed_cidr
}

resource "aws_vpc_security_group_ingress_rule" "talos_api" {
  description       = "Talos API"
  ip_protocol       = "tcp"
  from_port         = 50000
  to_port           = 50000
  security_group_id = aws_security_group.control_plane.id
  cidr_ipv4         = var.private_api ? local.vpc_cidr : var.talos_api_allowed_cidr
}

# One load balancer node per subnet, and AWS bills a public IPv4 address for
# each of them. That is the hidden cost of leaving var.availability_zones
# unset: in a six-zone region this is six addresses rather than the two or
# three a control plane actually needs. See "Cost" in the README.
resource "aws_lb" "this" {
  name = var.project_name
  # Internal when the APIs are private: its DNS name still resolves
  # publicly, but to addresses inside the VPC. Changing this replaces the
  # load balancer, and its new DNS name is the cluster endpoint in every
  # machine config, so it is a choice to make when a cluster is created.
  internal           = var.private_api
  load_balancer_type = "network"

  # Billed: traffic a load balancer node forwards to a target in another zone
  # is inter-AZ transfer, charged in both directions. Left on because it is
  # what keeps the API reachable when the zone a client resolved to holds no
  # healthy control plane node - which is the normal state of affairs with
  # control_plane_nodes = 1 and subnets in every zone. Turning it off is only
  # safe with a control plane node in every subnet this balancer spans.
  #
  # For port 6443 the volume is small either way: this carries API traffic,
  # not workload traffic.
  enable_cross_zone_load_balancing = var.enable_cross_zone_load_balancing

  subnets = local.subnet_ids

  tags = var.tags
}

resource "aws_lb_target_group" "this" {
  name        = var.project_name
  port        = "6443"
  protocol    = "TCP"
  vpc_id      = local.vpc_id
  target_type = "instance"

  tags = var.tags
}

resource "aws_lb_listener" "this" {
  load_balancer_arn = aws_lb.this.arn
  port              = "443"
  protocol          = "TCP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.this.arn
  }
}
