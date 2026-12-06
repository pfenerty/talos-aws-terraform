# modules / gcp / teleport

A self-hosted Teleport cluster, Community Edition, on one Compute Engine VM:
the auth service and the proxy together, behind a static IP, on port 443
only. It's the Google Cloud counterpart of [`modules/teleport`](../../teleport)
(AWS), and the front door to everything else in the lab.

## What it builds

| Piece | Why |
|-------|-----|
| A VPC network with one subnet | Isolation. Nothing peers with it: agents and users reach the proxy over the internet |
| Firewall rules: 443 from `allowed_cidrs`, 22 from the IAP range only | Everything Teleport does goes over 443. SSH exists only for host administration, through IAP |
| A Debian 12 VM (`e2-small`), Shielded VM, OS Login | Teleport from its signed apt repository, pinned to `teleport_version` |
| A static external IP | A stable address across VM replacement |
| Firestore (the project's `(default)` database, Native mode) | Cluster state and the audit log, as two collections. Point-in-time recovery on |
| A Cloud Storage bucket for session recordings | Versioned, uniform access, public access prevention enforced |
| A service account | Firestore (project-level: document access and index creation) and this bucket only. No key file: credentials come from the metadata server |

## The VM is disposable

Nothing on the VM needs to survive it: state is in Firestore and Cloud Storage.
A change to the config or to `teleport_version` changes the startup script,
which replaces the VM rather than editing it in place. A replacement costs
about a minute of downtime. Users' certificates stay valid and agents
reconnect by themselves.

The boot image is read once and then ignored, so a Debian point release
doesn't replace the server on the next unrelated apply. Pick one up
deliberately:

```sh
tofu apply -replace='module.teleport.google_compute_instance.this'
```

## One project, one Firestore database

Teleport's Firestore backend uses the project's `(default)` database. Give
Teleport a project that doesn't already use Firestore for something else.
Firestore IAM is project-wide, so the service account's document access
covers that whole database.

## TLS

The proxy gets its certificate from Let's Encrypt with TLS-ALPN-01, on 443:

* `domain` must resolve to the static IP before the first login. Create A
  records for `domain` and `*.domain` (application access) pointing at the
  `public_ip` output. On Cloudflare they must be **DNS only**: Cloudflare's
  proxy would end TLS itself, which breaks both the challenge and Teleport's
  ALPN routing.
* `allowed_cidrs` has to admit Let's Encrypt, which validates from addresses
  it doesn't publish.

## First login

No Teleport user exists after the apply. Create the first one on the host:

```sh
gcloud compute ssh teleport --zone <zone> --tunnel-through-iap
sudo tctl users add admin --roles=editor,access --logins=<your-login>
```

`tctl` prints a one-time link to set a password and register a second factor
(WebAuthn or TOTP: second factors are mandatory). After that, `tctl` works
from your own machine once `tsh login --proxy=<domain>` succeeds.

IAP SSH needs `roles/iap.tunnelResourceAccessor` and
`roles/compute.osAdminLogin` (project owners have both).

## Versions

Agents may be one major version behind the auth service, never ahead.
Upgrade the server first, then the agents, one major at a time.

## Destroying it

The Firestore database has delete protection, and the bucket refuses to be
destroyed while it holds recordings. Together they are the cluster's identity
and audit trail. Set `deletion_protection = false` and apply before
`tofu destroy`. A deleted `(default)` Firestore database can't be recreated
in the same project for a few minutes.
