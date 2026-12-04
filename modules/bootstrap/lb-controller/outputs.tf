output "role_arn" {
  value       = module.role.role_arn
  description = "ARN of the role the AWS Load Balancer Controller assumes."
}
