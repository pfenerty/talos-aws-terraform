# modules / teleport

A self-hosted Teleport cluster, Community Edition, on one EC2 instance: the
auth service and the proxy together, behind an Elastic IP, on port 443 only.
Clusters built by this repository join it with `teleport.enabled`, and their
Kubernetes APIs are then reached through it.

It is standalone, not part of `modules/talos-cluster`: one Teleport server
serves every cluster and has to outlive all of them. The live lab calls it from
the repository root ([`main.tf`](../../main.tf)).
[`examples/teleport`](../../examples/teleport) is a minimal call with its own
provider configuration and state.

## What it builds

| Piece | Why |
|-------|-----|
| A VPC with one public subnet | Isolation. Nothing peers with it: agents and users both reach the proxy over the internet |
| An Amazon Linux 2023 instance | Teleport from its GPG-signed package repository, pinned to `teleport_version` |
| An Elastic IP, and optionally Route 53 records for `domain` and `*.domain` | A stable address across instance replacement. The wildcard is for application access |
| A DynamoDB table for cluster state | Certificate authorities, users, roles, join tokens. Streams on, TTL on `Expires`, point-in-time recovery |
| A DynamoDB table for the audit log | With the `timesearchV2` index the web UI queries |
| An S3 bucket for session recordings | Versioned, as Teleport requires, encrypted, private, TLS-only |
| An IAM role | Teleport's documented permissions on those three resources only, plus SSM Session Manager |

## The instance is disposable

Nothing on the instance needs to survive it. Cluster state, the audit log and
recordings all live in DynamoDB and S3. That is what lets every change to the
configuration or `teleport_version` replace the instance
(`user_data_replace_on_change`) instead of editing a running machine that
cloud-init will never touch again. A replacement costs about a minute of
downtime: users' certificates stay valid, and agents reconnect by themselves.

It is also why this is one instance rather than a highly available pair.
Teleport's ACME support must not run in an HA deployment, and HA would mean an
NLB, certificates from somewhere other than ACME, and a second auth service,
for a component whose outage blocks new logins but does not stop a cluster.

The AMI is read from the Amazon Linux SSM parameter once and then ignored, so
an Amazon Linux release does not replace the server on the next unrelated
apply. Pick one up deliberately:

```sh
terraform apply -replace='module.teleport.aws_instance.this'
```

## TLS

The proxy gets its certificate from Let's Encrypt with the TLS-ALPN-01
challenge, which runs on 443, the port it serves on. Two consequences:

* `domain` must resolve to the Elastic IP before the first login. With
  `route53_zone_id` the module creates the records. Without it, create an A
  record for `domain`, and for `*.domain` if you will use application access,
  pointing at the `public_ip` output.
* `allowed_cidrs` has to admit Let's Encrypt, which validates from addresses
  it does not publish. Narrowing it below the internet breaks renewal.

## Single port

`proxy_listener_mode: multiplex` routes everything over 443 by TLS ALPN: the
web UI, `tsh`, Kubernetes, and agents' reverse tunnels. Nothing listens on 22:
the Teleport SSH service is off on the server itself, and the host is
administered through SSM Session Manager.

## First login

No Teleport user exists after the apply. Create the first one on the host:

```sh
aws ssm start-session --target "$(terraform output -raw instance_id)"
sudo tctl users add admin --roles=editor,access
```

`tctl` prints a one-time link to set a password and register a second factor
(WebAuthn or TOTP: second factors are mandatory). After that, `tctl` works from
your own machine once `tsh login --proxy=<domain>` has succeeded, and the host
shell is only needed to recover from losing every admin.

## Joining a cluster

Pass `proxy_addr` to the cluster's `teleport.proxy_addr`. The cluster's
`teleport.cluster_name` defaults to the proxy's host, which is this cluster's
name. Then create the join token the cluster module outputs:

```sh
terraform output -raw teleport_provision_token | tctl create -f
```

The token uses the Kubernetes OIDC join method, and the auth service checks
each join by fetching the cluster's OIDC discovery documents from S3. That is
covered by the server's allow-all egress.

Which cluster users can do what is set by Teleport roles, not here. A role's
`kubernetes_groups` and `kubernetes_users` are what the agent impersonates. A
role that maps to `system:masters` is the admin kubeconfig again.

## Versions

`teleport_version` must stay at or above the agent chart version in the Flux
repository. An agent may be one major version behind the auth service, never
ahead of it. Upgrade the server first, then the agents. A major-version upgrade
of the server should go one major at a time.

## Destroying it

The tables have deletion protection and the bucket refuses to be destroyed
while it holds recordings, because together they are the cluster's identity
and its audit trail. Set `deletion_protection = false` and apply before
`terraform destroy`.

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
| [aws_dynamodb_table.backend](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/dynamodb_table) | resource |
| [aws_dynamodb_table.events](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/dynamodb_table) | resource |
| [aws_eip.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/eip) | resource |
| [aws_eip_association.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/eip_association) | resource |
| [aws_iam_instance_profile.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_instance_profile) | resource |
| [aws_iam_role.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role_policy.storage](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy_attachment.ssm](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy_attachment) | resource |
| [aws_instance.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/instance) | resource |
| [aws_internet_gateway.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/internet_gateway) | resource |
| [aws_route.internet_gateway](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/route) | resource |
| [aws_route53_record.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/route53_record) | resource |
| [aws_s3_bucket.sessions](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket) | resource |
| [aws_s3_bucket_lifecycle_configuration.sessions](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_lifecycle_configuration) | resource |
| [aws_s3_bucket_ownership_controls.sessions](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_ownership_controls) | resource |
| [aws_s3_bucket_policy.sessions](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_policy) | resource |
| [aws_s3_bucket_public_access_block.sessions](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_public_access_block) | resource |
| [aws_s3_bucket_server_side_encryption_configuration.sessions](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_server_side_encryption_configuration) | resource |
| [aws_s3_bucket_versioning.sessions](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_versioning) | resource |
| [aws_security_group.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/security_group) | resource |
| [aws_subnet.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/subnet) | resource |
| [aws_vpc.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc) | resource |
| [aws_vpc_security_group_egress_rule.all](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_egress_rule) | resource |
| [aws_vpc_security_group_ingress_rule.https](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_ingress_rule) | resource |
| [aws_availability_zones.available](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/availability_zones) | data source |
| [aws_caller_identity.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/caller_identity) | data source |
| [aws_iam_policy_document.assume](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.sessions_bucket](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.storage](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_partition.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/partition) | data source |
| [aws_region.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/region) | data source |
| [aws_ssm_parameter.ami](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/ssm_parameter) | data source |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| acme\_email | Contact address for the Let's Encrypt account Teleport obtains its TLS certificate with. | `string` | n/a | yes |
| allowed\_cidrs | CIDRs allowed to reach the proxy on port 443. Every cluster's agent dials in from its nodes' public addresses, and every user's tsh connects from wherever they are, so the default is the internet. Narrowing it also blocks Let's Encrypt's TLS-ALPN-01 validation, and with it certificate renewal. | `list(string)` | <pre>[<br/>  "0.0.0.0/0"<br/>]</pre> | no |
| architecture | CPU architecture of instance\_type: amd64 or arm64. | `string` | `"amd64"` | no |
| availability\_zone | Availability Zone for the server. Defaults to the region's first available zone; pin it so a new zone appearing cannot move the subnet. | `string` | `null` | no |
| deletion\_protection | Protect the DynamoDB tables from deletion and keep the session recording bucket from being destroyed while it holds objects. They hold the cluster's certificate authorities, users and audit trail. Set to false, and apply, before destroying the module. | `bool` | `true` | no |
| domain | The Teleport proxy's public DNS name, for example `teleport.example.com`. It is also the Teleport cluster's name, which can never change once the cluster has started: it is baked into every certificate the cluster issues. A cluster's `teleport.proxy_addr` is this name on port 443. | `string` | n/a | yes |
| instance\_type | Instance type. Teleport wants 2 GiB of memory for a small cluster. Must match architecture. | `string` | `"t3.small"` | no |
| name | Prefix for every AWS resource this module creates. Renaming it replaces them all, the DynamoDB tables and the session recording bucket included. | `string` | `"teleport"` | no |
| retention\_period | How long Teleport keeps audit events in DynamoDB, as a duration such as `365d`. Session recordings in S3 are not expired by this. | `string` | `"365d"` | no |
| root\_volume\_size | Root volume size in GiB. Nothing durable is kept on it. | `number` | `20` | no |
| route53\_zone\_id | Route 53 hosted zone to create `domain` and `*.domain` in, pointing at the server's Elastic IP. Leave null to create the records elsewhere, from the public\_ip output. Teleport cannot get a certificate until `domain` resolves to the server. | `string` | `null` | no |
| tags | Tags applied to every resource this module creates. | `map(string)` | `{}` | no |
| teleport\_version | Teleport version to install, from Teleport's signed package repository. Keep it at or above the agent chart version in the Flux repository: an agent may be one major version behind the auth service, never ahead. Changing it replaces the instance, which keeps every piece of cluster state, because that lives in DynamoDB and S3. | `string` | `"18.11.15"` | no |
| vpc\_cidr | CIDR of the server's own VPC. Nothing peers with it: clusters reach the proxy over the internet, the same way users do, so it only has to be valid. | `string` | `"10.250.0.0/24"` | no |

## Outputs

| Name | Description |
|------|-------------|
| backend\_table | DynamoDB table holding cluster state: certificate authorities, users, roles and join tokens. |
| cluster\_name | The Teleport cluster's name. A cluster's `teleport.cluster_name` defaults to the proxy's host, which is this. |
| events\_table | DynamoDB table holding the audit log. |
| instance\_id | The server's instance ID, for `aws ssm start-session --target`. |
| proxy\_addr | The proxy's address as agents and tsh take it. Pass it to a cluster's `teleport.proxy_addr`. |
| public\_ip | The server's Elastic IP. `domain`, and `*.domain` for application access, must resolve to it: Teleport cannot obtain its certificate until they do. |
| role\_arn | ARN of the instance's IAM role. |
| security\_group\_id | The server's security group. |
| sessions\_bucket | S3 bucket holding session recordings. |
<!-- END_TF_DOCS -->
