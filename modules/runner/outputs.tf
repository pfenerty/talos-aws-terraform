output "bucket" {
  value       = aws_s3_bucket.this.bucket
  description = "The runner's bucket. Point the s3 backend of every configuration the runner applies at it, under the state/ prefix."
}

output "repository_url" {
  value       = aws_ecr_repository.this.repository_url
  description = "ECR repository the runner image is pushed to, as `<repository_url>:<image_tag>`."
}

output "image" {
  value       = "${aws_ecr_repository.this.repository_url}:${var.image_tag}"
  description = "The image reference the task definition runs. Build and push the image under exactly this name."
}

output "cluster_name" {
  value       = aws_ecs_cluster.this.name
  description = "ECS cluster tasks run in."
}

output "task_definition_family" {
  value       = aws_ecs_task_definition.this.family
  description = "Task definition family. run-task with the family picks its latest revision."
}

output "security_group_id" {
  value       = aws_security_group.this.id
  description = "The tasks' security group, which has no inbound rules."
}

output "log_group_name" {
  value       = aws_cloudwatch_log_group.this.name
  description = "CloudWatch log group holding every run's output."
}

output "task_role_arn" {
  value       = aws_iam_role.task.arn
  description = "Role OpenTofu runs as."
}

output "execution_role_arn" {
  value       = aws_iam_role.execution.arn
  description = "Role ECS pulls the image and writes logs with."
}

output "runner_env" {
  value       = <<-EOT
    RUNNER_REGION=${local.region}
    RUNNER_CLUSTER=${aws_ecs_cluster.this.name}
    RUNNER_TASK_DEFINITION=${aws_ecs_task_definition.this.family}
    RUNNER_SUBNETS=${join(",", var.subnet_ids)}
    RUNNER_SECURITY_GROUP=${aws_security_group.this.id}
    RUNNER_BUCKET=${aws_s3_bucket.this.bucket}
    RUNNER_LOG_GROUP=${aws_cloudwatch_log_group.this.name}
  EOT
  description = "Settings for scripts/remote.sh: `terraform output -raw runner_env > .runner.env` in the directory you run it from. Nothing in it is secret."
}
