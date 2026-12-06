# modules / cluster

The AWS and Talos half: VPC, load balancer, security groups, autoscaling
groups, machine configuration and the Talos bootstrap. It produces a
cluster whose control plane is up and whose `kubeconfig` works, but whose
nodes are still `NotReady` - Talos runs with `cni: none`, so nothing
schedules until a CNI is installed. `modules/bootstrap` does that.

This module configures no providers. It needs `aws`, `talos` and `local`
from the caller, all of which can be configured up front, which is what
makes it safe to use with `count` and `for_each`.

## Generated files

Nothing is written to disk unless `config_output_path` is set. The
kubeconfig, talosconfig and machine configs are available as outputs
either way, and they all carry cluster credentials.

## Machine config size

The control plane machine config is applied as EC2 user data, which AWS
limits to 16 KB. A generated Talos control plane config is already around
11 KB before this module's patches, so there is roughly 5 KB of headroom.
Anything added to `common_machine_config_patch` in `talos/config` spends
it, and running out fails the apply with an AWS error that does not
mention the limit. This is why Cilium is installed with Helm rather than
as a Talos inline manifest: rendered, it is about 68 KB.

## Machine config updates

Talos reads user data once, at first boot, so the launch templates only ever
deliver a config change by replacing the node. `talos/apply` is the other
half: it applies the same rendered config to the nodes already running, over
the Talos API, so an edit reconfigures the cluster instead of rebuilding it -
while user data stays the channel that gets a newly launched node up
configured without anything to run by hand.

`instance_refresh` on the autoscaling groups is consequently off by default,
which leaves AMI changes to be rolled deliberately.
`machine_config_updates` holds all three knobs; the root README's "Machine
config updates" section is the long version, and `docs/hardening.md` covers
what still replaces or reboots a node.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
|------|---------|
| terraform | >= 1.9 |
| aws | ~> 6.65 |
| local | ~> 2.9 |
| talos | ~> 0.12 |

## Providers

| Name | Version |
|------|---------|
| aws | ~> 6.65 |

## Modules

| Name | Source | Version |
|------|--------|---------|
| compute | ./cloud-infra/compute | n/a |
| networking | ./cloud-infra/networking | n/a |
| talos\_apply\_control\_plane | ./talos/apply | n/a |
| talos\_apply\_workers | ./talos/apply | n/a |
| talos\_bootstrap | ./talos/bootstrap | n/a |
| talos\_config | ./talos/config | n/a |

## Resources

| Name | Type |
|------|------|
| [aws_caller_identity.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/caller_identity) | data source |
| [aws_instances.control_plane_instances](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/instances) | data source |
| [aws_instances.worker_instances](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/instances) | data source |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| additional\_tags | Extra tags applied to every resource this module creates, on top of the cluster, ManagedBy and Project tags. | `map(string)` | `{}` | no |
| availability\_zones | Availability Zones to create subnets in. Null means every zone the region currently reports, which is convenient but means the subnet layout changes if AWS adds a zone; pin it for anything long-lived. The availability\_zones output reports what was used. | `list(string)` | `null` | no |
| config\_output\_path | Directory to write the generated kubeconfig, talosconfig and machine config files into. Null, the default, writes nothing: the same files are available as outputs, and a module that writes into the caller's directory collides with itself when instantiated more than once. The files carry cluster credentials and are written mode 0600. | `string` | `null` | no |
| control\_plane\_node\_architecture | CPU architecture for control plane nodes. Must match control\_plane\_node\_instance\_type. | `string` | `"amd64"` | no |
| control\_plane\_node\_instance\_type | AWS EC2 instance type for control plane nodes | `string` | `"t3.medium"` | no |
| control\_plane\_nodes | Number of control plane nodes. etcd needs an odd number to hold quorum; 1 is fine for a throwaway cluster but has no redundancy, and an instance refresh will briefly take the API server away. | `number` | `1` | no |
| control\_plane\_root\_volume\_size | Size of the control plane root volume in GiB. | `number` | `50` | no |
| enable\_cross\_zone\_load\_balancing | Let each load balancer node forward to control plane targets in any zone. Off avoids inter-AZ transfer charges, and is only safe with a control plane node in every subnet. | `bool` | `true` | no |
| hardening | Machine config hardening, off by default because it changes what the cluster will admit. Passed through to the Talos config module; see docs/hardening.md for what it covers, what it deliberately leaves alone, and what has to be enforced outside the machine config. kubelet\_serving\_certificates additionally requires a CSR approver running in the cluster. The bootstrap module installs one when it is told the setting is on (its kubelet\_csr\_approver\_enabled input); if this module is used without it, one has to be provided, or kubectl logs, exec and port-forward stop working. | <pre>object({<br/>    enabled                        = optional(bool, false)<br/>    pod_security_enforce           = optional(string, "restricted")<br/>    pod_security_exempt_namespaces = optional(list(string), ["kube-system"])<br/>    kubelet_serving_certificates   = optional(bool, false)<br/>  })</pre> | `{}` | no |
| kubernetes\_api\_allowed\_cidr | CIDR allowed to reach the Kubernetes API on port 6443. Open to the internet by default; narrow it to your own address where you can. | `string` | `"0.0.0.0/0"` | no |
| kubernetes\_talos\_api\_access | Lets service accounts in the named Kubernetes namespaces obtain Talos API<br/>credentials carrying the named roles. Off by default.<br/><br/>This is how an in-cluster upgrade controller - tuppr, in the Flux bootstrap<br/>repository - calls the Talos upgrade API on each node, which is what makes<br/>a Talos version bump a change to a manifest rather than a fleet<br/>replacement or a run of `talosctl` by hand.<br/><br/>It is deliberately not part of `hardening`, because it is the opposite of<br/>hardening. `os:admin` is root on the machine as far as Talos is concerned:<br/>a pod holding it can read the machine config, certificate keys included,<br/>and replace it. That is a real widening of the cluster's trust boundary,<br/>and docs/hardening.md sets out what it buys and what it costs.<br/><br/>A namespace is the only granularity Talos offers here - there is no<br/>service account or pod selector - so the namespace named must hold<br/>nothing but the controller, and it must match the controller's release<br/>namespace exactly or every upgrade fails at the first node. The default<br/>is a dedicated `tuppr-system` rather than the conventional<br/>`system-upgrade`, which other operators also install into. | <pre>object({<br/>    enabled    = optional(bool, false)<br/>    roles      = optional(list(string), ["os:admin"])<br/>    namespaces = optional(list(string), ["tuppr-system"])<br/>  })</pre> | `{}` | no |
| kubernetes\_version | Kubernetes version | `string` | `"1.37.0"` | no |
| machine\_config\_updates | How a machine config change reaches nodes that are already running. The<br/>machine config is launch template user data, which Talos reads once at<br/>first boot, so on its own it only ever reaches a node by replacing it.<br/><br/>`apply_to_running_nodes` applies the rendered config to the existing<br/>control plane and baseline worker nodes over the Talos API, which is what<br/>`talosctl apply-config` does, so a config edit reconfigures the cluster<br/>rather than rebuilding it. User data is still what a newly launched node<br/>reads, so nodes the autoscaling groups or Karpenter bring up later come<br/>up configured without anything to run by hand.<br/><br/>`apply_mode` is how Talos applies it. The default dry-runs the change and<br/>stages it for the next boot if it would need a reboot, applying it<br/>immediately otherwise - which is what keeps a config edit from rebooting<br/>every control plane node at once, since Terraform has no way to serialise<br/>that. `auto` reboots where Talos says a reboot is required.<br/><br/>`instance_refresh` rolls both autoscaling groups whenever their launch<br/>template changes, which is the old behaviour and the only way an AMI<br/>change reaches existing nodes. Off by default: with it on, a one-line<br/>config edit replaces every node in the cluster. | <pre>object({<br/>    apply_to_running_nodes = optional(bool, true)<br/>    apply_mode             = optional(string, "staged_if_needing_reboot")<br/>    instance_refresh       = optional(bool, false)<br/>  })</pre> | `{}` | no |
| network | An existing VPC and public subnets to build the cluster in, instead of creating them. Create them with modules/network, which tags the subnets for this cluster; otherwise each subnet must carry `kubernetes.io/cluster/<project_name>` = `owned` or `shared`, and `karpenter.sh/discovery` = `<project_name>` for Karpenter. The subnets need a route to the internet: nodes take public addresses for egress. availability\_zones and vpc\_cidr are ignored when this is set. Needed when the cluster is applied from inside its own VPC, because the runner doing that has to exist first. | <pre>object({<br/>    vpc_id     = string<br/>    subnet_ids = list(string)<br/>  })</pre> | `null` | no |
| pod\_cidr | Pod subnet CIDR. Set on the Talos machine config and reused as Cilium's strict-mode egress CIDR so the two cannot drift apart. | `string` | `"10.244.0.0/16"` | no |
| private\_api | Keep both APIs off the internet. The Kubernetes API load balancer becomes internal, the Kubernetes and Talos API rules admit only the VPC's own CIDR (talos\_api\_allowed\_cidr and kubernetes\_api\_allowed\_cidr are ignored), and Terraform addresses nodes' Talos APIs by private IP. Terraform then has to run inside the VPC: see modules/runner, and pass network so the runner can exist before the cluster. People reach the cluster through Teleport. Set it when the cluster is created: changing it replaces the load balancer, and its DNS name is the cluster endpoint in every machine config. | `bool` | `false` | no |
| project\_name | Project name. Used as the prefix for every AWS resource name, as the Talos cluster name, and verbatim as the load balancer and target group name - which is what the constraints below come from. Required: every name this module creates derives from it, and several of them are account-global. | `string` | n/a | yes |
| region | AWS region the cluster runs in. This selects the Talos AMI and is handed to Karpenter; it does not configure the AWS provider, which is the caller's to set. | `string` | n/a | yes |
| talos\_api\_allowed\_cidr | CIDR allowed to reach the Talos API on port 50000. The default is open to the internet, which is what makes `terraform apply` work from anywhere but is the wrong setting for anything you care about: the Talos API administers the machines themselves. Narrow it to your own address. | `string` | `"0.0.0.0/0"` | no |
| talos\_version | Talos Linux version | `string` | `"v1.14.1"` | no |
| vpc\_cidr | IPv4 CIDR block for the VPC. Subnets are carved out of it with a /8 offset per Availability Zone, so it needs to be large enough for one /24 per zone. | `string` | `"172.31.0.0/16"` | no |
| worker\_node\_architecture | CPU architecture for worker nodes. Must match worker\_node\_instance\_type. | `string` | `"amd64"` | no |
| worker\_node\_instance\_type | AWS EC2 instance type for worker nodes | `string` | `"t3.medium"` | no |
| worker\_nodes\_max | Ceiling on the worker autoscaling group. Only reached by scaling the group by hand; elastic capacity comes from Karpenter instead. Must leave at least one instance of headroom above worker\_nodes\_min, which is what a rolling instance refresh launches its replacement into. | `number` | `5` | no |
| worker\_nodes\_min | Size the worker autoscaling group is created at. Nothing scales this group: it is the static baseline that Karpenter itself and the rest of the cluster add-ons run on, and Karpenter provisions everything above it. | `number` | `1` | no |
| worker\_root\_volume\_size | Size of the baseline worker root volume in GiB. | `number` | `50` | no |

## Outputs

| Name | Description |
|------|-------------|
| availability\_zones | Availability Zones the subnets were created in. Pin var.availability\_zones to this list to stop the layout moving. |
| bootstrap\_inputs | Cluster facts consumed by the bootstrap module. Pass straight to its `cluster` variable. |
| client\_configuration | Talos client certificates, for the Talos provider's own data sources and resources. |
| cluster\_endpoint | Kubernetes API endpoint, and the Talos cluster endpoint. |
| control\_plane\_ami\_id | AMI the control plane nodes boot from. |
| control\_plane\_autoscaling\_group\_name | Name of the control plane autoscaling group. |
| control\_plane\_private\_ips | Private addresses of the control plane nodes, ordered by instance ID, which is how Talos identifies them. |
| control\_plane\_public\_ips | Public addresses of the control plane nodes, ordered by instance ID. The Talos API listens here; node addresses themselves are private. |
| kubeconfig | Admin kubeconfig for the cluster. Contains cluster credentials. |
| load\_balancer\_dns | DNS name of the network load balancer in front of the control plane. |
| node\_count | Number of nodes the cluster is created with, before Karpenter provisions anything. Used to size add-ons whose replica counts cannot exceed the number of nodes. |
| oidc\_issuer\_url | URL the API server names as the issuer of its service account tokens, and where the bootstrap module publishes the OIDC discovery documents. Registered with AWS as an IAM identity provider. |
| subnet\_ids | Subnets the cluster runs in, ordered by Availability Zone. |
| talosconfig | Talos client configuration. Contains cluster credentials. |
| vpc\_id | ID of the VPC the cluster runs in. |
| worker\_ami\_id | AMI the worker nodes boot from, and the one Karpenter launches with. |
| worker\_private\_ips | Private addresses of the baseline worker nodes, ordered by instance ID. |
<!-- END_TF_DOCS -->
