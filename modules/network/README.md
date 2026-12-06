# modules / network

The VPC a cluster runs in: one public /24 subnet per Availability Zone, an
internet gateway, and a default route. No NAT gateway, because nodes take
public addresses for egress.

[`modules/cluster`](../cluster) calls this itself unless it is given `network`,
so most configurations never call it directly. Call it yourself when something
has to exist in the VPC before the cluster does. The case this is for is
[`modules/runner`](../runner), which applies a cluster whose APIs are private
from inside its VPC. [`examples/private`](../../examples/private) shows the
two stages.

The subnets carry `kubernetes.io/cluster/<name>` and `karpenter.sh/discovery`
= `<name>`, so `name` must be the cluster's `project_name`.
`cluster_tag_value` defaults to `shared`. That tells the cloud controller
manager the subnets are not its to clean up, which is true when this
configuration, not the cluster's, owns them.

Give each network a distinct `vpc_cidr` if any two of them will ever be routed
together: the Teleport server's, another cluster's, an office VPN. Overlapping
ranges can't be peered.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
|------|---------|
| terraform | >= 1.9 |
| aws | ~> 6.65 |

## Providers

| Name | Version |
|------|---------|
| aws | ~> 6.65 |

## Modules

No modules.

## Resources

| Name | Type |
|------|------|
| [aws_default_security_group.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/default_security_group) | resource |
| [aws_internet_gateway.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/internet_gateway) | resource |
| [aws_route.internet_gateway](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/route) | resource |
| [aws_subnet.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/subnet) | resource |
| [aws_vpc.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc) | resource |
| [aws_availability_zones.available](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/availability_zones) | data source |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| availability\_zones | Availability Zones to create subnets in. Null means every zone the region currently reports, which is convenient but means the layout changes if AWS adds a zone; pin it for anything long-lived. It is also billed: the load balancer puts a node, and a chargeable public IPv4 address, in every subnet it spans. | `list(string)` | `null` | no |
| cluster\_tag\_value | Value of the `kubernetes.io/cluster/<name>` tag on the subnets. `owned` when modules/cluster creates the network for itself, `shared` otherwise, which tells the cloud controller manager the subnets are not its to clean up. | `string` | `"shared"` | no |
| name | Name for the network's resources, and the name of the cluster that will run in it: the subnets carry the `kubernetes.io/cluster/<name>` and `karpenter.sh/discovery` tags for it. Use the cluster's project\_name. | `string` | n/a | yes |
| tags | Tags applied to every resource. | `map(string)` | `{}` | no |
| vpc\_cidr | The IPv4 CIDR block for the VPC. Give every network a distinct one if any two will ever be routed together, by peering, a transit gateway or a VPN: overlapping ranges cannot be. | `string` | `"172.31.0.0/16"` | no |

## Outputs

| Name | Description |
|------|-------------|
| availability\_zones | Availability Zones the subnets were created in. |
| subnet\_ids | The public subnets, ordered by Availability Zone. |
| vpc\_cidr | CIDR block of the VPC. |
| vpc\_id | ID of the VPC. |
<!-- END_TF_DOCS -->
