# modules / gcp / workspace

The cloud dev workspace: a spot Arm VM that exists only while it's used,
reached only through Teleport ([`modules/gcp/teleport`](../teleport)), with a
persistent data disk for everything worth keeping.

## How it's used

```sh
scripts/devbox up        # create the VM (about 70 s until Teleport sessions work)
scripts/devbox ssh       # tsh ssh dev@devbox
scripts/devbox down      # delete it now; the data disk stays
scripts/devbox status
scripts/devbox snapshot  # on-demand snapshot of the data disk
scripts/devbox tailnet   # the Rex server's tailnet status, or its sign-in link
```

Run these inside the repo's Flox env (`flox activate`), which provides `tsh`.

The VM powers itself off after `idle_minutes` (default 30) of idleness, and
the next `devbox up` replaces it with a fresh VM from the current template.
A spot preemption does the same. To hold it up through a long unattended job,
`touch ~/.devbox-keepalive` (honoured for 4 hours). A hard cap of
`max_uptime_hours` (default 12) catches a forgotten keepalive.

## What it builds

| Piece | Why |
|-------|-----|
| A VPC network and subnet | Isolation. Nothing peers with it |
| One firewall rule: SSH from the IAP range | Break-glass only. Teleport sessions ride the VM's outbound tunnel and need no rule |
| An instance template: `c4a-standard-8` (8 Axion Arm vCPUs, 32 GB), Spot, Ubuntu 24.04 arm64, Shielded VM, OS Login | What `devbox up` creates the VM from. The VM itself is not in Terraform state |
| A 200 GB Hyperdisk Balanced data disk, daily snapshots kept 7 days | `/home`, Docker's data root, the Teleport node identity. `prevent_destroy` |
| A service account | The identity the Teleport GCP join token admits. Logging and monitoring only |

## What persists

| Persists (data disk) | Rebuilt with every VM |
|---|---|
| `/home` (repos, `~/.claude`, gh/git config, dotfiles) | The OS, apt packages |
| Docker images, volumes, build cache (`/data/docker`) | `/nix`: Flox packages re-download, about a minute on Google's network |
| The Teleport node's identity (`/data/teleport`) | Anything outside `/home` you changed by hand |

`/nix` can't persist: Flox's installer refuses an existing store, and its
cleanup then empties `/nix`. A baked workspace image can pre-load packages
instead.

## Boot

Every VM runs [`startup.sh.tftpl`](startup.sh.tftpl) on boot. It formats the
data disk only if it's blank, mounts it, creates the `dev` user (UID 2000,
`docker` and passwordless `sudo`), then starts the Teleport node and the idle
timer *before* installing Docker and Flox. If a later step fails, the VM is
still reachable and still powers itself off. Docker is rootful with
`br_netfilter` loaded, which Talos-in-Docker dev clusters need.

## Claude Code and Rex

The boot script installs both for `dev`, into `~/.local` on the data disk: so
once per data disk, and skipped on every boot after. Claude Code updates
itself. Rex is the per-user install (`--user`), and `rex server install` sets
up its service. Rex's lingering flag, which starts that service at boot, lives
on the boot disk, so the script turns it on again (`loginctl enable-linger
dev`) on every VM.

They're last in the boot script, so a failed download can't stop the Teleport
node or the idle timer. The first boot on a new data disk takes a couple of
minutes longer while they install.

## Rex from iPhone and Mac

dev's Rex server also joins your tailnet with Rex's built-in Tailscale, as the
device `devbox`, so Rex for iOS (which can't run `tsh`) reaches it. The Mac can
use either address: `ssh://devbox` through Teleport, or the tailnet. Both reach
the same server and the same sessions. Rex only lets in the Tailscale user who
owns the device.

The server runs all the time, rather than only when a connection arrives, so
the tailnet device is online as soon as the VM boots. Its tailnet login is
under `~dev`, on the data disk, but Rex keys its state by machine ID, and each
VM has a new one: a new VM would start over with no login. Since only one VM
uses the disk at a time, the server drops the previous machine's claim
(`machine-owner`) each time it starts and takes the state over, the
documented way to reclaim it. So you sign in once per data disk:
`scripts/devbox tailnet` shows the link.

Sessions over Tailscale don't pass through Teleport, so they aren't in
Teleport's session recordings. A connected Rex app alone doesn't keep the box
up; a program running in one of its panes does.

## From your Mac

The Mac side, once:

- **SSH through Teleport.** `~/.ssh/config` includes a `tsh config` block
  (`Include teleport.config`) with a `Host devbox` entry: `User dev`,
  `ForwardAgent yes`, and `tsh proxy ssh` as the proxy command. Plain `ssh
  devbox`, Zed and Rex's `ssh://devbox` all go through it, and need a current
  `tsh login --proxy=teleport.pfenerty.dev`.
- **Rex.** `rex hosts add devbox ssh://devbox`; the tailnet address
  (`https://devbox.<tailnet>.ts.net`) can sit on the same host. `rex -S devbox`
  then runs commands there, e.g. `rex -S devbox run claude`.
- **Zed.** Connect to server, `devbox`. Zed uses the same SSH config, and
  keeps its server in `~dev/.zed_server`.
- **Ports.** `rex -S devbox forward new -L 10350:localhost:10350` for Tilt's UI
  (add `-L` per frontend port), or `ssh -L 10350:localhost:10350 devbox`.

### Your GitHub key: push and signed commits

`dev_git` sets dev's git identity and has it sign every commit and tag with
your GitHub SSH key (`gpg.format = ssh`). The private key stays on the Mac;
git on the box reaches it through a forwarded agent, and GitHub's host keys
come from its API at boot. Without the key in the agent, `git commit` fails
rather than making an unsigned commit.

1. Load the key into the Mac's agent: `ssh-add ~/.ssh/id_ed25519`. To keep it
   across logins, add `AddKeysToAgent yes` (and `UseKeychain yes` if the key
   has a passphrase) under `Host *` in `~/.ssh/config`.
2. Register the same public key on GitHub as a **signing** key, so GitHub
   shows the commits as Verified:
   `gh auth refresh -s admin:ssh_signing_key`, then
   `gh ssh-key add ~/.ssh/id_ed25519.pub --type signing --title "GLaDOS signing"`.
3. Forward the agent when you push or commit on the box:
   - In Rex: `rex -S devbox forward ssh-agent` (runs until you stop it; every
     terminal in the session uses it). Rex doesn't forward it otherwise.
   - Over SSH: `devbox ssh -A`, or plain `ssh devbox` (`ForwardAgent yes`).

The agent user gets none of this: the forwarded sockets sit in dev-only
directories (`/run/user/2000` for Rex, `/tmp/teleport-*` for SSH, both 0700),
so agent can't reach your key.

## Agents run as `agent`, not `dev`

Coding agents get their own Linux user, so they can't read or use anything
you log in to on the box: gh, gcloud, claude, tsh, the forwarded ssh-agent.

| | `dev` (you) | `agent` |
|---|---|---|
| UID | 2000 | 2001 |
| sudo | yes | no |
| Docker | yes (rootful, privileged) | no |
| The other's home | `sudo` | no (`/home/*` are 0750) |
| GCE metadata server (the VM's Google identity) | yes | no: refused by a firewall rule for UID 2001 |
| Teleport node identity (`/data/teleport`) | `sudo` | no (root only) |
| dev's Rex server | yes | no (its socket is dev's alone) |

Start an agent session from a Rex pane, or any dev shell:

```sh
devbox-agent claude        # Claude Code as agent, in /home/agent
devbox-agent               # a login shell as agent
```

`devbox-agent` is `sudo -u agent` with a fresh environment: nothing of yours
carries over but the terminal settings. agent's home is on the data disk, and
the boot script installs Claude Code for it there.

The metadata block matters: that token is the VM's own identity, the one
Teleport trusts to join the node. It's a systemd unit
(`devbox-agent-firewall`), ordered before agent's user services, so it's in
place on every boot.

### agent's own identities

| Service | agent is | How |
|---|---|---|
| Teleport | bot `devbox-agent` | tbot (root) joins with the VM's GCP identity. Its role can only fetch its workload identity: no logins, nodes or clusters |
| Google Cloud | `devbox-agent@` | tbot keeps a JWT-SVID (`spiffe://teleport.pfenerty.dev/devbox/agent`) in `/run/devbox-agent/creds`, readable by agent alone. gcloud exchanges it through workload identity federation (`modules/gcp/agent-identity`) |
| GitHub | not yet | a GitHub App (lab-m1i) |
| Anthropic | you (default), or the Console's `agents` workspace | See below |

As agent, gcloud and the Google SDKs pick the identity up from
`/etc/profile.d/devbox-agent-gcp.sh`. Nothing long-lived is on the box: the
JWT lasts an hour, and tbot renews it. tbot's own identity, in
`/var/lib/devbox-agent-tbot`, is root's alone.

### Claude Code for agent

`agent_claude_auth` picks how agent's Claude Code authenticates. Either way
the credential is in Secret Manager, readable only as `devbox-agent@`
(`devbox-agent-secret NAME`), and never in your home or Terraform state.

| `agent_claude_auth` | Credential | Usage |
|---|---|---|
| `subscription` (default) | A `claude setup-token` token, in `agent-claude-oauth-token`. agent's login shells export it as `CLAUDE_CODE_OAUTH_TOKEN`, cached for an hour in `/run/user/2001` | Counts against your plan's limits, and is yours at Anthropic |
| `api_key` | The Console `agents` workspace's API key, in `agent-anthropic-api-key`, through Claude Code's `apiKeyHelper` | Billed and logged in that workspace, apart from you; needs API credits |

Add or rotate a value from your own terminal:

```sh
claude setup-token        # on the Mac; copy the token it prints
pbpaste | gcloud secrets versions add agent-claude-oauth-token --project pfenerty-cloudlab --data-file=-
pbpaste | gcloud secrets versions add agent-anthropic-api-key --project pfenerty-cloudlab --data-file=-
```

A new subscription token reaches new agent shells within an hour (or at once
on a new VM). A new API key reaches Claude Code within 5 minutes.

After changing the Teleport half, apply it with
`tofu output -raw workspace_teleport_agent_resources | tctl create -f`.

### GitHub for agent

Teleport's GitHub integration needs GitHub Enterprise Cloud, so agents use a
GitHub App of their own instead (`agent_github_app`). The app reaches only the
repos it's installed on. agent gets 1-hour tokens, never the app's key:

- The app's private key is in Secret Manager (`agent-github-app-key`),
  readable only as the VM's own service account (`devbox@`). On the VM that
  means root: agent is firewalled off the metadata server.
- Root's `devbox-github-mint OWNER` signs a 9-minute app JWT with the key
  and trades it for an installation token for OWNER's installation. agent
  may run that one command through sudo (`/etc/sudoers.d/80-devbox-agent-github`)
  and nothing else.
- agent's `devbox-github-token [OWNER]` calls it and caches each token for
  50 minutes in `/run/user/2001`.
- agent's git uses it through a credential helper, picking the installation
  by the repo's owner. `git@github.com:` remotes are rewritten to HTTPS.
- agent's `gh` is a wrapper that does the same for the checkout's `origin`,
  or `default_owner` outside one. Commands that name another owner's repo
  (`gh -R other/repo`) get the wrong installation's token.

dev's own `gh` and forwarded ssh-agent are unaffected.

Set it up once:

1. Create a GitHub App under your account (Settings, Developer settings,
   GitHub Apps). No webhook. Repository permissions: Contents read and
   write, Pull requests read and write, Metadata read. Add Workflows read
   and write if agents may change `.github/workflows`.
2. Install it on the repos agents may touch, under each owner (your account,
   `tektonic-ci`).
3. Generate a private key and store it:
   `gcloud secrets versions add agent-github-app-key --project pfenerty-cloudlab --data-file=PATH.pem`,
   then delete the downloaded file.
4. Set `agent_github_app = { client_id = "Iv23...", default_owner = "..." }`
   on `module.workspace`, apply, and `devbox down && devbox up`.

agent's commits are authored as the app's bot (`APP-SLUG[bot]`,
`ID+APP-SLUG[bot]@users.noreply.github.com`), looked up at boot with
`devbox-github-mint --identity`.

## Joining Teleport

The node uses the GCP join method. It presents its Google-signed identity
token, and the proxy admits it if the token names this project, this zone and
this service account. Nothing secret is stored on the VM. Create the token once:

```sh
tofu output -raw workspace_teleport_token | tctl create -f
```

The node is labelled `env=dev`, `kind=persistent`. The Teleport `access` role
needs the `dev` login (`tctl users update <you> --set-logins=<you>,dev`).

## Idle detection

Busy means any of: a Teleport session (a `teleport exec` process), a program
other than a shell in the foreground of any terminal (a Rex pane, Teleport or
SSH; a shell at its prompt doesn't count, nor does a Rex app that's merely
attached), a `claude`
process that used CPU since the last 5-minute check, a 5-minute load average
above 0.3, or a fresh keepalive file. `who` isn't used: Teleport doesn't record
sessions in utmp. Logs: `journalctl -t devbox-idle` (each check logs why it was busy, or its idle count).

## Cost (approximate)

At rest: the 200 GB data disk (~$12/month) and its snapshots. Running: the
spot VM plus an ephemeral IPv4 address, roughly $0.10–0.15/h. About $25/month
for ~90 hours.

## Changing it

A change to the template creates a new one. A running VM keeps its old
template until the next `devbox up` replaces it: `devbox down && devbox up`
picks up a change now.
