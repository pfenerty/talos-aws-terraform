# Agent instructions: cloudlab-iac

Infrastructure as code for a cloud lab (formerly talos-aws-terraform), moving
from AWS to Google Cloud: Teleport and the dev workspace first, clusters later.
Reusable OpenTofu modules under `modules/`, and the **live environment** at
the repository root. README.md gives the overview. Each module's README
explains its design: `modules/talos-cluster/README.md` covers clusters
(bootstrap order, machine config size, identity, cost). CONTRIBUTING.md sets
the conventions. Read them before changing modules.

## Workspace

This repo is part of `~/code/infra`. See `~/code/infra/CLAUDE.md` for the
other repos and how changes propagate between them.

- **talos-aws-gitops** (`pfenerty/talos-aws-gitops`) is the Flux repository
  clusters sync. `modules/bootstrap` publishes the Secrets and ConfigMaps
  it reads (`cilium-config`, `karpenter-config`, `cluster-versions`, …). A
  change to their names or shapes lands here first, then in talos-aws-gitops.

## The live environment

`main.tf`, `variables.tf`, `outputs.tf` and `versions.tf` at the root are what
actually runs in the account. They only call modules. State is in Cloud Storage (`pfenerty-cloudlab-tfstate`), through
a gitignored `backend.hcl`, and account-specific secrets go in a gitignored
`terraform.tfvars`. Never commit either: the repo is public. Plan before every
apply and show the plan. Applies change real infrastructure.

## Layout

| Path | What |
|------|------|
| `main.tf` (root) | The live lab, on Google Cloud: `module.teleport` and `module.workspace` |
| `modules/talos-cluster` | Convenience wrapper: one cluster plus its bootstrap in one apply |
| `modules/cluster` | VPC, LB, ASGs, Talos machine config + bootstrap (`aws`, `talos`, `local`) |
| `modules/bootstrap` | Cilium, health gate, Flux, OIDC/IRSA, Karpenter AWS side (`kubernetes`, `helm`, `flux`) |
| `modules/network` | VPC and public subnets; called by `modules/cluster` unless it is given `network` |
| `modules/runner` | Fargate OpenTofu runner for `private_api` clusters, its image (`image/`), and the state bucket |
| `modules/teleport` | Standalone self-hosted Teleport server (AWS) |
| `modules/gcp/teleport` | The same on Google Cloud. `modules/gcp/` holds the GCP side of the migration |
| `modules/gcp/workspace` | The cloud dev workspace (template, data disk, Teleport GCP join) |
| `scripts/devbox` | Mac side of the workspace: up, down, status, ssh, snapshot |
| `scripts/remote.sh` | Laptop side of the runner: upload, run-task, follow logs, ECS Exec shell |
| `examples/` | Each module on its own, with local, gitignored state and tfvars |
| `docs/hardening.md` | STIG/CIS accounting |

## Quality gates

`flox activate` provides `tofu`, `talosctl`, `awscli2` and `kubescape`, plus
`bd` from `~/code/common`. Before pushing:

```sh
tofu fmt -recursive -check
tofu init -backend=false && tofu validate   # in each module and example
tofu init -backend-config=backend.hcl && tofu validate   # the root
pre-commit run --all-files   # tflint, terraform-docs, checkov (see CONTRIBUTING.md)
```

Generated `BEGIN_TF_DOCS` tables are regenerated with terraform-docs, never
edited by hand.

Packer (for `modules/workspace/image`) is not in the Flox env: it's
BSL-licensed, so Nix builds it from source, which takes a long time and a lot of
disk. Install it separately (e.g. Homebrew).

## Issue tracking

Beads (`bd`, prefix `lab`) syncs through Dolt over git (`refs/dolt/data`).
This repo is public, so its beads DB is too: don't use `bd remember`. Durable
knowledge goes in this file. Cross-repo epics live in the infra hub
(`~/code/infra/planning`, prefix `infraplan`). When an issue belongs to one,
note `Parent epic: infraplan-xyz`.

```bash
bd ready / bd show <id> / bd update <id> --claim / bd close <id>
```

Work on a branch and open a PR. Don't push to `main`.
