output "vpc_id" {
  value       = aws_vpc.this.id
  description = "ID of the VPC."
}

output "vpc_cidr" {
  value       = aws_vpc.this.cidr_block
  description = "CIDR block of the VPC."
}

output "subnet_ids" {
  value       = local.subnet_ids
  description = "The public subnets, ordered by Availability Zone."
}

output "availability_zones" {
  value       = local.availability_zones
  description = "Availability Zones the subnets were created in."
}
