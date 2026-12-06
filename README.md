# Talos Linux AWS Kubernetes Terraform

A reusable Terraform module for creating a Kubernetes cluster in AWS using
[Talos Linux](https://talos.dev), bootstrapped into GitOps with Flux in a
single `terraform apply`.

<details>
<summary>References</summary>

[Talos AWS Terraform Example](https://github.com/siderolabs/contrib/tree/main/examples/terraform/aws)

</details>

## Usage

Start from [`examples/full`](examples/full). Most of that file is provider
configuration, and that is unavoidable: a module cannot configure providers
on its caller's behalf, and the `kubernetes`, `helm` and `flux` providers
have to be built from the cluster's own kubeconfig, which does not exist
until the cluster module has applied.

```hcl
module "talos_cluster" {
  source = "github.com/pfenerty/talos-aws-terraform"

  project_name = "my-cluster"
  region       = "us-east-2"

  talos_api_allowed_cidr      = "203.0.113.4/32"
  kubernetes_api_allowed_cidr = "203.0.113.4/32"

  post_install = {
    flux = {
      enabled    = true
      git_url    = "ssh://git@github.com/you/talos-aws-gitops.git"
      git_branch = "main"
      ssh_key    = file("~/.ssh/flux")
    }
    extras = { ebs = true, karpenter = true }
  }
}
```

The root module is a convenience wrapper. For more than one cluster in a
single configuration, call [`modules/cluster`](modules/cluster) and
[`modules/bootstrap`](modules/bootstrap) directly: neither configures a
provider, so both work with `count` and `for_each`, while the wrapper still
needs one set of `kubernetes`/`helm`/`flux` provider configurations per
cluster and Terraform cannot generate those dynamically.

## Layout

| Module | What it does |
|--------|--------------|
| [`modules/cluster`](modules/cluster) | VPC, load balancer, security groups, autoscaling groups, Talos machine configuration and bootstrap. Needs `aws`, `talos` and `local`, all configurable up front. Produces a cluster whose API server answers and whose nodes are still `NotReady`. |
| [`modules/bootstrap`](modules/bootstrap) | Cilium, the health gate, Flux, the cluster's OIDC identity provider, and the AWS resources the Flux repository consumes. Needs `kubernetes`, `helm` and `flux`, which can only be configured from the cluster module's outputs. |
| [`modules/teleport`](modules/teleport) | A self-hosted Teleport server on one EC2 instance, with its state in DynamoDB and S3. Standalone: not called by the root module, because one server serves every cluster and outlives them. See [Teleport](#teleport). |
| [`modules/network`](modules/network) | The VPC and public subnets. `modules/cluster` calls it unless given `network`. Call it yourself when something has to exist in the VPC before the cluster does. |
| [`modules/runner`](modules/runner) | A Fargate task that runs OpenTofu inside the cluster's VPC, for clusters whose APIs are private, plus the bucket that holds their state. Standalone, like Teleport. See [Private APIs](#private-apis). |

The split is not stylistic. It is where the provider dependency actually
falls, and keeping it explicit is what lets the cluster half be reused.

## Bootstrap order

Talos runs with `cni: none` and kube-proxy disabled, so a freshly
bootstrapped cluster has no pod networking at all: CoreDNS cannot start and
every node is `NotReady`.

```
talos bootstrap → Cilium → talos_cluster_health → Flux → extras
```

Cilium is the only thing that can be installed into that cluster. Its agent,
envoy and operator workloads all run on the host network, the DaemonSets
tolerate every taint, and the operator tolerates `node.kubernetes.io/not-ready`
and `node.cloudprovider.kubernetes.io/uninitialized` specifically. The agents
reach the API server through KubePrism on `localhost:7445`, so they need
neither kube-proxy nor DNS.

Flux cannot: its controllers are ordinary pod-network Deployments and
source-controller needs CoreDNS to resolve the git remote. Which is why the
health gate sits between them rather than in front of both.

### Cilium ownership

Terraform installs a *bootstrap* Cilium - enough to get nodes to Ready,
without WireGuard encryption or Hubble - as the Helm release
`cilium-bootstrap`, and then stops. The Cilium `HelmRelease` in the Flux
bootstrap repository installs its own release, `kube-system-cilium`, takes
ownership of the existing objects and applies the full configuration,
including strict-mode WireGuard over `pod_cidr` and Hubble.
[`modules/bootstrap`](modules/bootstrap#cilium-ownership) explains why Flux
takes the objects over rather than upgrading Terraform's release.

So `cilium_bootstrap_version` only affects clusters being created. On a
running cluster Cilium belongs to Flux, and upgrading it there is the
supported path. Keep it at the Flux repository's Cilium version. Pod traffic is unencrypted for the window between the
bootstrap install and Flux's first reconcile.

## Machine config size

The machine config is applied as EC2 user data, which AWS caps at 16 KB of
raw, pre-base64 bytes. The rendered control plane config is 11564 bytes
before hardening and 12691 with it, against a worker's 2958; additions to the
config patches spend what is left. 228 of those bytes are the two API server
arguments that point service account tokens at the OIDC issuer, which are on
the control plane only, and `kubernetes_talos_api_access` costs 187 on every
role. With hardening, the kubelet serving certificates and the Talos API
access all enabled, the control plane config still leaves better than 3 KB
spare.

Each `talos_machine_configuration` data source asserts the result fits, so
this fails at plan with an error that says so. Exceeding it otherwise fails
the apply with an AWS error that does not mention user data, and Karpenter
nodes would fail to launch rather than fail a plan at all.

There is no way around the limit on this platform: the AWS platform reads
user data as-is, with no decompression, and the `talos.config` URL mechanism
is `metal`-only. This is also why Cilium is a Helm release rather than a Talos
inline manifest: rendered with the values above it is about 68 KB, and 18 KB
gzipped.

## Machine config updates

Talos reads user data once, at first boot. Afterwards a machine's
configuration lives in its `STATE` partition, and a running node never learns
that Terraform rendered something different. Left at that, the only way a
config edit reaches the fleet is by replacing every node in it - which, at
`control_plane_nodes = 1`, is an API server outage to deliver a one-line
change.

So the config is delivered twice, over two channels, because neither one
covers both populations of node:

* **Launch template user data**, which is what a node reads at boot. This is
  the only channel a node the autoscaling group brings up on its own ever
  sees - a scale-out, a replacement after a failed health check, a Karpenter
  node - and it is why a new node joins the cluster correctly with nothing to
  run by hand.
* **`talos_machine_configuration_apply` against the running nodes**, which is
  what `talosctl apply-config` does and what Talos expects. This is how an
  edit reaches the machines that are already up.

Both carry the same rendered string, so the two cannot disagree. `plan` shows
the second channel as a change to the apply resources rather than as a
replacement of the autoscaling groups' instances.

The knob is `machine_config_updates`:

```hcl
machine_config_updates = {
  apply_to_running_nodes = true                       # the second channel
  apply_mode             = "staged_if_needing_reboot" # how Talos applies it
  instance_refresh       = false                      # roll the ASGs instead
}
```

`apply_mode` defaults to `staged_if_needing_reboot`: Talos dry-runs the change
and, if applying it would need a reboot, stages it for the next boot instead
of taking the node down. Most of what this module puts in the machine config
does not need one - API server arguments, admission control, the audit policy
and kubelet settings all land live, restarting only the affected service. The
reason for the default is that Terraform creates the apply resources in
parallel and has no way to serialise them, so `auto` on a reboot-requiring
change reboots every control plane node at once and takes etcd's quorum with
it.

A staged change is on the node but not in effect. `terraform output` does not
surface which nodes staged, but the apply resources record it:

```sh
terraform state show 'module.cluster.module.talos_apply_control_plane[0].talos_machine_configuration_apply.this[0]'
```

Look at `resolved_apply_mode`. Where it reads `staged`, reboot the nodes one
at a time to pick the change up - `talosctl -n <private ip> reboot`, waiting
for the cluster to go healthy between each.

Two things this does not cover:

* **AMI changes.** Bumping `talos_version` writes a new launch template, and
  there is no in-place Talos upgrade path in this module, so new nodes boot
  the new image while existing ones stay on the old one. Roll them
  deliberately with `aws autoscaling start-instance-refresh`, or set
  `instance_refresh = true` to have Terraform roll both groups on every
  launch template change - which is the pre-existing behaviour, and replaces
  every node on a config edit as well.
* **Karpenter nodes.** They are not in either autoscaling group and Terraform
  does not know their addresses. Their config comes from `node-user-data` in
  the `karpenter-config` secret, and changing it is drift as far as Karpenter
  is concerned, so it replaces them - which is the right answer for capacity
  that is elastic by design, and is governed by the `NodePool`'s disruption
  budget rather than by Terraform.

## Talos and Kubernetes version upgrades

Neither of these is a config change, and neither is Terraform's to sequence.
An OS upgrade has to go node by node, draining and rebooting each one and
waiting for the cluster to come back healthy before starting the next -
Terraform creates resources in parallel and has no way to express that order.
There is no upgrade resource in the Talos provider to lean on either; it has
five resources and none of them upgrades anything.

So the sequencing belongs to a controller in the cluster, delivered by Flux,
the same way Cilium's day-2 configuration and Karpenter's `NodePool` already
are. [tuppr](https://github.com/home-operations/tuppr) reconciles a
`TalosUpgrade` and a `KubernetesUpgrade` resource, drains, upgrades, reboots
and verifies each node in turn, and runs one upgrade at a time cluster-wide.
It drives each upgrade from a Job pinned away from the node being upgraded, so
it never takes down the node it is running on.

A version bump is one pull request, against this repository:

```hcl
talos_version      = "v1.14.2"
kubernetes_version = "1.37.1"
```

Applying it does three things. The launch templates get the new AMI, so
anything the autoscaling groups or Karpenter launch from then on boots the new
version already. The machine config is re-rendered and applied to the running
nodes in place, as any other config change is. And both versions are published
into the cluster as the `cluster-versions` ConfigMap, which is what the
upgrade resources in the Flux repository read.

Flux then reconciles, the target version on the upgrade resources changes, and
tuppr rolls the fleet. **The apply returns before any of that has happened** -
it returns once the AMI and the ConfigMap are in place. A green pipeline means
the intent is recorded, not that the cluster has moved; `kubectl get
talosupgrade -w` is what says otherwise.

`kubernetes_talos_api_access` has to be on for any of this: it is what lets
tuppr's service account get a Talos API certificate. Read
[docs/hardening.md](docs/hardening.md) before enabling it - `os:admin` is root
on the machine as far as Talos is concerned, and the namespace is the only
granularity Talos offers, so it has to hold nothing but tuppr and it has to
match the chart's release namespace exactly.

```hcl
kubernetes_talos_api_access = { enabled = true }   # namespace: tuppr-system
```

Talos does not support arbitrary version jumps, and tuppr upgrades to exactly
the version it is given without checking. Bump one minor at a time.

## Hardening

`hardening` turns on Pod Security Admission at `restricted` and an API server
audit policy worth reading. It is off by default because both can stop
workloads being admitted.

Most of what a Kubernetes benchmark asks for is already how Talos generates
and runs the cluster, so the variable is deliberately small - and it is the
machine config half of a baseline, not a baseline. [docs/hardening.md](docs/hardening.md)
sets out what Talos already covers, what has to be enforced in the Flux
repository or the AWS layer instead, and how the config patches compose.
Turning `hardening` on for a cluster that is already running reconfigures its
nodes rather than replacing them; see [Machine config updates](#machine-config-updates)
for how, and for the one case that still needs a reboot.

`hardening.kubelet_serving_certificates` is separate and opt-in. It makes the
kubelet bootstrap a CA-signed serving certificate instead of self-signing one,
and the API server verify it. That needs a kubelet-serving CSR approver in the
cluster, because kube-controller-manager will not approve those requests
itself, so turning it on also installs
[`kubelet-csr-approver`](https://github.com/postfinance/kubelet-csr-approver)
during bootstrap, after Cilium, and the cluster health check waits for it.
Without an approver nodes would still register and run pods, while `kubectl
logs`, `exec`, `port-forward` and metrics-server stopped working, and Talos
would report the control plane's static pods as missing, until the requests
were approved.

The approver follows Cilium's ownership model: Terraform creates the release
(`kube-system-kubelet-csr-approver` in `kube-system`) and never touches it
again, so `kubelet_csr_approver_version` only affects new clusters, and Flux can
adopt it with a `HelmRelease` of the same name and namespace. It accepts only
requests whose name matches the private DNS names EC2 gives the nodes in the
cluster's region and whose addresses fall inside the VPC CIDR. On a cluster
that is already running, turning the setting on briefly leaves `logs` and
`exec` failing, until the approver is installed and has approved each node's
request.

The doc also carries a rule-by-rule coverage matrix for all 92 rules of the
DISA Kubernetes STIG, marking each as covered here, owed by the Flux bootstrap
repository, uncheckable as written on an immutable node, or not covered - and
a written disposition for the 22 uncheckable ones, aimed at an assessor.

## Node autoscaling

Worker capacity comes from [Karpenter](https://karpenter.sh), enabled with
`post_install.extras.karpenter`. The worker autoscaling group is not scaled
by anything: it is a fixed baseline sized by `worker_nodes_min`, there to run
Karpenter itself and the other cluster add-ons, and Karpenter provisions
everything above it.

Terraform owns the AWS side and the handoff to Flux:

* An IAM role scoped to the Karpenter controller policy, adapted from the
  upstream CloudFormation template, assumable only by Karpenter's own service
  account. The EKS-only grants are dropped, along with the instance-profile
  write grants: Karpenter launches nodes into the existing worker instance
  profile rather than managing one of its own.
* An SQS interruption queue, and the EventBridge rules that feed spot
  interruption, rebalance, instance state change, capacity reservation
  interruption and health events into it.
* `karpenter.sh/discovery = <project name>` tags on the subnets and on the
  internal security group, which is how the `EC2NodeClass` selects them.
* `karpenter-config` and `karpenter-vars` secrets in `flux-system`, and a
  `karpenter-aws-config` ConfigMap in `kube-system`.

The Karpenter `HelmRelease`, `EC2NodeClass` and `NodePool` live in the Flux
bootstrap repository and read those. `karpenter-config` carries
`cluster-name`, `cluster-endpoint` (Karpenter only discovers this by itself on
EKS), `region`, `interruption-queue`, `discovery-tag`,
`node-instance-profile`, `node-ami-id`, `node-user-data`, `node-architecture`
and `capacity-types`, and the `HelmRelease` reads it through `valuesFrom`,
which resolves secrets in the `HelmRelease`'s own namespace.

`karpenter-vars` carries the node facts again for the `EC2NodeClass` and
`NodePool`, which are plain manifests read through `postBuild.substituteFrom`.
It is a separate secret because substitution rejects any key that isn't a
valid identifier, and every `karpenter-config` key has a dash. Its keys are
`cluster_name`, `discovery_tag`, `node_instance_profile`, `node_ami_id`,
`node_architecture`, `node_user_data` and `capacity_types`.

The second object exists because the controller's AWS identity is not a chart
value: it is read from the environment, and the chart's only hook for that is
`controller.envFrom`, which resolves in the *pod's* namespace. It carries
`AWS_ROLE_ARN`, `AWS_WEB_IDENTITY_TOKEN_FILE` and `AWS_REGION`, and no
credential - see [Cluster identity](#cluster-identity).

### What the NodePool reads

`node-architecture` and `capacity-types` are `NodePool` requirements rather
than `EC2NodeClass` fields, but both are Terraform's to decide. The
architecture has to agree with the AMI pinned in `node-ami-id` - Karpenter
would otherwise happily launch an `arm64` instance from an `amd64` image, and
the node would never register. `capacity-types` comes from `var.karpenter`,
and defaults to allowing both `spot` and `on-demand`.

Spot is safe to allow here by construction: the interruption queue and the
EventBridge rules above are exactly what lets Karpenter see a reclamation
notice and drain the node inside its two-minute window. It is the single
largest lever on what elastic capacity costs - see [Cost](#cost).

Substitution is a plain string replace, so in `karpenter-vars` the two values
that are not simple scalars are JSON-encoded: `capacity_types` is a JSON
array, which is a YAML flow sequence, and `node_user_data` is a JSON string,
which is a YAML double-quoted scalar with its newlines escaped. Both are used
bare:

```yaml
# NodePool
requirements:
  - key: kubernetes.io/arch
    operator: In
    values: ["${node_architecture}"]
  - key: karpenter.sh/capacity-type
    operator: In
    values: ${capacity_types}
---
# EC2NodeClass
spec:
  amiFamily: Custom
  userData: ${node_user_data}
```

Terraform publishes the values; the `NodePool` has to be wired to read them.
Until it is, `var.karpenter` changes nothing about what Karpenter provisions.

`node-user-data` is a Talos worker machine config, so the `EC2NodeClass` needs
`amiFamily: Custom`. Two things follow from that. Karpenter does not get to
generate the user data, so the config carries
`--register-with-taints=karpenter.sh/unregistered:NoExecute` itself - Karpenter
requires that taint on nodes it launches and removes it once the `NodeClaim` is
registered. And the value is multi-line, which is why `karpenter-vars` carries
it JSON-encoded: substituted raw, a string replace would break the YAML
indentation. Flux doesn't rescan substituted text, so a `$` inside the
machine config needs no escaping.

## Flux bootstrap repository

The post-install extras are written against
[pfenerty/talos-aws-gitops](https://github.com/pfenerty/talos-aws-gitops) and
publish what it reads - the `cilium-config`, `karpenter-config`,
`karpenter-vars`, `aws-load-balancer-controller-config` and
`teleport-agent-config` secrets, the
`cloud-controller-manager-aws-config`, `ebs-csi-driver-aws-config`,
`karpenter-aws-config`, `aws-load-balancer-controller-aws-config` and
`cluster-versions` ConfigMaps, and `aws-loadbalancer-config`. Fork it, or
use it as the reference for your own. Using them with a different GitOps
repository means matching those names and shapes;
[`modules/bootstrap`](modules/bootstrap) documents each one.

### The upgrade resources

`cluster-versions` is read differently from the rest. Everything else is
pulled into a `HelmRelease` through `valuesFrom`, but tuppr's chart templates
only the controller - there is no `HelmRelease` to hang a `TalosUpgrade` off -
so the upgrade resources are plain manifests and Flux substitutes the versions
into them:

```yaml
# clusters/<project_name>/tuppr-system/upgrades.yaml
apiVersion: tuppr.home-operations.com/v1alpha1
kind: TalosUpgrade
metadata:
  name: cluster
spec:
  talos:
    version: ${talos_version}
---
apiVersion: tuppr.home-operations.com/v1alpha1
kind: KubernetesUpgrade
metadata:
  name: kubernetes
spec:
  kubernetes:
    version: ${kubernetes_version}
```

```yaml
# the Kustomization that renders that path
spec:
  postBuild:
    substituteFrom:
      - kind: ConfigMap
        name: cluster-versions
        optional: false
```

`postBuild` substitution is a plain string replace - which is why the machine
config in `karpenter-vars` is JSON-encoded, and why a version needs nothing. It applies to every manifest the Kustomization renders, so a
literal `$` anywhere under that path has to be escaped as `$$`.

Both keys carry a leading `v`, which is what the upgrade resources validate
against. `talos_version` already has one; `kubernetes_version` does not, since
the Talos machine config wants it without, so the ConfigMap normalises it -
the value there is `v1.37.0` where the Terraform variable is `1.37.0`.

Flux syncs `clusters/<project_name>`, and bootstrap writes only the
`flux-system` directory inside it. Everything else the cluster runs is
committed to that directory in the bootstrap repository *before* the apply:

```sh
git clone ssh://git@github.com/you/talos-aws-gitops.git
cd talos-aws-gitops
./scripts/new-cluster.sh my-cluster
git add clusters/my-cluster && git commit -m "Add my-cluster" && git push
```

talos-aws-gitops's template includes tuppr, which needs
`kubernetes_talos_api_access = { enabled = true }`. Without it, drop tuppr
from the cluster's overlay; its README lists what each add-on needs from
this module.

Apply with the path empty and the cluster comes up with Flux installed and
nothing else, which is a valid thing to want but rarely what was meant. The
path is `terraform output flux_path`.

## Cluster identity

Nothing in this cluster holds an AWS key pair. The cloud controller manager,
the EBS CSI driver and Karpenter each assume an IAM role by presenting a
service account token the cluster signed - IRSA, without EKS.

Making that work off EKS takes three things, and the module does all three:

* **The cluster's OpenID Connect documents, published where AWS can read
  them.** AWS verifies a token by fetching the issuer's discovery document
  and public keys over anonymous HTTPS. EKS serves them from the control
  plane; here the API server cannot, because anonymous authentication is off
  and turning it on to expose two documents would be a far worse trade. They
  are copied from the API server into an S3 bucket instead - as they are,
  rather than reconstructed, so they cannot disagree with it.
* **The API server naming that URL as its issuer.** `service-account-issuer`
  is the bucket's URL and `api-audiences` adds `sts.amazonaws.com` alongside
  it. Both are in the machine config, which is why the bucket is named before
  the cluster is created and why changing this on a running cluster
  invalidates every service account token until the kubelets refresh them.
* **A trust policy per role that names one service account.** `sub` is pinned
  to `system:serviceaccount:kube-system:<name>` and `aud` to
  `sts.amazonaws.com`, both with `StringEquals`. A token from any other
  workload is refused.

This is also what makes the metadata service worth closing. Both launch
templates set an IMDS hop limit of 1, so a pod cannot reach `169.254.169.254`
at all: a packet leaving a pod's network namespace has already spent its one
hop. Without that, a role scoped to a single service account would be no
constraint at all, because any pod could ask the metadata service for the
node's credentials instead. The control plane role is consequently empty -
the cloud controller manager was its only consumer - and the worker role
keeps nothing but ECR pull and `ec2:Describe*`, both used by the kubelet on
the host.

The cost is that nothing in a pod may read instance metadata. The cloud
controller manager is given its region and VPC in a cloud config file, and
the EBS CSI node plugin is told to read its instance facts from the
Kubernetes API; both are configured in the Flux bootstrap repository. A
workload added later that expects IMDS will not work.

## Exposure

`talos_api_allowed_cidr` and `kubernetes_api_allowed_cidr` both default to
`0.0.0.0/0`. That is what lets `terraform apply` bootstrap the cluster from
wherever you happen to be running it, and it means both APIs are reachable from
the internet on a default apply.

The Talos API is the one to care about: port 50000 administers the machines
themselves, below Kubernetes. Set both to your own address:

```hcl
talos_api_allowed_cidr      = "203.0.113.4/32"
kubernetes_api_allowed_cidr = "203.0.113.4/32"
```

### Teleport

For named users, short-lived credentials and an audit log instead of
everyone sharing the admin kubeconfig, put the Kubernetes API behind a
self-hosted Teleport cluster (18.1.5 or later).
[`modules/teleport`](modules/teleport) builds one: a single EC2 instance with
its state in DynamoDB and S3, applied separately, from
[`examples/teleport`](examples/teleport), because one server serves every
cluster. Its `proxy_addr` output is what a cluster takes:

```hcl
teleport = {
  enabled    = true
  proxy_addr = "teleport.example.com:443"
}
```

The Teleport Kubernetes agent is a component in the Flux bootstrap
repository. It dials out to the proxy, so it opens no inbound port. It joins
with Teleport's Kubernetes OIDC join method: it presents its own service
account token, and Teleport verifies the token against the OIDC issuer the
cluster already publishes for IRSA (see [Cluster identity](#cluster-identity)).
No join secret exists to leak. Create the join token once, after the apply:

```sh
terraform output -raw teleport_provision_token | tctl create -f
tsh kube login <project_name>
```

[`modules/bootstrap`](modules/bootstrap#teleport-access) covers how the join
is verified and how Teleport roles map to RBAC.

This does not close either CIDR by itself. Terraform reaches the Kubernetes
API directly through its `kubernetes`, `helm` and `flux` providers, and the
Talos API directly to apply machine config, and the first apply has to,
because the agent does not exist yet. The Talos API is not behind Teleport
at all. [Private APIs](#private-apis) takes both off the internet.

### Private APIs

`private_api = true` takes both APIs off the internet. The Kubernetes API load
balancer becomes internal, both API rules admit only the VPC's CIDR, and
Terraform addresses the Talos APIs by private IP. People reach Kubernetes
through Teleport. Terraform runs inside the VPC, in
[`modules/runner`](modules/runner): a Fargate task started for each plan or
apply by [`scripts/remote.sh`](scripts/remote.sh), with no inbound access and
nothing running between applies.

The runner has to exist before the cluster, so it can't live in a VPC the
cluster creates. Build the network first with
[`modules/network`](modules/network), and pass it in:

```hcl
network = {
  vpc_id     = "vpc-..."
  subnet_ids = ["subnet-...", "subnet-...", "subnet-..."]
}
private_api = true
```

[`examples/private`](examples/private) has both stages. Set `private_api` when
the cluster is created: changing it replaces the load balancer, whose DNS name
is the endpoint in every machine config.

For the Talos API, which Teleport doesn't cover, and for the cluster when
Teleport is down, `remote.sh shell` opens a shell inside the VPC over ECS
Exec, with `talosctl` and `kubectl`.

## Cost

Nothing here is a managed service, so the bill is the sum of the parts. There
is no EKS control plane fee and no NAT gateway - nodes carry public addresses
and reach the internet through the internet gateway directly, which is the
single biggest line item this layout avoids.

What remains, in rough order of how much of it there usually is:

| Line item | Billed per | Set by |
| --- | --- | --- |
| EC2 instances | instance-hour | `*_node_instance_type`, `control_plane_nodes`, `worker_nodes_min`, and whatever Karpenter provisions |
| gp3 root volumes | GiB-month | `control_plane_root_volume_size`, `worker_root_volume_size` |
| Public IPv4 addresses | address-hour | one per node, plus one per Availability Zone the load balancer spans (none with `private_api`, whose load balancer is internal) |
| Network load balancer | hour, plus NLCU-hour | fixed |
| Internet egress | GiB | workload |
| Inter-AZ transfer | GiB, both directions | `enable_cross_zone_load_balancing`, and pod placement |
| S3, SQS, EventBridge | request | negligible; these exist for IRSA and Karpenter interruption |

Four knobs move it meaningfully.

**Pin `availability_zones`.** Left unset it creates a subnet in every zone the
region currently reports, and the load balancer puts a node - and a chargeable
public IPv4 address - in each one. In a six-zone region that is four addresses
more than a three-zone cluster needs, for no redundancy a three-zone cluster
does not already have. Pinning it is also what stops the subnet layout moving
if AWS adds a zone, so there is no reason not to:

```hcl
availability_zones = ["us-east-1a", "us-east-1b", "us-east-1c"]
```

Read the `availability_zones` output of a first apply to see what you got.

**Allow spot for Karpenter.** `var.karpenter.capacity_types` defaults to
`["spot", "on-demand"]`, and elastic capacity is where the instance-hours
actually accumulate. This is safe here in a way it is not on a cluster without
an interruption queue: Terraform creates the queue and the EventBridge rules,
so Karpenter drains a reclaimed node rather than losing it. The `NodePool` has
to be wired to read the value - see
[What the NodePool reads](#what-the-nodepool-reads).

**Size the root volumes.** Both default to 50 GiB. Talos itself is tiny; the
disk is sized for what lands in `EPHEMERAL` - etcd's data directory on a
control plane node, container images and ephemeral storage on a worker. Raise
`worker_root_volume_size` for an image-heavy workload rather than raising both.
gp3 is left at its included 3000 IOPS and 125 MB/s baseline, which is free at
any volume size; provisioning above it is billed separately and nothing here
needs it.

Note that this does not size the nodes Karpenter launches - those take their
block device mapping from the `EC2NodeClass` in the Flux bootstrap repository,
which is where to set it for the population that actually grows.

**Consider Graviton.** `control_plane_node_architecture` and
`worker_node_architecture` select the Talos AMI, and both default to `amd64` so
that an existing cluster does not move underneath you. Graviton instance
families are materially cheaper than their x86 equivalents at the same size,
and a Talos control plane has nothing architecture-specific in it. Workers are
the ones to check first: every image the cluster runs needs an `arm64` variant,
and `worker_node_architecture` also pins what Karpenter is allowed to provision.

```hcl
control_plane_node_instance_type = "t4g.medium"
control_plane_node_architecture  = "arm64"
worker_node_instance_type        = "t4g.medium"
worker_node_architecture         = "arm64"
```

Changing either on a running cluster is a node replacement, not an in-place
change. The architecture is in the launch template, and
`machine_config_updates.instance_refresh` is off by default, so nothing rolls
on its own: new nodes come up on the new architecture and existing ones stay
where they are until they are replaced deliberately. On the control plane that
is an etcd membership change per node, so do it one at a time and with a
working etcd backup - see [Machine config updates](#machine-config-updates).

Two things this module does not do, because neither belongs in Terraform:
Savings Plans and Reserved Instances are account-level commitments, and the
baseline groups here are a reasonable thing to cover with one. Right-sizing
`t3.medium` is a workload question - it is a default, not a recommendation.

## Credentials

`kubeconfig` and `talosconfig` are outputs, both marked sensitive:

```sh
terraform output -raw kubeconfig > ~/.kube/talos
```

Nothing is written to disk unless `config_output_path` is set, which is what
a module gets to do rather than dropping fixed filenames into whatever
directory it was called from. Set it and the kubeconfig, talosconfig and
machine configs are written there at mode 0600; their names are in
`.gitignore`.

The cluster is functional when the apply returns: it blocks on
`talos_cluster_health` until etcd has quorum, every node's kubelet is up and
the control plane components are live, so there is nothing to wait out
afterwards. `cluster_health_timeout` (default 10 minutes) caps that wait. It
is a ceiling rather than a delay, but note that Terraform re-reads the health
check on refresh, so it also bounds how long a `plan` blocks when the cluster
is unreachable.

## State

There is no backend configured, so state is a local file. It holds the cluster
CA key and the Flux deploy key in plaintext - so it is worth moving somewhere
encrypted and locked before this is more than a scratch cluster. There are no
long-lived AWS credentials in it: everything in the cluster that talks to AWS
assumes a role, and the roles are named in state rather than held there.

```hcl
# backend.tf
terraform {
  backend "s3" {
    bucket       = "your-state-bucket"
    key          = "talos-aws-terraform/terraform.tfstate"
    region       = "us-east-2"
    encrypt      = true
    use_lockfile = true
  }
}
```

The bucket has to exist first, with versioning on. Migrate with
`terraform init -migrate-state`.

A cluster applied through [`modules/runner`](modules/runner) must have a
remote backend, because the runner keeps nothing between tasks. Its bucket is
made for that. See [State](modules/runner#state) there.

## Development

```sh
terraform fmt -check -recursive -diff
terraform init -backend=false      # no state or AWS credentials needed
terraform validate
tflint --recursive
checkov -d . --config-file .checkov.yaml --framework terraform
```

`pre-commit install` runs all of these on commit, plus the `terraform-docs`
regeneration. `.checkov.yaml` lists the checks that do not apply to this
cluster, each with the reason.

Each module has a README with a generated variable and output table. See
`CONTRIBUTING.md` for the conventions.

## License

MIT.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
|------|---------|
| terraform | >= 1.9 |
| aws | ~> 6.65 |
| flux | ~> 1.9 |
| helm | ~> 3.3 |
| kubernetes | ~> 3.2 |
| local | ~> 2.9 |
| talos | ~> 0.12 |
| tls | ~> 4.4 |

## Providers

No providers.

## Modules

| Name | Source | Version |
|------|--------|---------|
| bootstrap | ./modules/bootstrap | n/a |
| cluster | ./modules/cluster | n/a |

## Resources

No resources.

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| additional\_tags | Extra tags applied to every resource this module creates, on top of the cluster, ManagedBy and Project tags. | `map(string)` | `{}` | no |
| availability\_zones | Availability Zones to create subnets in. Null means every zone the region currently reports, which is convenient but means the subnet layout changes if AWS adds a zone; pin it for anything long-lived. The availability\_zones output reports what was used. Pinning it is also the single cheapest change here: the load balancer places a node, and a chargeable public IPv4 address, in every subnet it spans, so an unpinned six-zone region bills four addresses a three-zone cluster would not. See "Cost" in the README. | `list(string)` | `null` | no |
| cilium\_bootstrap\_version | Cilium chart version installed to get the cluster to Ready. Changing it affects new clusters only: on an existing cluster Cilium belongs to Flux, and the bootstrap module deliberately stops reconciling the release after creating it. Keep it at the Flux repository's Cilium version: Flux takes the bootstrap objects over with a server-side apply, which leaves behind settings only an older chart renders. | `string` | `"1.20.5"` | no |
| cluster\_health\_timeout | How long to wait for the cluster to report healthy before giving up. This is a ceiling, not a delay: the check returns as soon as the cluster is ready. Terraform re-reads the health check on refresh, so this also bounds how long a plan blocks when the cluster is unreachable. | `string` | `"10m"` | no |
| config\_output\_path | Directory to write the generated kubeconfig, talosconfig and machine config files into. Null, the default, writes nothing: the same files are available as outputs, and a module that writes into the caller's directory collides with itself when instantiated more than once. The files carry cluster credentials and are written mode 0600. | `string` | `null` | no |
| control\_plane\_node\_architecture | CPU architecture for control plane nodes, selecting the Talos AMI. Must match control\_plane\_node\_instance\_type: a mismatch fails to boot with nothing useful in the console. Changing it on a running cluster replaces every control plane node, one etcd member at a time - see "Cost" in the README before flipping it. | `string` | `"amd64"` | no |
| control\_plane\_node\_instance\_type | AWS EC2 instance type for control plane nodes. Graviton families (t4g, m7g, c7g) are materially cheaper than their x86 equivalents; pair them with control\_plane\_node\_architecture = "arm64". | `string` | `"t3.medium"` | no |
| control\_plane\_nodes | Number of control plane nodes. etcd needs an odd number to hold quorum; 1 is fine for a throwaway cluster but has no redundancy, and an instance refresh will briefly take the API server away. | `number` | `1` | no |
| control\_plane\_root\_volume\_size | Size of the control plane root volume in GiB. Talos itself needs very little; this is sized for etcd's data directory and the control plane images. | `number` | `50` | no |
| enable\_cross\_zone\_load\_balancing | Let each load balancer node forward to control plane targets in any Availability Zone. On by default, because with fewer control plane nodes than subnets some zones hold no target at all and the API would be unreachable through them. Turning it off avoids inter-AZ transfer charges on API traffic, and is only safe with a control plane node in every subnet the balancer spans. | `bool` | `true` | no |
| hardening | Machine config hardening, off by default because it changes what the cluster will admit. `enabled` turns on a real API server audit policy and Pod Security Admission enforcing the standard named below. It is the machine config half of a hardening baseline and not the whole of one: docs/hardening.md sets out what it covers, what Talos already does without it, and what has to be enforced in the Flux repository or the AWS layer instead. `kubelet_serving_certificates` makes the kubelet bootstrap a CA-signed serving certificate rather than self-signing one, and the API server verify it. That needs a CSR approver in the cluster, because kube-controller-manager will not approve kubelet serving requests itself, so turning it on also installs kubelet-csr-approver during bootstrap, and Flux can adopt the release afterwards. | <pre>object({<br/>    enabled                        = optional(bool, false)<br/>    pod_security_enforce           = optional(string, "restricted")<br/>    pod_security_exempt_namespaces = optional(list(string), ["kube-system"])<br/>    kubelet_serving_certificates   = optional(bool, false)<br/>  })</pre> | `{}` | no |
| hubble\_ca\_validity\_hours | Lifetime of the self-signed Hubble trust anchor, in hours. The default of 12 is carried over from before this was configurable and is almost certainly too short for a CA that cert-manager issues from - raise it, or move the trust anchor to cert-manager entirely. | `number` | `12` | no |
| karpenter | Karpenter provisioning policy, published into the karpenter-config secret for the NodePool in the Flux bootstrap repository to read. `capacity_types` is the set of EC2 purchase options the NodePool may provision; allowing spot is the single largest lever on the cost of elastic capacity, and is safe here because this module creates the interruption queue Karpenter drains reclaimed nodes from. Drop to ["on-demand"] for workloads that cannot absorb a two-minute interruption notice. | <pre>object({<br/>    capacity_types = optional(list(string), ["spot", "on-demand"])<br/>  })</pre> | `{}` | no |
| kubelet\_csr\_approver\_version | kubelet-csr-approver chart version installed when hardening.kubelet\_serving\_certificates is on. Changing it affects new clusters only: the bootstrap module deliberately stops reconciling the release after creating it, so Flux can adopt it. | `string` | `"1.2.16"` | no |
| kubernetes\_api\_allowed\_cidr | CIDR allowed to reach the Kubernetes API on port 6443. Open to the internet by default; narrow it to your own address where you can. | `string` | `"0.0.0.0/0"` | no |
| kubernetes\_talos\_api\_access | Lets service accounts in the named Kubernetes namespaces obtain Talos API<br/>credentials carrying the named roles. Off by default.<br/><br/>This is how an in-cluster upgrade controller - tuppr, in the Flux bootstrap<br/>repository - calls the Talos upgrade API on each node, which is what makes<br/>a Talos version bump a change to a manifest rather than a fleet<br/>replacement or a run of `talosctl` by hand.<br/><br/>It is deliberately not part of `hardening`, because it is the opposite of<br/>hardening. `os:admin` is root on the machine as far as Talos is concerned:<br/>a pod holding it can read the machine config, certificate keys included,<br/>and replace it. That is a real widening of the cluster's trust boundary,<br/>and docs/hardening.md sets out what it buys and what it costs.<br/><br/>A namespace is the only granularity Talos offers here - there is no<br/>service account or pod selector - so the namespace named must hold<br/>nothing but the controller, and it must match the controller's release<br/>namespace exactly or every upgrade fails at the first node. The default<br/>is a dedicated `tuppr-system` rather than the conventional<br/>`system-upgrade`, which other operators also install into. | <pre>object({<br/>    enabled    = optional(bool, false)<br/>    roles      = optional(list(string), ["os:admin"])<br/>    namespaces = optional(list(string), ["tuppr-system"])<br/>  })</pre> | `{}` | no |
| kubernetes\_version | Kubernetes version | `string` | `"1.37.0"` | no |
| machine\_config\_updates | How a machine config change reaches nodes that are already running. The<br/>machine config is launch template user data, which Talos reads once at<br/>first boot, so on its own it only ever reaches a node by replacing it.<br/><br/>`apply_to_running_nodes` applies the rendered config to the existing<br/>control plane and baseline worker nodes over the Talos API, which is what<br/>`talosctl apply-config` does, so a config edit reconfigures the cluster<br/>rather than rebuilding it. User data is still what a newly launched node<br/>reads, so nodes the autoscaling groups or Karpenter bring up later come<br/>up configured without anything to run by hand.<br/><br/>`apply_mode` is how Talos applies it. The default dry-runs the change and<br/>stages it for the next boot if it would need a reboot, applying it<br/>immediately otherwise - which is what keeps a config edit from rebooting<br/>every control plane node at once, since Terraform has no way to serialise<br/>that. `auto` reboots where Talos says a reboot is required.<br/><br/>`instance_refresh` rolls both autoscaling groups whenever their launch<br/>template changes, which is the old behaviour and the only way an AMI<br/>change reaches existing nodes. Off by default: with it on, a one-line<br/>config edit replaces every node in the cluster. | <pre>object({<br/>    apply_to_running_nodes = optional(bool, true)<br/>    apply_mode             = optional(string, "staged_if_needing_reboot")<br/>    instance_refresh       = optional(bool, false)<br/>  })</pre> | `{}` | no |
| network | An existing VPC and public subnets to build the cluster in, instead of creating them. Create them with modules/network, which tags the subnets for this cluster; otherwise each subnet must carry `kubernetes.io/cluster/<project_name>` = `owned` or `shared`, and `karpenter.sh/discovery` = `<project_name>` for Karpenter. The subnets need a route to the internet: nodes take public addresses for egress. availability\_zones and vpc\_cidr are ignored when this is set. Needed when the cluster is applied from inside its own VPC, because the runner doing that has to exist first. | <pre>object({<br/>    vpc_id     = string<br/>    subnet_ids = list(string)<br/>  })</pre> | `null` | no |
| pod\_cidr | Pod subnet CIDR. Set on the Talos machine config and reused as Cilium's strict-mode egress CIDR so the two cannot drift apart. | `string` | `"10.244.0.0/16"` | no |
| post\_install | What to install once the cluster is up. Flux bootstraps from the git repository described here; the extras are Terraform-managed AWS resources that the Flux bootstrap repository consumes, so they require Flux. Cilium is not listed: it is not optional, because the cluster cannot reach a healthy state without a CNI. | <pre>object({<br/>    flux = object({<br/>      enabled    = bool<br/>      git_url    = string<br/>      git_branch = string<br/>      ssh_key    = string<br/>    })<br/>    extras = object({<br/>      ebs                      = bool<br/>      karpenter                = bool<br/>      load_balancer_controller = optional(bool, false)<br/>    })<br/>  })</pre> | <pre>{<br/>  "extras": {<br/>    "ebs": false,<br/>    "karpenter": false,<br/>    "load_balancer_controller": false<br/>  },<br/>  "flux": {<br/>    "enabled": false,<br/>    "git_branch": "",<br/>    "git_url": "",<br/>    "ssh_key": ""<br/>  }<br/>}</pre> | no |
| private\_api | Keep both APIs off the internet. The Kubernetes API load balancer becomes internal, the Kubernetes and Talos API rules admit only the VPC's own CIDR (talos\_api\_allowed\_cidr and kubernetes\_api\_allowed\_cidr are ignored), and Terraform addresses nodes' Talos APIs by private IP. Terraform then has to run inside the VPC: see modules/runner, and pass network so the runner can exist before the cluster. People reach the cluster through Teleport. Set it when the cluster is created: changing it replaces the load balancer, and its DNS name is the cluster endpoint in every machine config. | `bool` | `false` | no |
| project\_name | Project name. Used as the prefix for every AWS resource name, as the Talos cluster name, and verbatim as the load balancer and target group name - which is what the constraints below come from. Required: every name this module creates derives from it, and several of them are account-global. | `string` | n/a | yes |
| region | AWS region the cluster runs in. This selects the Talos AMI and is handed to Karpenter; it does not configure the AWS provider, which is the caller's to set. | `string` | n/a | yes |
| talos\_api\_allowed\_cidr | CIDR allowed to reach the Talos API on port 50000. The default is open to the internet, which is what makes `terraform apply` work from anywhere but is the wrong setting for anything you care about: the Talos API administers the machines themselves. Narrow it to your own address. | `string` | `"0.0.0.0/0"` | no |
| talos\_version | Talos Linux version | `string` | `"v1.14.1"` | no |
| teleport | Access to the Kubernetes API through a self-hosted Teleport cluster (18.1.5 or later), off by default. Publishes the teleport-agent-config secret for the Teleport Kubernetes agent in the Flux bootstrap repository, and the teleport\_provision\_token output to create on the Teleport cluster with `tctl create`. The agent joins with the Kubernetes OIDC join method, against the OIDC issuer this module already publishes for IRSA, so it holds no join secret. `proxy_addr` is the proxy's `host:port`; `cluster_name` defaults to its host, and `token_name` to `<project_name>-kube-agent`. Requires Flux. | <pre>object({<br/>    enabled      = optional(bool, false)<br/>    proxy_addr   = optional(string, "")<br/>    cluster_name = optional(string, "")<br/>    token_name   = optional(string, "")<br/>  })</pre> | `{}` | no |
| vpc\_cidr | IPv4 CIDR block for the VPC. Subnets are carved out of it with a /8 offset per Availability Zone, so it needs to be large enough for one /24 per zone. | `string` | `"172.31.0.0/16"` | no |
| worker\_node\_architecture | CPU architecture for worker nodes, selecting the Talos AMI. Must match worker\_node\_instance\_type. Also published to Karpenter, which pins its NodePool's kubernetes.io/arch to it, so this decides the architecture of every node the cluster ever provisions - not just the baseline group. | `string` | `"amd64"` | no |
| worker\_node\_instance\_type | AWS EC2 instance type for the baseline worker nodes. Graviton families (t4g, m7g, c7g) are materially cheaper than their x86 equivalents; pair them with worker\_node\_architecture = "arm64", and check that every image the cluster runs has an arm64 variant first. | `string` | `"t3.medium"` | no |
| worker\_nodes\_max | Ceiling on the worker autoscaling group. Only reached by scaling the group by hand; elastic capacity comes from Karpenter instead. Must leave at least one instance of headroom above worker\_nodes\_min, which is what a rolling instance refresh launches its replacement into. | `number` | `5` | no |
| worker\_nodes\_min | Size the worker autoscaling group is created at. Nothing scales this group: it is the static baseline that Karpenter itself and the rest of the cluster add-ons run on, and Karpenter provisions everything above it. | `number` | `1` | no |
| worker\_root\_volume\_size | Size of the baseline worker root volume in GiB. This is where container images and ephemeral storage live, so it is the one to raise for an image-heavy workload. It does not size the nodes Karpenter launches: those take their block device mapping from the EC2NodeClass in the Flux bootstrap repository. | `number` | `50` | no |

## Outputs

| Name | Description |
|------|-------------|
| availability\_zones | Availability Zones the subnets were created in. Pin var.availability\_zones to this list to stop the layout moving. |
| cluster\_endpoint | Kubernetes API endpoint, and the Talos cluster endpoint. |
| control\_plane\_ami\_id | AMI the control plane nodes boot from. |
| control\_plane\_autoscaling\_group\_name | Name of the control plane autoscaling group. |
| flux\_path | Path inside the Flux bootstrap repository this cluster syncs from. |
| kubeconfig | Admin kubeconfig for the cluster. Contains cluster credentials: `terraform output -raw kubeconfig > ~/.kube/talos` rather than letting it into a log. |
| load\_balancer\_dns | DNS name of the network load balancer in front of the control plane. |
| subnet\_ids | Subnets the cluster runs in, ordered by Availability Zone. |
| talosconfig | Talos client configuration. Contains cluster credentials. |
| teleport\_provision\_token | Teleport join token for this cluster's Kubernetes agent, as YAML for `tctl create -f`. Null unless teleport is enabled. |
| vpc\_id | ID of the VPC the cluster runs in. |
| worker\_ami\_id | AMI the worker nodes boot from, and the one Karpenter launches with. |
<!-- END_TF_DOCS -->
