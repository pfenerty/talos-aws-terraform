variable "aws_profile" {
  type        = string
  default     = null
  description = "AWS CLI profile to apply with. Null uses the default credential chain."
}

variable "acme_email" {
  type        = string
  description = "Contact address for the Let's Encrypt account Teleport gets its certificate with. Set it in terraform.tfvars, which is gitignored."
}
