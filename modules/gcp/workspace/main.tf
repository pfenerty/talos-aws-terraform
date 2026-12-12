# The cloud dev workspace: a spot Arm VM that exists only while it's used, and
# a persistent disk that holds everything worth keeping.
#
# Terraform owns the long-lived pieces: the network, the service account, the
# data disk and its snapshot schedule, and an instance template. The VM itself
# is created from the template by scripts/devbox and deleted again by it. The
# VM powers itself off when idle, and the next `devbox up` replaces it with a
# fresh one, so nothing outside the data disk survives from one day to the
# next.
#
# Nothing reaches the VM from the internet. It dials out to Teleport, which is
# how people reach it, and SSH is open only to IAP for break-glass.

locals {
  zone        = var.zone != null ? var.zone : "${var.region}-a"
  network_tag = var.name

  # Google's documented range for IAP TCP forwarding.
  iap_range = "35.235.240.0/20"
}

resource "google_compute_network" "this" {
  project                 = var.project_id
  name                    = var.name
  auto_create_subnetworks = false
}

resource "google_compute_subnetwork" "this" {
  project                  = var.project_id
  name                     = var.name
  region                   = var.region
  network                  = google_compute_network.this.id
  ip_cidr_range            = var.subnet_cidr
  private_ip_google_access = true
}

# The only ingress rule. Teleport sessions arrive over the VM's own outbound
# tunnel to the proxy, so they need no rule at all.
resource "google_compute_firewall" "iap_ssh" {
  project       = var.project_id
  name          = "${var.name}-iap-ssh"
  network       = google_compute_network.this.id
  description   = "Break-glass SSH through Identity-Aware Proxy only"
  direction     = "INGRESS"
  source_ranges = [local.iap_range]
  target_tags   = [local.network_tag]

  allow {
    protocol = "tcp"
    ports    = ["22"]
  }
}

resource "google_compute_instance_template" "this" {
  project      = var.project_id
  name_prefix  = "${var.name}-"
  machine_type = var.machine_type
  tags         = [local.network_tag]
  labels       = merge(var.labels, { devbox-template = var.name })

  disk {
    boot         = true
    auto_delete  = true
    source_image = var.image
    disk_type    = "hyperdisk-balanced"
    disk_size_gb = var.boot_disk_size
    labels       = var.labels
  }

  # The data disk, attached read-write by name. A template that does this can
  # only create one VM at a time, which is the point.
  disk {
    boot        = false
    auto_delete = false
    source      = google_compute_disk.data.name
    device_name = "data"
    mode        = "READ_WRITE"
  }

  network_interface {
    subnetwork = google_compute_subnetwork.this.id

    # An ephemeral public address, for egress only: there's no NAT gateway,
    # and no firewall rule admits anything but IAP.
    access_config {}
  }

  scheduling {
    provisioning_model          = var.spot ? "SPOT" : "STANDARD"
    preemptible                 = var.spot
    automatic_restart           = false
    on_host_maintenance         = "TERMINATE"
    instance_termination_action = var.spot ? "STOP" : null
  }

  service_account {
    email  = google_service_account.this.email
    scopes = ["cloud-platform"]
  }

  shielded_instance_config {
    enable_secure_boot          = true
    enable_vtpm                 = true
    enable_integrity_monitoring = true
  }

  metadata = {
    enable-oslogin         = "TRUE"
    block-project-ssh-keys = "TRUE"
    startup-script = templatefile("${path.module}/startup.sh.tftpl", {
      teleport_major_version = split(".", var.teleport_version)[0]
      teleport_version       = var.teleport_version
      idle_minutes           = var.idle_minutes
      max_uptime_hours       = var.max_uptime_hours
      teleport_config = templatefile("${path.module}/teleport.yaml.tftpl", {
        node_name  = var.name
        proxy_addr = var.teleport_proxy_addr
        token_name = local.join_token_name
      })
      project_id                  = var.project_id
      agent_gcp_credential_config = var.agent_identity.credential_config
      claude_auth                 = var.agent_claude_auth
      anthropic_api_key_secret    = coalesce(var.agent_identity.anthropic_api_key_secret, "-")
      claude_oauth_token_secret   = coalesce(var.agent_identity.claude_oauth_token_secret, "-")
      github_app_client_id        = try(var.agent_github_app.client_id, "")
      github_default_owner        = try(var.agent_github_app.default_owner, "")
      github_app_key_secret       = coalesce(var.agent_identity.github_app_key_secret, "-")
      tbot_config = templatefile("${path.module}/tbot.yaml.tftpl", {
        proxy_addr        = var.teleport_proxy_addr
        token_name        = local.agent_token_name
        workload_identity = local.agent_name
        jwt_audience      = var.agent_identity.jwt_audience
        jwt_dir           = dirname(var.agent_identity.jwt_path)
      })
    })
  }

  # A new template replaces the old one; the next VM scripts/devbox creates
  # uses it. A running VM is never touched.
  lifecycle {
    create_before_destroy = true

    precondition {
      condition     = var.agent_github_app == null || var.agent_identity.github_app_key_secret != null
      error_message = "agent_github_app needs agent_identity.github_app_key_secret (agent-github-app-key in agent-identity's secrets)."
    }
  }
}
