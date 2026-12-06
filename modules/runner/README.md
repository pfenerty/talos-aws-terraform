# modules / runner

Runs OpenTofu inside a cluster's VPC, for clusters built with
`private_api = true`. Their Kubernetes API load balancer is internal, and
their Talos APIs admit only the VPC, so Terraform has to run from inside it.

Nothing runs between applies. Each plan, apply or tofu command is one Fargate
task, started on demand by [`scripts/remote.sh`](../../scripts/remote.sh). The
task fetches a source bundle from this module's bucket, runs, writes its plan
back, and exits. Nothing reaches a task inbound.

People don't use this to reach the cluster. That is Teleport's job
([`modules/teleport`](../teleport)). This is for Terraform, and for the
break-glass shell when Teleport is down.

## What it builds

| Piece | Why |
|-------|-----|
| An ECR repository | The runner image. Immutable tags, scanned on push, KMS-encrypted, last ten images kept |
| An ECS cluster and task definition | One container, the runner image, at the tag `image_tag` names |
| A security group | Egress only |
| An S3 bucket | `state/` for the s3 backend of every configuration the runner applies, and `runs/` for source bundles and saved plans, expired after `run_retention_days`. Versioned, encrypted, private, TLS-only |
| A CloudWatch log group | Every run's output, and every ECS Exec session, kept `log_retention_days` |
| An execution role | ECS's, to pull the image and write logs. Scoped to this repository and log group |
| A task role | What OpenTofu runs as: the bucket, ECS Exec, and `task_role_policy_arns` |

Tasks take a public address, because the cluster's VPC has no NAT gateway:
the image comes from ECR, providers from the registry, and AWS APIs from the
internet. The security group, not the address, is what keeps them closed.

## Getting started

[`examples/private`](../../examples/private) has two stages. `runner/` builds
the network and this module from your own machine. `cluster/` is the cluster,
applied through the runner.

1. Apply the runner stage, and write the settings file `remote.sh` reads:

   ```sh
   cd examples/private/runner
   terraform init && terraform apply
   terraform output -raw runner_env > ../cluster/.runner.env
   ```

2. Build and push the image, for the task definition's architecture, under
   the exact name the `image` output gives:

   ```sh
   image="$(terraform output -raw image)"
   aws ecr get-login-password | docker login --username AWS --password-stdin "${image%%/*}"
   docker build --platform linux/amd64 -t "$image" ../../../modules/runner/image
   docker push "$image"
   ```

   Tags are immutable. To roll out a rebuilt image, push it under a new tag
   and change `image_tag`.

3. In the cluster stage, set `bucket` in `backend.hcl` to the `bucket` output,
   write `terraform.tfvars`, then plan and apply:

   ```sh
   cd ../cluster
   ../../../scripts/remote.sh plan
   ../../../scripts/remote.sh apply <run-id the plan printed>
   ```

`remote.sh plan` uploads the directory and starts a task. It streams the log
and exits with the task's exit code. The plan is saved under the run's
directory in the bucket, and `apply <run-id>` applies exactly that plan. A
plan made stale by a later apply is refused. `remote.sh run <tofu args>` runs
any other command, for example `run state list` or
`run output cluster_endpoint`.

## State

The runner refuses a configuration with no remote backend, because local
state would vanish with the task. Point an `s3` backend at this module's
bucket, under `state/`. A backend block can't take variables, so
the runner passes a `backend.hcl` next to it to `tofu init -backend-config`
when there is one:

```hcl
# backend.hcl
bucket       = "<bucket output>"
key          = "state/cluster.tfstate"
region       = "us-east-2"
encrypt      = true
use_lockfile = true
```

`use_lockfile` locks with an S3 object instead of a DynamoDB table and needs
OpenTofu 1.10 or later, which the image has. Interrupting `remote.sh` stops
only the log stream; the task keeps running. Stopping the task mid-apply
leaves the lock held and the cluster half-changed. If that happens, release
the lock with `remote.sh run force-unlock -force <lock id>`.

The runner stage's own state is local in the example. Move it into the
bucket, under its own key, with `terraform init -migrate-state` once more
than one person will change it.

## What the bucket and logs hold

A source bundle is the working directory as it stands, minus `.terraform`,
local state, `tfplan` and `.runner.env`. It includes `terraform.tfvars` and
whatever secrets that file holds, such as a Flux deploy key. State holds the
cluster CA key. Both live only in this bucket, which only the task role and
the account's administrators can read.

Everything a task prints is in CloudWatch Logs. Plan output never shows
values Terraform marks sensitive, but `tofu output -raw` does. So never use
`remote.sh run output -raw kubeconfig`. The same goes for the shell, whose
session is logged too.

## Who holds the runner's role

Building a cluster creates VPCs, IAM roles, instances and load balancers, so
in practice `task_role_policy_arns` is `AdministratorAccess` or close to it.
Anyone who can start a task holds that role, because `run-task` accepts a
command override. Treat `ecs:RunTask` on this task definition, together with
`iam:PassRole` on its two roles, as administrator access to the account.

Pushing an image is less direct. Tags are immutable, so a new image runs
only once `image_tag` names it, and that takes an apply. Restrict
`ecr:PutImage` all the same.

An operator running `remote.sh` needs:

| For | Actions | On |
|-----|---------|----|
| Starting and watching tasks | `ecs:RunTask`, `ecs:DescribeTasks`, `ecs:StopTask` | the task definition family, and tasks in the cluster |
| Handing ECS the roles | `iam:PassRole` | the task and execution roles |
| Uploading and checking runs | `s3:PutObject`, `s3:GetObject`, `s3:ListBucket` | the bucket, `runs/*` |
| Following logs | `logs:FilterLogEvents`, `logs:DescribeLogStreams` | the log group |
| The shell | `ecs:ExecuteCommand` | tasks in the cluster |
| Pushing the image | `ecr:GetAuthorizationToken`, plus the push actions on the repository | the repository |

## Break-glass shell

`remote.sh shell` starts a task in shell mode and connects to it over ECS
Exec. The task runs for up to an hour, and `remote.sh` stops it when you
disconnect. It needs the AWS Session Manager plugin on your machine. The
shell is inside the VPC, with `talosctl`, `kubectl` and `tofu`, and it
doesn't depend on Teleport.

The admin credentials are in state. Write them to files; don't print them,
because the session is logged:

```sh
mkdir -p ~/s && cd ~/s
printf 'terraform {\n  backend "s3" {}\n}\n' > main.tf
tofu init -backend-config=bucket="$RUNNER_BUCKET" -backend-config=key=state/cluster.tfstate \
  -backend-config=region="$AWS_REGION" -backend-config=use_lockfile=true
tofu output -raw kubeconfig > ~/kubeconfig
tofu output -raw talosconfig > ~/talosconfig
export KUBECONFIG=~/kubeconfig TALOSCONFIG=~/talosconfig
```

## Limits

* An existing cluster can't switch to `private_api`. Its load balancer would
  be replaced, and that load balancer's DNS name is the endpoint in every
  machine config. Build a new cluster in a network from
  [`modules/network`](../network), passed as `network`.
* One runner serves one VPC. A cluster in another VPC needs its own runner,
  or routing between the two VPCs.
* The image installs `tofu`, `talosctl` and `kubectl` at pinned versions,
  checked against SHA-256 sums in the Dockerfile. Keep `talosctl` close to
  the clusters' Talos version.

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
| [aws_cloudwatch_log_group.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_log_group) | resource |
| [aws_ecr_lifecycle_policy.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/ecr_lifecycle_policy) | resource |
| [aws_ecr_repository.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/ecr_repository) | resource |
| [aws_ecs_cluster.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/ecs_cluster) | resource |
| [aws_ecs_task_definition.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/ecs_task_definition) | resource |
| [aws_iam_role.execution](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role.task](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role_policy.execution](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy.task](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy_attachment.task](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy_attachment) | resource |
| [aws_s3_bucket.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket) | resource |
| [aws_s3_bucket_lifecycle_configuration.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_lifecycle_configuration) | resource |
| [aws_s3_bucket_ownership_controls.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_ownership_controls) | resource |
| [aws_s3_bucket_policy.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_policy) | resource |
| [aws_s3_bucket_public_access_block.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_public_access_block) | resource |
| [aws_s3_bucket_server_side_encryption_configuration.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_server_side_encryption_configuration) | resource |
| [aws_s3_bucket_versioning.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_versioning) | resource |
| [aws_security_group.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/security_group) | resource |
| [aws_vpc_security_group_egress_rule.all](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_egress_rule) | resource |
| [aws_caller_identity.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/caller_identity) | data source |
| [aws_iam_policy_document.bucket](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.ecs_tasks](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.execution](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.task](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_partition.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/partition) | data source |
| [aws_region.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/region) | data source |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| architecture | CPU architecture tasks run on, X86\_64 or ARM64. The image must be built for it: --platform linux/amd64 or linux/arm64. | `string` | `"X86_64"` | no |
| cpu | Task CPU units. 1024 is one vCPU. | `number` | `1024` | no |
| image\_tag | Tag of the runner image in the repository this module creates. Tags are immutable: push a rebuilt image under a new tag and change this to roll the task definition onto it. | `string` | `"1"` | no |
| log\_retention\_days | How long CloudWatch keeps runner logs, which hold every plan and apply: the record of who changed what. | `number` | `365` | no |
| memory | Task memory in MiB. Provider plugins are large: the AWS provider alone can use more than 1 GiB during a plan. | `number` | `4096` | no |
| name | Name for the runner's resources. One runner serves one VPC, so name it after the cluster, for example `<project_name>-runner`. | `string` | n/a | yes |
| run\_retention\_days | How long uploaded source bundles and saved plans are kept under runs/ in the bucket. State, under state/, is never expired. | `number` | `30` | no |
| subnet\_ids | Subnets tasks launch into. They need a route to the internet and tasks take a public address, because the cluster's VPC has no NAT gateway: the image comes from ECR, providers from the registry, and the cluster from AWS APIs. Nothing reaches a task inbound. | `list(string)` | n/a | yes |
| tags | Tags applied to every resource this module creates. | `map(string)` | `{}` | no |
| task\_role\_policy\_arns | Managed policies for the role OpenTofu runs as: what the configurations it applies may do in AWS. Building a cluster creates VPCs, IAM roles and instances, so in practice this is arn:aws:iam::aws:policy/AdministratorAccess or something close to it. Whoever can start a task, or push an image, holds this role; see the README. | `list(string)` | n/a | yes |
| vpc\_id | VPC the runner's tasks run in: the cluster's own, created first with modules/network. | `string` | n/a | yes |

## Outputs

| Name | Description |
|------|-------------|
| bucket | The runner's bucket. Point the s3 backend of every configuration the runner applies at it, under the state/ prefix. |
| cluster\_name | ECS cluster tasks run in. |
| execution\_role\_arn | Role ECS pulls the image and writes logs with. |
| image | The image reference the task definition runs. Build and push the image under exactly this name. |
| log\_group\_name | CloudWatch log group holding every run's output. |
| repository\_url | ECR repository the runner image is pushed to, as `<repository_url>:<image_tag>`. |
| runner\_env | Settings for scripts/remote.sh: `terraform output -raw runner_env > .runner.env` in the directory you run it from. Nothing in it is secret. |
| security\_group\_id | The tasks' security group, which has no inbound rules. |
| task\_definition\_family | Task definition family. run-task with the family picks its latest revision. |
| task\_role\_arn | Role OpenTofu runs as. |
<!-- END_TF_DOCS -->
