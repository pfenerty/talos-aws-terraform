# A self-hosted Teleport cluster on one Compute Engine VM: the auth service and
# the proxy together, Community Edition, listening on 443 only.
#
# The VM holds nothing that can't be rebuilt. Cluster state (certificate
# authorities, users, roles, join tokens) and the audit log live in Firestore,
# and session recordings in Cloud Storage. So replacing the VM, which a version
# bump or a config change does, costs a minute of downtime and nothing else.
# That's the reason for the external storage, rather than high availability:
# ACME on the proxy rules out running more than one.
#
# Nothing listens on 22 to the internet. SSH is admitted only from Google's
# IAP range, authorised by IAM through OS Login, which is also how the first
# Teleport user gets created.

locals {
  major_version   = split(".", var.teleport_version)[0]
  zone            = var.zone != null ? var.zone : "${var.region}-a"
  network_tag     = var.name
  cluster_data    = "${var.name}-cluster-data"
  events          = "${var.name}-events"
  sessions_bucket = "${var.project_id}-${var.name}-sessions"

  # Google's documented range for IAP TCP forwarding.
  iap_range = "35.235.240.0/20"
}

resource "google_compute_network" "this" {
  project                 = var.project_id
  name                    = var.name
  auto_create_subnetworks = false
}

resource "google_compute_subnetwork" "this" {
  project       = var.project_id
  name          = var.name
  region        = var.region
  network       = google_compute_network.this.id
  ip_cidr_range = var.subnet_cidr

  # Lets the VM reach Google APIs (Firestore, Cloud Storage) on internal
  # routes. It has a public address too, so this is about latency, not access.
  private_ip_google_access = true
}

# One port for everything. With proxy_listener_mode multiplex the proxy
# routes web, tsh, Kubernetes and agent reverse tunnels on 443 by TLS ALPN,
# and Let's Encrypt validates over the same port with TLS-ALPN-01.
resource "google_compute_firewall" "https" {
  project       = var.project_id
  name          = "${var.name}-https"
  network       = google_compute_network.this.id
  description   = "Teleport proxy: users, agents and ACME validation"
  direction     = "INGRESS"
  source_ranges = var.allowed_cidrs
  target_tags   = [local.network_tag]

  allow {
    protocol = "tcp"
    ports    = ["443"]
  }
}

# Host administration, the equivalent of SSM Session Manager: SSH only through
# IAP, which checks IAM before forwarding, then OS Login checks it again.
resource "google_compute_firewall" "iap_ssh" {
  project       = var.project_id
  name          = "${var.name}-iap-ssh"
  network       = google_compute_network.this.id
  description   = "SSH through Identity-Aware Proxy only"
  direction     = "INGRESS"
  source_ranges = [local.iap_range]
  target_tags   = [local.network_tag]

  allow {
    protocol = "tcp"
    ports    = ["22"]
  }
}

# Separate from the VM so the address survives its replacement: DNS, every
# agent's configuration and every user's tsh profile name it.
resource "google_compute_address" "this" {
  project      = var.project_id
  name         = var.name
  region       = var.region
  address_type = "EXTERNAL"
  network_tier = "PREMIUM"
}

resource "google_compute_instance" "this" {
  project      = var.project_id
  name         = var.name
  zone         = local.zone
  machine_type = var.machine_type
  tags         = [local.network_tag]
  labels       = var.labels

  boot_disk {
    initialize_params {
      image  = var.image
      size   = var.boot_disk_size
      type   = "pd-balanced"
      labels = var.labels
    }
  }

  network_interface {
    subnetwork = google_compute_subnetwork.this.id

    access_config {
      nat_ip       = google_compute_address.this.address
      network_tier = "PREMIUM"
    }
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
  }

  # A change to this script or to the config replaces the VM (the provider
  # forces it for metadata_startup_script), rather than editing a machine in
  # place. State is external, so this is safe. The script also runs on every
  # boot, so it has to be idempotent.
  metadata_startup_script = templatefile("${path.module}/startup.sh.tftpl", {
    major_version = local.major_version
    version       = var.teleport_version
    config = templatefile("${path.module}/teleport.yaml.tftpl", {
      domain          = var.domain
      acme_email      = var.acme_email
      project_id      = var.project_id
      cluster_data    = local.cluster_data
      events          = local.events
      sessions_bucket = google_storage_bucket.sessions.name
    })
  })

  allow_stopping_for_update = true

  lifecycle {
    # The image family moves with every Debian point release. Following it
    # would replace the server on whatever apply happened to come next.
    # Replace it deliberately, with `-replace`, to pick up a new image.
    ignore_changes = [boot_disk[0].initialize_params[0].image]
  }

  depends_on = [
    google_project_iam_member.firestore,
    google_storage_bucket_iam_member.sessions,
  ]
}
