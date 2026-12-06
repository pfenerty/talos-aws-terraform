# The cluster's network: a VPC, one public subnet per Availability Zone, and
# an internet gateway. There is deliberately no NAT gateway. Nodes take public
# addresses for egress, and security groups decide what reaches them.
#
# modules/cluster calls this itself unless it is given a network. Calling it
# separately is for when something has to live in the network before the
# cluster does: the runner that applies the cluster from inside the VPC, when
# the API is private (see modules/runner).
#
# The subnets carry the tags the cluster's controllers find them by, for the
# cluster named `name`.

data "aws_availability_zones" "available" {
  state = "available"
}

locals {
  # Pinning availability_zones is strongly recommended. Left unset, the subnet
  # layout is derived from whatever AWS currently reports for the region, so
  # AWS adding an Availability Zone silently changes it.
  availability_zones = var.availability_zones != null ? var.availability_zones : data.aws_availability_zones.available.names

  # Keyed by Availability Zone rather than by position. With count, the list
  # index was the resource address, so an AZ appearing or disappearing shifted
  # every subnet after it and Terraform would destroy and recreate them - and
  # the cluster with them.
  subnet_cidrs = { for index, zone in local.availability_zones : zone => cidrsubnet(var.vpc_cidr, 8, index) }

  # Ordered by zone rather than by map key so that the list handed to the load
  # balancer and the compute module does not reorder between plans.
  subnet_ids = [for zone in local.availability_zones : aws_subnet.this[zone].id]
}

resource "aws_vpc" "this" {
  tags = merge(var.tags, {
    Name = var.name
  })

  cidr_block = var.vpc_cidr

  # Both on, and both stated, because the second is not the default for a VPC
  # created here and its absence is easy to miss. With DNS hostnames off the
  # Amazon DNS server does not resolve instances' private names, so
  # ip-172-31-2-183.us-east-2.compute.internal - the name every node registers
  # under - resolves to nothing. That is invisible until something looks a node
  # up by name, and the kubelet serving certificate approver does exactly that:
  # it denies any request whose name it cannot resolve to the requesting
  # address. Enabling it also gives instances with a public IP a public DNS
  # name, which costs nothing and exposes nothing the IP does not.
  enable_dns_support   = true
  enable_dns_hostnames = true
}

resource "aws_subnet" "this" {
  for_each = local.subnet_cidrs

  vpc_id            = aws_vpc.this.id
  availability_zone = each.key

  cidr_block = each.value

  # Karpenter picks the subnets it launches into by tag. The tag is inert when
  # Karpenter is not installed, so it is not gated on the post-install flag.
  tags = merge(var.tags, {
    Name = "${var.name}-${each.key}"

    "karpenter.sh/discovery" = var.name

    # How the AWS cloud controller manager and the AWS Load Balancer
    # Controller recognise the cluster's subnets.
    "kubernetes.io/cluster/${var.name}" = var.cluster_tag_value

    # How the AWS Load Balancer Controller and the in-tree cloud provider find
    # subnets to put internet-facing load balancers in.
    "kubernetes.io/role/elb" = "1"
  })
}

# AWS creates a default security group per VPC that allows all traffic between
# anything assigned to it. Nothing here uses it, but it exists and is
# attachable, so it is adopted with no rules rather than left open.
resource "aws_default_security_group" "this" {
  vpc_id = aws_vpc.this.id

  tags = merge(var.tags, {
    Name = "${var.name}-default-unused"
  })
}

resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id

  tags = var.tags
}

resource "aws_route" "internet_gateway" {
  route_table_id         = aws_vpc.this.main_route_table_id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.this.id
}
