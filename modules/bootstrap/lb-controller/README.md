# modules / bootstrap / lb-controller

The AWS Load Balancer Controller's identity, and the cluster facts its chart
needs. Enabled by `extras.load_balancer_controller`.

The controller cannot read instance metadata - the nodes' IMDS hop limit of 1
stops a pod - so everything it would have found there is published instead:

* **Chart values**, in the `flux-system` secret
  `aws-load-balancer-controller-config`: `cluster-name`, `region` and
  `vpc-id`, read through `valuesFrom` into `clusterName`, `region` and
  `vpcId`. The cluster name is the project name, which is also the
  `kubernetes.io/cluster` tag the cluster module puts on subnets and security
  groups - how the controller finds where to place a load balancer.
* **Credentials**, as a role assumed with the controller's own service account
  token. The role ARN arrives as a shared AWS config file in the `kube-system`
  ConfigMap `aws-load-balancer-controller-aws-config`, as for the cloud
  controller manager, because this chart has no `envFrom` and its `env` is a
  plain Helm value.

The trust policy names the service account `aws-load-balancer-controller`.
Left to the chart, the name follows the Helm release name, which Flux prefixes
with the target namespace, so the Flux repository has to set
`serviceAccount.name` explicitly.

`policy.json` is upstream's `docs/install/iam_policy.json` for the chart's
appVersion (v3.7.1), unchanged. Replace it from the matching release tag when
the controller is upgraded.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
|------|---------|
| terraform | >= 1.9 |
| aws | ~> 6.65 |
| kubernetes | ~> 3.2 |

## Providers

| Name | Version |
|------|---------|
| kubernetes | ~> 3.2 |

## Modules

| Name | Source | Version |
|------|--------|---------|
| role | ../irsa-role | n/a |

## Resources

| Name | Type |
|------|------|
| [kubernetes_config_map_v1.aws_config](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/config_map_v1) | resource |
| [kubernetes_secret_v1.values](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/secret_v1) | resource |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| oidc | The cluster's IAM identity provider. Pass the oidc module's outputs. | <pre>object({<br/>    provider_arn = string<br/>    issuer_host  = string<br/>  })</pre> | n/a | yes |
| project\_name | Project name, used as the role name prefix and published as the controller's clusterName - which must match the kubernetes.io/cluster tag on the cluster's subnets and security groups. | `string` | n/a | yes |
| region | AWS region the cluster runs in. Set explicitly because the controller can no longer read it from instance metadata. | `string` | n/a | yes |
| service\_account | Service account the controller runs as. The Flux repository has to set the chart's serviceAccount.name to this: left to the chart, the name follows the Helm release name, which Flux prefixes with the target namespace. | `string` | `"aws-load-balancer-controller"` | no |
| tags | Tags applied to every resource this module creates. | `map(string)` | `{}` | no |
| token\_path | Path the projected service account token is mounted at in the controller's pod. Must match the volume mount in the Flux bootstrap repository. | `string` | n/a | yes |
| vpc\_id | VPC the cluster runs in. Set explicitly for the same reason. | `string` | n/a | yes |

## Outputs

| Name | Description |
|------|-------------|
| role\_arn | ARN of the role the AWS Load Balancer Controller assumes. |
<!-- END_TF_DOCS -->
