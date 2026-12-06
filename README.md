# cloudlab-iac

Infrastructure as code for my AWS cloud lab: reusable OpenTofu modules, and the
live environment built from them.

* **[`main.tf`](main.tf)** at the root is the live environment, what actually runs in the
  account. It only calls modules under `modules/`.
* **[`modules/`](modules)** are reusable on their own, each with a README that explains
  its design.
* **[`examples/`](examples)** show each module in isolation, with local state.

## What runs

| Piece | Module | Status |
|-------|--------|--------|
| Teleport, the single front door: SSH, Kubernetes and app access, with recording and audit | [`modules/teleport`](modules/teleport) | Live |
| Cloud dev workspace: ephemeral spot VM reached only through Teleport | `modules/workspace` | Planned |
| Talos Kubernetes clusters, bootstrapped into Flux | [`modules/talos-cluster`](modules/talos-cluster) | On demand |

Nothing accepts inbound connections except the Teleport proxy on 443.
Clusters and the workspace dial out to it.

## Modules

| Module | What |
|--------|------|
| [`modules/talos-cluster`](modules/talos-cluster) | A Talos cluster in AWS, bootstrapped into Flux in one apply. Wraps `cluster` and `bootstrap` |
| [`modules/cluster`](modules/cluster) | VPC, load balancer, ASGs, Talos machine config and bootstrap |
| [`modules/bootstrap`](modules/bootstrap) | Cilium, health gate, Flux, OIDC/IRSA, the AWS side of the add-ons |
| [`modules/network`](modules/network) | VPC and public subnets |
| [`modules/runner`](modules/runner) | Fargate OpenTofu runner for clusters whose APIs are private |
| [`modules/teleport`](modules/teleport) | Self-hosted Teleport Community Edition on one disposable instance |

The Flux repository the clusters sync is
[pfenerty/talos-aws-gitops](https://github.com/pfenerty/talos-aws-gitops).

## Applying the live environment

State is in S3. Settings that identify the account stay out of git, because
this repository is public:

```sh
# backend.hcl (gitignored)
bucket       = "<account-id>-infra-tfstate"
key          = "cloudlab/terraform.tfstate"
region       = "us-east-2"
encrypt      = true
use_lockfile = true

# terraform.tfvars (gitignored)
acme_email = "you@example.com"
```

```sh
flox activate
tofu init -backend-config=backend.hcl
tofu plan -out=tfplan && tofu apply tfplan
```

DNS for `pfenerty.dev` is on Cloudflare. `teleport.pfenerty.dev` and
`*.teleport.pfenerty.dev` are DNS-only (grey-cloud) A records pointing at the
`teleport_public_ip` output. Cloudflare's proxy would break Teleport's TLS
multiplexing and its Let's Encrypt challenge. First login is in
[`modules/teleport`](modules/teleport#first-login).

## License

MIT
