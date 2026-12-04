variable "project_name" {
  type        = string
  description = "Project name, used as the role name prefix and published as the controller's clusterName - which must match the kubernetes.io/cluster tag on the cluster's subnets and security groups."
}

variable "region" {
  type        = string
  description = "AWS region the cluster runs in. Set explicitly because the controller can no longer read it from instance metadata."
}

variable "vpc_id" {
  type        = string
  description = "VPC the cluster runs in. Set explicitly for the same reason."
}

variable "service_account" {
  type        = string
  default     = "aws-load-balancer-controller"
  description = "Service account the controller runs as. The Flux repository has to set the chart's serviceAccount.name to this: left to the chart, the name follows the Helm release name, which Flux prefixes with the target namespace."
}

variable "token_path" {
  type        = string
  description = "Path the projected service account token is mounted at in the controller's pod. Must match the volume mount in the Flux bootstrap repository."
}

variable "oidc" {
  description = "The cluster's IAM identity provider. Pass the oidc module's outputs."
  type = object({
    provider_arn = string
    issuer_host  = string
  })
}

variable "tags" {
  type        = map(string)
  default     = {}
  description = "Tags applied to every resource this module creates."
}
