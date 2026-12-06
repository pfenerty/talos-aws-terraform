# modules / bootstrap

Everything that happens against a running cluster: Cilium, the health gate,
Flux, and the AWS resources the Flux bootstrap repository consumes.

Order matters here and is the reason this module exists separately:

1. **Cilium**, which is the only thing that can be installed into a cluster
   with no CNI. Its agent, envoy and operator all run on the host network,
   the DaemonSets tolerate every taint, and the operator tolerates
   `node.kubernetes.io/not-ready` and
   `node.cloudprovider.kubernetes.io/uninitialized` specifically. The agents
   reach the API server over KubePrism on `localhost:7445`, so they need
   neither kube-proxy nor DNS.
2. **`talos_cluster_health`**, which now has something to wait for. Before
   Cilium, nodes never go Ready and this gate can only time out.
3. **Flux**, whose controllers are ordinary pod-network Deployments and
   whose source-controller needs CoreDNS to resolve the git remote. Flux
   cannot be bootstrapped before step 1.
4. **The cluster's OIDC identity provider**, which publishes the API server's
   discovery documents to S3 and registers them with IAM. Everything that
   follows authenticates to AWS by assuming a role with a service account
   token, so this has to exist before any of it starts.
5. **The extras**, which publish roles and configuration into Kubernetes for
   the bootstrap repository to consume.

## Cilium ownership

The `helm_release` here is the *bootstrap* install: enough Cilium for nodes
to reach Ready, without WireGuard encryption or Hubble. It carries
`lifecycle { ignore_changes = all }`, so Terraform creates it once and never
reconciles it again.

It is named `cilium-bootstrap`, not `kube-system-cilium`, so the Cilium
`HelmRelease` in the Flux bootstrap repository never upgrades it. Flux finds
no release of its own name, installs `kube-system-cilium`, and takes
ownership of the existing objects, whose names and selectors do not depend on
the release name. Terraform's release stays at revision 1. If Flux upgraded
it instead, its recorded chart version would stop matching what the helm
provider resolves - an OCI chart's version carries a digest as build
metadata - and every later plan and destroy would fail. `ignore_changes` does
not prevent that check.

Consequences:

* Pod traffic is unencrypted between this install and Flux's first
  reconcile.
* `cilium_bootstrap_version` only affects new clusters. Upgrading Cilium on
  a running cluster is Flux's job.
* Keep `cilium_bootstrap_version` at the Flux repository's Cilium version.
  The takeover is a server-side apply, so a setting only the older chart
  renders survives it.
* `helm list -n kube-system` shows `cilium-bootstrap` as deployed though it
  owns nothing. Uninstalling it deletes every object in its manifest, which
  is what destroying this module does on teardown. Never uninstall it by hand.

## Kubelet CSR approver ownership

When `kubelet_csr_approver_enabled` is set - modules/talos-cluster ties it to
`hardening.kubelet_serving_certificates` - the `csr-approver` submodule installs
`kubelet-csr-approver` after Cilium. It follows the same model as Cilium: a
release named `kube-system-kubelet-csr-approver` in `kube-system`, created once
with `lifecycle { ignore_changes = all }`, which a Flux `HelmRelease` of the
same name and namespace can adopt. `kubelet_csr_approver_version` only affects
new clusters.

The cluster health check waits for it. With `serverTLSBootstrap` on, a control
plane kubelet has no certificate to answer on port 10250 until one is approved,
and Talos reads the static pod status from that port, so the cluster does not
report healthy until the approver has approved the control plane's request. See
docs/hardening.md for what it accepts and why.

## Flux bootstrap repository contract

This module is written against
[pfenerty/talos-aws-gitops](https://github.com/pfenerty/talos-aws-gitops) and
publishes the values that repository reads:

| Object | Namespace | Written when |
|--------|-----------|--------------|
| `cilium-config` secret | `flux-system` | Flux enabled. Carries `pod-cidr`, which the Cilium HelmRelease needs as its strict-mode egress CIDR - it must match the pod CIDR the machine configs were generated with. |
| `karpenter-config` secret | `flux-system` | `extras.karpenter`. Read by `valuesFrom`, which resolves secrets in the HelmRelease's namespace. |
| `cloud-controller-manager-aws-config` ConfigMap | `kube-system` | Flux enabled. `cloud.conf` for `--cloud-config`, and a shared AWS config file naming the role to assume. |
| `ebs-csi-driver-aws-config` ConfigMap | `kube-system` | `extras.ebs`. `AWS_ROLE_ARN`, `AWS_WEB_IDENTITY_TOKEN_FILE`, `AWS_REGION`. |
| `karpenter-vars` secret | `flux-system` | `extras.karpenter`. The node facts again, for the `EC2NodeClass` and `NodePool` through `postBuild.substituteFrom`: identifier keys, with `node_user_data` and `capacity_types` JSON-encoded so each substitutes as one line of valid YAML. |
| `karpenter-aws-config` ConfigMap | `kube-system` | `extras.karpenter`. The same three variables. |
| `aws-load-balancer-controller-config` secret | `flux-system` | `extras.load_balancer_controller`. `cluster-name`, `region` and `vpc-id`, for the chart's `clusterName`, `region` and `vpcId` through `valuesFrom`. |
| `aws-load-balancer-controller-aws-config` ConfigMap | `kube-system` | `extras.load_balancer_controller`. A shared AWS config file under the key `config`, as for the cloud controller manager: mount it and point `AWS_CONFIG_FILE` at it. The chart's `serviceAccount.name` must be `aws-load-balancer-controller`, which the role's trust policy names. |
| `teleport-agent-config` secret | `flux-system` | `teleport.enabled`. `proxy-addr`, `teleport-cluster-name`, `kube-cluster-name` and `token-name`, for the Teleport agent chart's `proxyAddr`, `teleportClusterName`, `kubeClusterName` and `joinParams.tokenName` through `valuesFrom`. The chart must run as the service account `teleport-kube-agent` in the namespace `teleport-agent`, which the join token names. |
| `aws-loadbalancer-config` secret | `flux-system` | Flux enabled. Nothing in the bootstrap repository reads it today. |

None of these carries an AWS credential. Each component assumes a role with a
projected service account token, mounted at `/var/run/secrets/aws/token` -
a path that appears both in the config written here and in the volume mount
in the bootstrap repository, and that nothing checks the agreement of. A
mismatch surfaces as an `AssumeRoleWithWebIdentity` failure in the workload's
logs, not as an error here.

Flux syncs `clusters/<project_name>`, and `flux_bootstrap_git` writes only
`flux-system` inside it. The Kustomizations that describe what the cluster runs
are committed to that directory beforehand, which is why the path is the
project name rather than something generated: a path that is not known until
after the apply cannot be populated before it.

## Teleport access

`teleport.enabled` publishes what the Teleport Kubernetes agent in the Flux
bootstrap repository needs to join a self-hosted Teleport cluster, and the
`teleport_provision_token` output: the join token to create on that cluster.

The agent joins with Teleport's Kubernetes OIDC join method, which needs
Teleport 18.1.5 or later on the auth service. The chart mounts a projected
service account token whose audience is the Teleport cluster's name. The
auth service checks the token's signature against the cluster's OIDC
discovery documents, which the `oidc` submodule already publishes to S3 for
IRSA, and checks its subject against the token's allow rule,
`teleport-agent:teleport-kube-agent`. So nothing secret changes hands. There
is no static join token to leak or rotate, no AWS role, and a token from any
other service account is refused.

The token has to exist before the agent can join. Until it does, the agent
retries and the HelmRelease stays unready:

```sh
terraform output -raw teleport_provision_token | tctl create -f
```

The agent's ClusterRole lets it impersonate any user or group. That is how it
proxies requests, so what a person can actually do in the cluster is set by the
`kubernetes_groups` and `kubernetes_users` of their Teleport role, mapped to
RBAC in the cluster. Mapping a role to `system:masters` hands out the
equivalent of the admin kubeconfig.

`flux.patch.yaml` patches every Flux Deployment to tolerate
`node.cloudprovider.kubernetes.io/uninitialized`. This is load-bearing: with
`cloud-provider=external` the nodes carry that taint until the AWS cloud
controller manager runs, and the cloud controller manager is installed *by*
Flux. Remove the patch and every Flux pod stays Pending forever.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
|------|---------|
| terraform | >= 1.9 |
| aws | ~> 6.65 |
| flux | ~> 1.9 |
| helm | ~> 3.3 |
| http | ~> 3.5 |
| kubernetes | ~> 3.2 |
| talos | ~> 0.11 |
| tls | ~> 4.4 |

## Providers

| Name | Version |
|------|---------|
| aws | ~> 6.65 |
| flux | ~> 1.9 |
| http | ~> 3.5 |
| kubernetes | ~> 3.2 |
| talos | ~> 0.11 |

## Modules

| Name | Source | Version |
|------|--------|---------|
| cilium | ./cilium | n/a |
| cloud\_controller | ./cloud-controller | n/a |
| ebs | ./ebs | n/a |
| karpenter | ./karpenter | n/a |
| kubelet\_csr\_approver | ./csr-approver | n/a |
| lb\_controller | ./lb-controller | n/a |
| oidc | ./oidc | n/a |

## Resources

| Name | Type |
|------|------|
| [flux_bootstrap_git.this](https://registry.terraform.io/providers/fluxcd/flux/latest/docs/resources/bootstrap_git) | resource |
| [kubernetes_config_map_v1.cluster_versions](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/config_map_v1) | resource |
| [kubernetes_secret_v1.aws_lb_config](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/secret_v1) | resource |
| [kubernetes_secret_v1.cilium_config](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/secret_v1) | resource |
| [kubernetes_secret_v1.teleport_agent_config](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/secret_v1) | resource |
| [aws_caller_identity.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/caller_identity) | data source |
| [http_http.api_ready](https://registry.terraform.io/providers/hashicorp/http/latest/docs/data-sources/http) | data source |
| [talos_cluster_health.this](https://registry.terraform.io/providers/siderolabs/talos/latest/docs/data-sources/cluster_health) | data source |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| cilium\_bootstrap\_version | Cilium chart version installed to get the cluster to Ready. Changing it affects new clusters only: on an existing cluster Cilium belongs to Flux, and this module deliberately stops reconciling the release after creating it. Keep it at the Flux repository's Cilium version: Flux takes the bootstrap objects over with a server-side apply, which leaves behind settings only an older chart renders. | `string` | `"1.20.5"` | no |
| cluster | Everything this module needs to know about the cluster it is bootstrapping. Pass the cluster module's bootstrap\_inputs output straight through. | <pre>object({<br/>    project_name       = string<br/>    region             = string<br/>    pod_cidr           = string<br/>    talos_version      = string<br/>    kubernetes_version = string<br/>    cluster_endpoint   = string<br/>    load_balancer_dns  = string<br/>    client_configuration = object({<br/>      ca_certificate     = string<br/>      client_certificate = string<br/>      client_key         = string<br/>    })<br/>    # Control plane addresses Terraform reaches the Talos API at: public, or<br/>    # private when the cluster's APIs are private.<br/>    talos_endpoints                 = list(string)<br/>    control_plane_private_ips       = list(string)<br/>    worker_private_ips              = list(string)<br/>    node_count                      = number<br/>    worker_instance_profile_name    = string<br/>    worker_iam_role_arn             = string<br/>    worker_ami_id                   = string<br/>    worker_architecture             = string<br/>    karpenter_worker_machine_config = string<br/><br/>    # IRSA. The bucket is created here but named by the cluster module,<br/>    # because the issuer URL built from it is in the API server's machine<br/>    # config, and the cluster module is what renders that.<br/>    oidc_bucket     = string<br/>    oidc_issuer_url = string<br/><br/>    # Facts the cloud controller manager is given in its cloud config, now<br/>    # that a pod cannot read them from the instance metadata service.<br/>    vpc_id    = string<br/>    subnet_id = string<br/><br/>    # The kubelet serving certificate approver only accepts requests for<br/>    # addresses inside it.<br/>    vpc_cidr = string<br/><br/>    # Admin credentials for the Kubernetes API, used to read the cluster's<br/>    # own OIDC discovery documents. The endpoints are not anonymous.<br/>    kubernetes_client_configuration = object({<br/>      ca_certificate     = string<br/>      client_certificate = string<br/>      client_key         = string<br/>    })<br/><br/>    tags = map(string)<br/>  })</pre> | n/a | yes |
| cluster\_health\_timeout | How long to wait for the cluster to report healthy before giving up. This is a ceiling, not a delay: the check returns as soon as the cluster is ready. Terraform re-reads the health check on refresh, so this also bounds how long a plan blocks when the cluster is unreachable. | `string` | `"10m"` | no |
| extras | Terraform-managed AWS resources that the Flux bootstrap repository consumes. They publish their credentials into flux-system secrets, so they require Flux. | <pre>object({<br/>    ebs                      = bool<br/>    karpenter                = bool<br/>    load_balancer_controller = optional(bool, false)<br/>  })</pre> | <pre>{<br/>  "ebs": false,<br/>  "karpenter": false,<br/>  "load_balancer_controller": false<br/>}</pre> | no |
| flux | Flux bootstrap. Disabled by default; when enabled, Flux is bootstrapped from the git repository described here and takes ownership of everything in the cluster, Cilium's day-2 configuration included. | <pre>object({<br/>    enabled    = bool<br/>    git_url    = string<br/>    git_branch = string<br/>    ssh_key    = string<br/>  })</pre> | <pre>{<br/>  "enabled": false,<br/>  "git_branch": "",<br/>  "git_url": "",<br/>  "ssh_key": ""<br/>}</pre> | no |
| hubble\_ca\_validity\_hours | Lifetime of the self-signed Hubble trust anchor, in hours. The default of 12 is carried over from before this was configurable and is almost certainly too short for a CA that cert-manager issues from - raise it, or move the trust anchor to cert-manager entirely. | `number` | `12` | no |
| karpenter | Karpenter provisioning policy, published into the karpenter-config secret<br/>for the NodePool in the Flux bootstrap repository to read.<br/><br/>`capacity_types` is the list of EC2 purchase options the NodePool may<br/>provision, in no particular order - Karpenter's own price-capacity-optimized<br/>strategy decides between them, and listing spot first does not prefer it.<br/>The default allows both, which is what makes elastic capacity cost a<br/>fraction of the baseline; drop to ["on-demand"] for workloads that cannot<br/>absorb a two-minute interruption notice.<br/><br/>Spot is safe to allow here by construction: this module creates the<br/>interruption queue and the EventBridge rules that feed it, so Karpenter<br/>sees the reclamation notice and drains the node rather than losing it.<br/><br/>This only sets what Terraform publishes. The NodePool has to read it -<br/>see "Node autoscaling" in the README for the valuesFrom entry. | <pre>object({<br/>    capacity_types = optional(list(string), ["spot", "on-demand"])<br/>  })</pre> | `{}` | no |
| kubelet\_csr\_approver\_enabled | Install the kubelet serving certificate approver. Set it to the cluster's hardening.kubelet\_serving\_certificates: that setting makes the kubelets request serving certificates from the cluster CA, and without an approver those requests stay pending and kubectl logs, exec, port-forward and metrics-server stop working. | `bool` | `false` | no |
| kubelet\_csr\_approver\_version | kubelet-csr-approver chart version installed when kubelet\_csr\_approver\_enabled is set. Changing it affects new clusters only: this module stops reconciling the release after creating it, so Flux can adopt it. | `string` | `"1.2.16"` | no |
| teleport | Access to the Kubernetes API through a self-hosted Teleport cluster. Off<br/>by default.<br/><br/>When enabled, this module publishes the teleport-agent-config secret for<br/>the Teleport Kubernetes agent in the Flux bootstrap repository, and the<br/>teleport\_provision\_token output: the join token to create on the<br/>Teleport cluster with `tctl create`. The agent joins with the Kubernetes<br/>OIDC join method, so it holds no join secret. It presents its own service<br/>account token, and Teleport verifies that token against the OIDC<br/>discovery documents this module already publishes for IRSA. That method<br/>needs Teleport 18.1.5 or later on the auth service.<br/><br/>`proxy_addr` is the Teleport proxy's public `host:port`, for example<br/>`teleport.example.com:443`. `cluster_name` is the Teleport cluster's<br/>name, which is the audience the agent's token is minted for, and defaults<br/>to the proxy's host. `token_name` defaults to `<project_name>-kube-agent`.<br/><br/>Requires Flux, because the agent is installed by it. | <pre>object({<br/>    enabled      = optional(bool, false)<br/>    proxy_addr   = optional(string, "")<br/>    cluster_name = optional(string, "")<br/>    token_name   = optional(string, "")<br/>  })</pre> | `{}` | no |

## Outputs

| Name | Description |
|------|-------------|
| cluster\_healthy | Set once the cluster has reported healthy. Depend on this to order work after the cluster is usable. |
| flux\_path | Path inside the Flux bootstrap repository this cluster syncs from. |
| teleport\_provision\_token | Teleport join token for this cluster's Kubernetes agent, as YAML for `tctl create`. Null unless teleport is enabled. It admits only the agent's service account, verified against the cluster's public OIDC issuer, so it carries no secret. |
<!-- END_TF_DOCS -->
