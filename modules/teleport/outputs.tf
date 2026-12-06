output "proxy_addr" {
  value       = "${var.domain}:443"
  description = "The proxy's address as agents and tsh take it. Pass it to a cluster's `teleport.proxy_addr`."
}

output "cluster_name" {
  value       = var.domain
  description = "The Teleport cluster's name. A cluster's `teleport.cluster_name` defaults to the proxy's host, which is this."
}

output "public_ip" {
  value       = aws_eip.this.public_ip
  description = "The server's Elastic IP. `domain`, and `*.domain` for application access, must resolve to it: Teleport cannot obtain its certificate until they do."
}

output "instance_id" {
  value       = aws_instance.this.id
  description = "The server's instance ID, for `aws ssm start-session --target`."
}

output "security_group_id" {
  value       = aws_security_group.this.id
  description = "The server's security group."
}

output "role_arn" {
  value       = aws_iam_role.this.arn
  description = "ARN of the instance's IAM role."
}

output "backend_table" {
  value       = aws_dynamodb_table.backend.name
  description = "DynamoDB table holding cluster state: certificate authorities, users, roles and join tokens."
}

output "events_table" {
  value       = aws_dynamodb_table.events.name
  description = "DynamoDB table holding the audit log."
}

output "sessions_bucket" {
  value       = aws_s3_bucket.sessions.bucket
  description = "S3 bucket holding session recordings."
}
