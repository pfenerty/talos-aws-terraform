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
scripts/devbox bootstrap # once per data disk: dotfiles, Claude Code, Rex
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

## Your tools: `devbox bootstrap`

The boot script sets up the machine. Your own tools come from your dotfiles,
applied once per data disk with `devbox bootstrap`. It forwards your Mac's
ssh-agent through Teleport, so chezmoi can clone the private dotfiles repo
with your GitHub key, and nothing secret is left on the box. The dotfiles
install Claude Code and a per-user Rex server into `~/.local`, on the data
disk. Rex's lingering flag lives on the boot disk, so the boot script turns it
on again (`loginctl enable-linger dev`) on every VM.

Running it again later runs `chezmoi update`. It needs your GitHub key in the
local agent: `ssh-add --apple-use-keychain ~/.ssh/id_ed25519`.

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

Busy means any of: a Teleport session (a `teleport exec` process), a `claude`
process that used CPU since the last 5-minute check, a 5-minute load average
above 0.3, or a fresh keepalive file. `who` isn't used: Teleport doesn't record
sessions in utmp. Logs: `journalctl -t devbox-idle`.

## Cost (approximate)

At rest: the 200 GB data disk (~$12/month) and its snapshots. Running: the
spot VM plus an ephemeral IPv4 address, roughly $0.10–0.15/h. About $25/month
for ~90 hours.

## Changing it

A change to the template creates a new one. A running VM keeps its old
template until the next `devbox up` replaces it: `devbox down && devbox up`
picks up a change now.
