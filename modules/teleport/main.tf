# A self-hosted Teleport cluster on one EC2 instance: the auth service and the
# proxy together, Community Edition, listening on 443 only.
#
# The instance holds nothing that cannot be rebuilt. Cluster state - the
# certificate authorities, users, roles, join tokens - lives in a DynamoDB
# table, the audit log in a second one, and session recordings in S3. So
# replacing the instance, which a version bump or a config change does, costs
# a minute of downtime and nothing else. That is the reason for the external
# storage, rather than high availability: ACME on the proxy rules out running
# more than one, and one is enough to put a handful of clusters behind.
#
# Nothing listens on 22. The host is administered through SSM Session
# Manager, which is also how the first Teleport user gets created.

data "aws_region" "current" {}

data "aws_caller_identity" "current" {}

data "aws_partition" "current" {}

data "aws_availability_zones" "available" {
  state = "available"
}

locals {
  availability_zone = var.availability_zone != null ? var.availability_zone : data.aws_availability_zones.available.names[0]
  major_version     = split(".", var.teleport_version)[0]

  backend_table = "${var.name}-backend"
  events_table  = "${var.name}-events"
}

resource "aws_vpc" "this" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = merge(var.tags, {
    Name = var.name
  })
}

# No public address at launch: the instance's only public address is the
# Elastic IP, associated once it exists. Until then it has no route out, and
# the bootstrap script retries until it does.
resource "aws_subnet" "this" {
  vpc_id            = aws_vpc.this.id
  availability_zone = local.availability_zone
  cidr_block        = var.vpc_cidr

  tags = merge(var.tags, {
    Name = "${var.name}-${local.availability_zone}"
  })
}

# Adopted with no rules, as in the cluster module: nothing uses it, but left
# alone it allows all traffic between its members.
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

resource "aws_security_group" "this" {
  name        = var.name
  description = "Teleport proxy and auth service"
  vpc_id      = aws_vpc.this.id

  tags = var.tags
}

# One port for everything. With proxy_listener_mode multiplex the proxy
# routes web, tsh, Kubernetes and agent reverse tunnels on 443 by TLS ALPN,
# and Let's Encrypt validates over the same port with TLS-ALPN-01.
resource "aws_vpc_security_group_ingress_rule" "https" {
  for_each = toset(var.allowed_cidrs)

  description       = "Teleport proxy: users, agents and ACME validation"
  security_group_id = aws_security_group.this.id
  cidr_ipv4         = each.value
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

# Outbound to the package repository, Let's Encrypt, DynamoDB, S3, SSM and
# each cluster's OIDC issuer, which the auth service fetches to verify an
# agent's join.
resource "aws_vpc_security_group_egress_rule" "all" {
  description       = "Package repository, ACME, AWS APIs and OIDC issuers"
  security_group_id = aws_security_group.this.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

data "aws_ssm_parameter" "ami" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-${var.architecture == "arm64" ? "arm64" : "x86_64"}"
}

resource "aws_instance" "this" {
  ami                    = nonsensitive(data.aws_ssm_parameter.ami.value)
  instance_type          = var.instance_type
  subnet_id              = aws_subnet.this.id
  vpc_security_group_ids = [aws_security_group.this.id]
  iam_instance_profile   = aws_iam_instance_profile.this.name

  monitoring    = true
  ebs_optimized = true

  user_data = templatefile("${path.module}/user-data.sh.tftpl", {
    major_version = local.major_version
    version       = var.teleport_version
    config = templatefile("${path.module}/teleport.yaml.tftpl", {
      domain           = var.domain
      acme_email       = var.acme_email
      region           = data.aws_region.current.region
      backend_table    = aws_dynamodb_table.backend.name
      events_table     = aws_dynamodb_table.events.name
      sessions_bucket  = aws_s3_bucket.sessions.bucket
      retention_period = var.retention_period
    })
  })

  # Every config or version change is a new instance with a fresh first boot,
  # rather than an edit cloud-init would never apply. State is external, so
  # this is safe.
  user_data_replace_on_change = true

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type = "gp3"
    volume_size = var.root_volume_size
    encrypted   = true
  }

  tags = merge(var.tags, {
    Name = var.name
  })

  lifecycle {
    # The SSM parameter moves with every Amazon Linux release. Following it
    # would replace the server on whatever apply happened to come next.
    # Replace it deliberately, with `-replace`, to pick up a new AMI.
    ignore_changes = [ami]
  }
}

# Separate from the instance so the address survives its replacement: DNS,
# every agent's configuration and every user's tsh profile name it.
resource "aws_eip" "this" {
  domain = "vpc"

  tags = merge(var.tags, {
    Name = var.name
  })

  depends_on = [aws_internet_gateway.this]
}

resource "aws_eip_association" "this" {
  allocation_id = aws_eip.this.id
  instance_id   = aws_instance.this.id
}

# The wildcard is for application access, which serves each app on its own
# subdomain of the proxy.
resource "aws_route53_record" "this" {
  for_each = var.route53_zone_id != null ? toset([var.domain, "*.${var.domain}"]) : toset([])

  zone_id = var.route53_zone_id
  name    = each.value
  type    = "A"
  ttl     = 300
  records = [aws_eip.this.public_ip]
}
