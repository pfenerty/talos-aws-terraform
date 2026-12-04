# The AWS Load Balancer Controller's identity, and the cluster facts its chart
# needs.
#
# The controller provisions ALBs for Ingresses and NLBs for Services. Like the
# cloud controller manager it cannot read instance metadata - the hop limit of
# 1 stops a pod - so it is told its region and VPC outright, and assumes a
# role with its own service account token rather than using the node's.
#
# Two objects, for the same reason as Karpenter's: the chart takes
# configuration two ways. Region, VPC and cluster name are chart values, read
# through valuesFrom in the HelmRelease's namespace. The credentials are a
# shared AWS config file mounted into the pod, as for the cloud controller
# manager, because this chart has no envFrom either and its env is a plain
# Helm value - which would put this cluster's role ARN in the Flux repository.
module "role" {
  source = "../irsa-role"

  name            = "${var.project_name}-aws-load-balancer-controller"
  service_account = var.service_account
  # Upstream's policy for the chart's appVersion, unchanged, so that a
  # controller upgrade is a diff against the release's
  # docs/install/iam_policy.json. Writes are already scoped to load balancers
  # and security groups the controller tagged as its own.
  policy = file("${path.module}/policy.json")
  oidc   = var.oidc
  tags   = var.tags
}

# Chart values, for valuesFrom. clusterName is what the controller tags its
# resources with and, with the kubernetes.io/cluster tag the cluster module
# puts on subnets and security groups, how it finds the subnets to place a
# load balancer in.
resource "kubernetes_secret_v1" "values" {
  metadata {
    name      = "aws-load-balancer-controller-config"
    namespace = "flux-system"
  }

  data = {
    cluster-name = var.project_name
    region       = var.region
    vpc-id       = var.vpc_id
  }
}

# Mounted into the controller and named by AWS_CONFIG_FILE. The SDK reads
# role_arn and web_identity_token_file from it and does the
# AssumeRoleWithWebIdentity exchange itself.
resource "kubernetes_config_map_v1" "aws_config" {
  metadata {
    name      = "aws-load-balancer-controller-aws-config"
    namespace = "kube-system"
  }

  data = {
    "config" = <<-EOT
      [default]
      region = ${var.region}
      role_arn = ${module.role.role_arn}
      web_identity_token_file = ${var.token_path}
    EOT
  }
}
