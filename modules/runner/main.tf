# Runs OpenTofu inside a VPC, for clusters whose APIs are not on the internet.
#
# Nothing here runs between applies. Each plan or apply is one Fargate task,
# started on demand (scripts/remote.sh), that fetches a source bundle from
# this module's bucket, runs, writes its plan back, and exits. The task sits in
# the cluster's VPC, so it reaches the internal API load balancer and every
# node's Talos API at their private addresses, and nothing reaches it.
#
# The same task definition doubles as the break-glass shell: started in
# `shell` mode it stays up for `aws ecs execute-command`, with talosctl and
# kubectl, inside the VPC, independent of Teleport.

data "aws_region" "current" {}

data "aws_caller_identity" "current" {}

data "aws_partition" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  region     = data.aws_region.current.region
  partition  = data.aws_partition.current.partition
}

resource "aws_ecr_repository" "this" {
  name = var.name

  # Immutable, so a tag names one image forever: the task definition pins a
  # tag, and nobody can swap what it runs without a change to it.
  image_tag_mutability = "IMMUTABLE"

  image_scanning_configuration {
    scan_on_push = true
  }

  encryption_configuration {
    encryption_type = "KMS"
  }

  tags = var.tags
}

resource "aws_ecr_lifecycle_policy" "this" {
  repository = aws_ecr_repository.this.name

  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Keep the ten most recent images"
      selection = {
        tagStatus   = "any"
        countType   = "imageCountMoreThan"
        countNumber = 10
      }
      action = { type = "expire" }
    }]
  })
}

resource "aws_ecs_cluster" "this" {
  # checkov:skip=CKV_AWS_65:Container Insights bills per metric for a cluster whose only tasks are occasional one-shot runs; their logs are in CloudWatch.
  name = var.name

  setting {
    name  = "containerInsights"
    value = "disabled"
  }

  tags = var.tags
}

resource "aws_cloudwatch_log_group" "this" {
  # checkov:skip=CKV_AWS_158:Encrypted at rest with the CloudWatch Logs service key. The logs hold plan output, which never contains values Terraform marks sensitive.
  name              = "/ecs/${var.name}"
  retention_in_days = var.log_retention_days

  tags = var.tags
}

# No inbound rules at all. Tasks reach out: to ECR, S3 and the AWS APIs, the
# provider registry, and the cluster's APIs inside the VPC.
resource "aws_security_group" "this" {
  name        = var.name
  description = "OpenTofu runner tasks: outbound only"
  vpc_id      = var.vpc_id

  tags = var.tags
}

resource "aws_vpc_security_group_egress_rule" "all" {
  description       = "AWS APIs, the provider registry and the cluster's APIs"
  security_group_id = aws_security_group.this.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

resource "aws_ecs_task_definition" "this" {
  # checkov:skip=CKV_AWS_336:OpenTofu writes provider plugins and its working directory at run time; a read-only root would need writable mounts for both, which Fargate creates root-owned and the non-root runner user cannot write.
  family                   = var.name
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = var.cpu
  memory                   = var.memory
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.task.arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = var.architecture
  }

  container_definitions = jsonencode([{
    name      = "runner"
    image     = "${aws_ecr_repository.this.repository_url}:${var.image_tag}"
    essential = true

    environment = [
      { name = "RUNNER_BUCKET", value = aws_s3_bucket.this.bucket },
      { name = "AWS_REGION", value = local.region },
    ]

    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.this.name
        awslogs-region        = local.region
        awslogs-stream-prefix = "runner"
      }
    }

    # ECS Exec needs an init process to reap the sessions it starts.
    linuxParameters = {
      initProcessEnabled = true
    }

    readonlyRootFilesystem = false
    privileged             = false
  }])

  tags = var.tags
}
