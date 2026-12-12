# modules/gcp/agent-identity

A Google Cloud identity for the coding agents on the dev workspace, with no
key anywhere.

```
tbot (root, on the VM) --GCP join--> Teleport: bot devbox-agent
Teleport --JWT-SVID, sub spiffe://<cluster>/devbox/agent--> /run/devbox-agent/creds/jwt_svid (agent only)
gcloud / SDK as agent --JWT--> Google STS (this pool trusts Teleport's issuer)
                      --federated token--> IAM Credentials: act as devbox-agent@
```

## What it builds

- A workload identity pool and OIDC provider, both `teleport`. The provider
  trusts `https://<cluster>/workload-identity`, Teleport's issuer, whose
  discovery document and keys the proxy serves publicly. It maps `sub`, the
  SPIFFE ID, to `google.subject`, and accepts only IDs in the cluster's trust
  domain.
- The service account `devbox-agent@`, which exactly one principal may
  impersonate: the agent's SPIFFE ID.
- A credential configuration (output `credential_config`), which the
  workspace writes to `/etc/devbox/agent-gcp-credentials.json` and points
  gcloud and the SDKs at. It isn't secret.
- Secret Manager secrets only the agent can read (`var.secrets`; by default
  `agent-anthropic-api-key`, `agent-claude-oauth-token` and `agent-github-app-key`). Terraform creates
  the containers and the grant.
  You add each value with `gcloud secrets versions add`, so values never touch
  state.
- STS, IAM, IAM Credentials and Secret Manager enabled on the project.

The Teleport half lives in `modules/gcp/workspace`: the bot, its role, the
workload identity and the bot's GCP join token
(`tofu output -raw workspace_teleport_agent_resources | tctl create -f`), and
tbot on the VM.

## Granting access

The service account has no access of its own. Grant it what agents may do,
against `service_account_member`. Google's audit logs name the service
account, and the token exchange names the SPIFFE ID.

## Revoking it

Any one of these is enough:

- `tctl rm bot/devbox-agent`, or remove the join token: no new JWTs.
- Remove the `roles/iam.workloadIdentityUser` grant, or disable the
  provider: Google refuses the exchange.
- Disable the service account.

Tokens already issued last up to an hour.

A deleted pool or provider blocks its ID for 30 days.
